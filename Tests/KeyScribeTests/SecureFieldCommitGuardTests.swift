import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

// A password field can steal focus AFTER the press/adoption snapshots settled (autofill, a manager
// prompt, the user clicking a login form mid-recording). FocusGuardWiringTests pins that the inserter
// diverts such a dictation to a concealed copy; these pin the other two consumers of the same fact —
// the cloud rewrite and history must be neutered too, not just the insert (X-1).
@MainActor
struct SecureFieldCommitGuardTests {
    private final class FixedEngine: SpeechEngine, @unchecked Sendable {
        let id = "fixed"
        let displayName = "Fixed"
        let supportsRecognitionBias = false
        func loadIfNeeded() async throws {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String { "hunter2 correct horse" }
        func evict() async {}
    }

    private final class FakeAudio: AudioCapturing, @unchecked Sendable {
        private let url: URL
        init(url: URL) { self.url = url }
        func start(sampleRate: Int) async throws -> URL { url }
        func stop() -> URL? { url }
    }

    private final class SpyLLM: LLMClient, @unchecked Sendable {
        private let lock = NSLock()
        private var _calls = 0
        private var _preconnects = 0
        var calls: Int { lock.withLock { _calls } }
        var preconnects: Int { lock.withLock { _preconnects } }
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            lock.withLock { _calls += 1 }
            return "rewritten"
        }
        func preconnect(connection: Connection) async { lock.withLock { _preconnects += 1 } }
    }

    private final class SecurityReadings: @unchecked Sendable {
        private let lock = NSLock()
        private var readings: [FieldSecurity]
        init(_ readings: [FieldSecurity]) { self.readings = readings }
        func next() -> FieldSecurity {
            lock.withLock { readings.count > 1 ? readings.removeFirst() : readings[0] }
        }
    }

    private struct Result {
        let record: DictationRecord?
        let decision: InsertionDecision?
        let insertedText: String?
        let llmCalls: Int
        let preconnects: Int
        let historyEntries: [HistoryEntry]
    }

    private func run(secureFrom: Int) async -> Result {
        await run(readings: (0...2).map { $0 >= secureFrom ? .secure : .normal })
    }

    private func run(readings: [FieldSecurity], press: FieldSecurity? = nil) async -> Result {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-secure-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try? FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }

        var mode = Mode(id: "cloud", name: "Cloud")
        mode.trailing = .none
        mode.aiRewrite = Mode.AIRewrite(connection: "c", prompt: "Clean this up.")
        try? ModeStore.write(mode, to: modesDir)
        try? ConnectionStore.write(
            ConnectionSet(connections: [Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")]),
            to: supportDir)

        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        settings.history = .init(enabled: true, retentionDays: 7)

        let history = HistoryStore(supportDir: supportDir)
        let llm = SpyLLM()
        let security = SecurityReadings(readings)
        let pressSnapshot: (@MainActor () -> TargetSnapshot)? = if let press {
            { TargetSnapshot(bundleId: "test.bundle", pid: 100, fieldSecurity: press) }
        } else { nil }
        let captured = Captured()
        let provider = try! SpeechEngineProvider(engines: [FixedEngine()], activeId: "fixed")
        let controller = DictationController(
            settings: settings, provider: provider, config: ConfigCache(supportDir: supportDir),
            history: history, hud: nil, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { decision, _, _, text, _ in
                captured.decision = decision
                captured.text = text
                return true
            },
            pressSnapshot: pressSnapshot,
            snapshot: {
                TargetSnapshot(
                    bundleId: "test.bundle", pid: 100, focusedWindowId: "cg:1",
                    fieldSecurity: security.next())
            },
            micStatus: { .granted },
            accessibilityGranted: { true },
            llmClient: llm)

        controller.setNextModeOverride(id: mode.id)
        controller.handleStart()
        await controller.captureBringUpTask?.value
        await controller.snapshotAdoptionTask?.value
        controller.handleCommit()
        await controller.dictationTask?.value
        controller.waitForHistoryWrites()
        return Result(
            record: controller.lastRecord, decision: captured.decision, insertedText: captured.text,
            llmCalls: llm.calls, preconnects: llm.preconnects, historyEntries: history.entries())
    }

    private final class Captured: @unchecked Sendable {
        var decision: InsertionDecision?
        var text: String?
    }

    @Test func anUnknownAdoptedFieldStaysLocalWithoutDivertingInsertion() async {
        let result = await run(readings: [.unknown, .normal, .normal], press: .normal)
        #expect(result.llmCalls == 0)
        #expect(result.preconnects == 0)
        #expect(result.historyEntries.isEmpty)
        #expect(result.decision == .insert)
        #expect(result.insertedText == "hunter2 correct horse")
    }

    @Test func anUnknownPressStaysLocalEvenWhenLaterReadsAreNormal() async {
        let result = await run(readings: [.normal, .normal, .normal], press: .unknown)
        #expect(result.llmCalls == 0)
        #expect(result.preconnects == 0)
        #expect(result.historyEntries.isEmpty)
        #expect(result.record?.keptLocalForField == true)
        #expect(result.decision == .insert)
        #expect(result.insertedText == "hunter2 correct horse")
    }

    @Test func aFieldSeenAsUnknownOnlyAtInsertTimeStillVetoesHistory() async {
        let result = await run(readings: [.normal, .normal, .unknown], press: .normal)
        #expect(result.llmCalls == 1)
        #expect(result.historyEntries.isEmpty)
        #expect(result.record?.keptLocalForField == true)
        #expect(result.decision == .insert)
        #expect(result.insertedText == "rewritten")
    }

    @Test func aFieldThatBecomesUnknownAtCommitIsNotRewrittenOrRecorded() async {
        let result = await run(readings: [.normal, .unknown, .normal], press: .normal)
        #expect(result.llmCalls == 0)
        #expect(result.historyEntries.isEmpty)
        #expect(result.decision == .insert)
    }

    @Test func aFieldConfirmedNormalThroughoutIsRewrittenAndRecorded() async {
        let result = await run(readings: [.normal, .normal, .normal], press: .normal)
        #expect(result.llmCalls == 1)
        #expect(result.preconnects == 1)
        #expect(result.historyEntries.map(\.result) == ["rewritten"])
        #expect(result.decision == .insert)
        #expect(result.insertedText == "rewritten")
    }

    @Test func aSecureFieldFocusedAfterPressStillBlocksTheCloudRewrite() async {
        let result = await run(secureFrom: 1)
        #expect(result.llmCalls == 0)
        #expect(result.record?.cloudInvolved == false)
    }

    @Test func aSecureFieldFocusedAfterPressIsNeverWrittenToHistory() async {
        let result = await run(secureFrom: 1)
        #expect(result.historyEntries.isEmpty)
    }

    @Test func aSecureFieldFocusedAfterPressStillDivertsToAConcealedCopy() async {
        let result = await run(secureFrom: 1)
        #expect(result.decision == .clipboardFallback(reason: .secureField))
    }

    @Test func aSecureFieldSeenOnlyAtInsertTimeStillVetoesHistory() async {
        let result = await run(readings: [.normal, .normal, .secure], press: .normal)
        #expect(result.llmCalls == 1)
        #expect(result.record?.keptLocalForField == true)
        #expect(result.decision == .clipboardFallback(reason: .secureField))
        #expect(result.historyEntries.isEmpty)
    }

    @Test func aSecureFieldPresentAtPressStaysLocalAndUnrecorded() async {
        let result = await run(secureFrom: 0)
        #expect(result.llmCalls == 0)
        #expect(result.record?.cloudInvolved == false)
        #expect(result.historyEntries.isEmpty)
    }
}
