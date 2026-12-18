import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct FocusHidingAppTests {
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
        var calls: Int { lock.withLock { _calls } }
        var onComplete: (@MainActor () -> Void)?
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            lock.withLock { _calls += 1 }
            await onComplete?()
            return "rewritten"
        }
    }

    private final class FocusHidingApp: HUDPresenting {
        var field: FieldSecurity = .normal
        private var hudIsKey = false
        private var readsSinceRelease = 0
        private(set) var releases = 0

        func render(_ state: HUDState) {
            if state.holdsKeyFocus { hudIsKey = true }
        }

        func relinquishKeyFocus() {
            guard hudIsKey else { return }
            hudIsKey = false
            readsSinceRelease = 0
            releases += 1
        }

        func snapshot() -> TargetSnapshot {
            readsSinceRelease += 1
            let answers = !hudIsKey && readsSinceRelease > 1
            return TargetSnapshot(
                bundleId: "test.bundle", pid: 100, focusedWindowId: "cg:1",
                fieldSecurity: answers ? field : .normal, nothingFocused: !answers)
        }
    }

    private final class Captured: @unchecked Sendable {
        var decision: InsertionDecision?
        var text: String?
    }

    private struct Result {
        let decision: InsertionDecision?
        let llmCalls: Int
        let historyEntries: [HistoryEntry]
        let keptLocalForField: Bool?
    }

    private func run(
        insert: @escaping @MainActor (FocusHidingApp) async -> Bool = { _ in true },
        clickedMidRecording field: FieldSecurity, clickedDuringRewrite: FieldSecurity? = nil
    ) async -> Result {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-hiding-\(UUID().uuidString)", isDirectory: true)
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

        let app = FocusHidingApp()
        let history = HistoryStore(supportDir: supportDir)
        let llm = SpyLLM()
        if let clickedDuringRewrite { llm.onComplete = { app.field = clickedDuringRewrite } }
        let captured = Captured()
        let provider = try! SpeechEngineProvider(engines: [FixedEngine()], activeId: "fixed")
        let controller = DictationController(
            settings: settings, provider: provider, config: ConfigCache(supportDir: supportDir),
            history: history, hud: app, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { decision, _, _, text, _ in
                captured.decision = decision
                captured.text = text
                return await insert(app)
            },
            pressSnapshot: { TargetSnapshot(bundleId: "test.bundle", pid: 100, fieldSecurity: .normal) },
            snapshot: { app.snapshot() },
            micStatus: { .granted },
            accessibilityGranted: { true },
            llmClient: llm)

        controller.setNextModeOverride(id: mode.id)
        controller.handleStart()
        await controller.captureBringUpTask?.value
        await controller.snapshotAdoptionTask?.value
        app.field = field
        controller.handleCommit()
        await controller.dictationTask?.value
        controller.waitForHistoryWrites()
        return Result(
            decision: captured.decision, llmCalls: llm.calls, historyEntries: history.entries(),
            keptLocalForField: controller.lastRecord?.keptLocalForField)
    }

    @Test func aPasswordFieldClickedMidRecordingIsSeenBeforeTheRewrite() async {
        let result = await run(clickedMidRecording: .secure)
        #expect(result.llmCalls == 0)
        #expect(result.historyEntries.isEmpty)
        #expect(result.keptLocalForField == true)
        #expect(result.decision == .clipboardFallback(reason: .secureField))
    }

    @Test func aPasswordFieldClickedDuringTheRewriteIsSeenAtInsertion() async {
        let result = await run(clickedMidRecording: .normal, clickedDuringRewrite: .secure)
        #expect(result.llmCalls == 1)
        #expect(result.historyEntries.isEmpty)
        #expect(result.keptLocalForField == true)
        #expect(result.decision == .clipboardFallback(reason: .secureField))
    }

    @Test func aNormalFieldInAnAppThatHidesFocusIsStillRewrittenAndRecorded() async {
        let result = await run(clickedMidRecording: .normal)
        #expect(result.llmCalls == 1)
        #expect(result.historyEntries.map(\.result) == ["rewritten"])
        #expect(result.decision == .insert)
    }

    @Test func aPasswordFieldOnlyThePasteRecheckSeesKeepsTheTakeOutOfHistory() async {
        let result = await run(insert: { app in
            app.field = .secure
            return await TextInserter.targetStillFocused?() ?? true
        }, clickedMidRecording: .normal)
        #expect(result.llmCalls == 1)
        #expect(result.historyEntries.isEmpty)
        #expect(result.keptLocalForField == true)
    }

    @Test func aFieldThatAnswersAtOnceIsReadOnceWithoutLettingGo() async {
        var reads = 0, releases = 0
        let snapshot = await ContextProbe.settledSnapshot(reading: {
            reads += 1
            return TargetSnapshot(bundleId: "test.bundle", pid: 100, fieldSecurity: .secure)
        }, releasing: { releases += 1 })
        #expect(snapshot.fieldSecurity == .secure)
        #expect(reads == 1)
        #expect(releases == 0)
    }

    @Test func anAppThatNeverAnswersIsReadAgainOnlyABoundedNumberOfTimes() async {
        var reads = 0, releases = 0
        let snapshot = await ContextProbe.settledSnapshot(reading: {
            reads += 1
            return TargetSnapshot(bundleId: "test.bundle", pid: 100, fieldSecurity: .normal, nothingFocused: true)
        }, releasing: { releases += 1 })
        #expect(snapshot.nothingFocused)
        #expect(snapshot.fieldSecurity == .normal)
        #expect(reads == ContextProbe.focusSettleRereads + 1)
        #expect(releases == ContextProbe.focusSettleRereads)
    }
}
