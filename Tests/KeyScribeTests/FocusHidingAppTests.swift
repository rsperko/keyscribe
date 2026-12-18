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
        private let lock = NSLock()
        private var handler: (@Sendable () -> Void)?
        private var handedOff = false
        init(url: URL) { self.url = url }
        func start(sampleRate: Int) async throws -> URL {
            lock.withLock { handedOff = false }
            return url
        }
        func stop() -> URL? { lock.withLock { handedOff } ? nil : url }
        func finishDraining() async -> URL? {
            lock.withLock { handedOff = true }
            return url
        }
        func setCaptureLostHandler(_ handler: @escaping @Sendable () -> Void) {
            lock.withLock { self.handler = handler }
        }
        func loseCapture() { lock.withLock { handler }?() }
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
        var answersAfterRelease = true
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
            let answers = answersAfterRelease && !hudIsKey && readsSinceRelease > 1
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
        clickedMidRecording field: FieldSecurity, clickedDuringRewrite: FieldSecurity? = nil,
        answersAfterRelease: Bool = true, losesCaptureAtRelease: Bool = false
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
        app.answersAfterRelease = answersAfterRelease
        let audio = FakeAudio(url: supportDir.appendingPathComponent("capture.wav"))
        let history = HistoryStore(supportDir: supportDir)
        let llm = SpyLLM()
        if let clickedDuringRewrite { llm.onComplete = { app.field = clickedDuringRewrite } }
        let captured = Captured()
        let provider = try! SpeechEngineProvider(engines: [FixedEngine()], activeId: "fixed")
        let controller = DictationController(
            settings: settings, provider: provider, config: ConfigCache(supportDir: supportDir),
            history: history, hud: app, permits: { _ in true },
            audio: audio,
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
        if losesCaptureAtRelease { audio.loseCapture() }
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

    @Test func aPasswordFieldIsSeenBeforeTheRewriteWhenTheMicDropsAtRelease() async {
        let result = await run(clickedMidRecording: .secure, losesCaptureAtRelease: true)
        #expect(result.llmCalls == 0)
        #expect(result.historyEntries.isEmpty)
    }

    @Test func anAppThatStillHidesItsFieldAfterTheHUDLetsGoStaysLocal() async {
        let result = await run(clickedMidRecording: .secure, answersAfterRelease: false)
        #expect(result.llmCalls == 0)
        #expect(result.historyEntries.isEmpty)
        #expect(result.keptLocalForField == true)
        #expect(result.decision == .insert)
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

    @Test func aCancelledTakesProbeNeverLetsGoOfTheNextTakesHUD() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-stale-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: supportDir.appendingPathComponent("modes", isDirectory: true), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        let app = HeldRead()
        let controller = DictationController(
            settings: settings, provider: try SpeechEngineProvider(engines: [FixedEngine()], activeId: "fixed"),
            config: ConfigCache(supportDir: supportDir), history: nil, hud: app, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")), insert: { _, _, _, _, _ in true },
            snapshot: { TargetSnapshot(bundleId: "test.bundle", pid: 100, fieldSecurity: .normal) },
            snapshotAsync: { await app.read() }, micStatus: { .granted }, accessibilityGranted: { true })

        controller.handleStart()
        await controller.captureBringUpTask?.value
        await controller.snapshotAdoptionTask?.value
        app.holdsNextRead = true
        controller.handleCommit()
        await waitFor { app.isHolding }
        controller.cancel()
        controller.handleStart()
        await controller.captureBringUpTask?.value
        await controller.snapshotAdoptionTask?.value
        let releasesBefore = app.releases
        app.letGo()
        await waitFor { app.readsAfterLettingGo > ContextProbe.focusSettleRereads }
        #expect(app.releases == releasesBefore)
        controller.cancel()
    }

    @Test func aTakeCancelledWhileItsSpeechIsCheckedNeverLetsGoOfTheNextTakesHUD() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-stale-presence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: supportDir.appendingPathComponent("modes", isDirectory: true), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        let app = HeldRead()
        let presence = HeldPresence()
        let recording = supportDir.appendingPathComponent("capture.wav")
        try Data([0]).write(to: recording)
        let controller = DictationController(
            settings: settings, provider: try SpeechEngineProvider(engines: [FixedEngine()], activeId: "fixed"),
            config: ConfigCache(supportDir: supportDir), history: nil, hud: app, permits: { _ in true },
            audio: FakeAudio(url: recording), presenceDetector: presence,
            insert: { _, _, _, _, _ in true },
            snapshot: { TargetSnapshot(bundleId: "test.bundle", pid: 100, fieldSecurity: .normal) },
            snapshotAsync: { await app.read() }, micStatus: { .granted }, accessibilityGranted: { true })

        controller.handleStart()
        await controller.captureBringUpTask?.value
        await controller.snapshotAdoptionTask?.value
        controller.handleCommit()
        let stale = controller.dictationTask
        await waitFor { presence.isHolding }
        controller.cancel()
        controller.handleStart()
        await controller.captureBringUpTask?.value
        await controller.snapshotAdoptionTask?.value
        let releasesBefore = app.releases
        presence.letGo()
        await stale?.value
        #expect(app.releases == releasesBefore)
        #expect(!FileManager.default.fileExists(atPath: recording.path))
        controller.cancel()
    }

    private final class HeldPresence: SpeechPresenceDetecting, @unchecked Sendable {
        private let lock = NSLock()
        private var held: CheckedContinuation<Void, Never>?
        private var holding = false
        var isHolding: Bool { lock.withLock { holding } }

        func read(samples: [Float]?, url: URL, sampleRate: Int) async -> SpeechPresenceReading {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    held = continuation
                    holding = true
                }
            }
            return SpeechPresenceReading(presence: .speech, peak: 0.5, latencyMs: 1, modelUsed: true, speechStart: nil)
        }

        func letGo() {
            lock.withLock { held }?.resume()
        }
    }

    @MainActor private final class HeldRead: HUDPresenting {
        var holdsNextRead = false
        private(set) var isHolding = false
        private(set) var releases = 0
        private(set) var readsAfterLettingGo = 0
        private var held: CheckedContinuation<Void, Never>?
        private var letGoOnce = false

        func render(_ state: HUDState) {}
        func relinquishKeyFocus() { releases += 1 }

        func read() async -> TargetSnapshot {
            if holdsNextRead {
                holdsNextRead = false
                isHolding = true
                await withCheckedContinuation { held = $0 }
            }
            if letGoOnce { readsAfterLettingGo += 1 }
            return TargetSnapshot(bundleId: "test.bundle", pid: 100, fieldSecurity: .normal, nothingFocused: true)
        }

        func letGo() {
            letGoOnce = true
            held?.resume()
            held = nil
        }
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
        #expect(snapshot.fieldSecurity == .unknown)
        #expect(reads == ContextProbe.focusSettleRereads + 1)
        #expect(releases == ContextProbe.focusSettleRereads)
    }
}
