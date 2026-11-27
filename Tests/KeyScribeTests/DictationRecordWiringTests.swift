import AppKit
import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

// Proves DictationRecord is fed real data through the real DictationController, not stubbed: (1)
// lastRecord populates even with history disabled — it's the ground truth regardless of that setting;
// (2) boundary fingerprints differ across redaction when tokens were issued.
@MainActor
struct DictationRecordWiringTests {
    private final class FixedEngine: SpeechEngine, @unchecked Sendable {
        let id = "fixed"
        let displayName = "Fixed"
        let supportsRecognitionBias = false
        private let text: String
        init(text: String) { self.text = text }
        func loadIfNeeded() async throws {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String { text }
        func evict() async {}
    }

    private final class FakeAudio: AudioCapturing, @unchecked Sendable {
        private let url: URL
        init(url: URL) { self.url = url }
        func start(sampleRate: Int) async throws -> URL { url }
        func stop() -> URL? { url }
    }

    private final class ThrowingEngine: SpeechEngine, @unchecked Sendable {
        let id = "throwing"
        let displayName = "Throwing"
        let supportsRecognitionBias = false
        struct Boom: Error {}
        func loadIfNeeded() async throws {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String { throw Boom() }
        func evict() async {}
    }

    private struct EchoLLM: LLMClient {
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            guard let start = user.range(of: "<content>\n"),
                  let end = user.range(of: "\n</content>") else { return user }
            return String(user[start.upperBound..<end.lowerBound])
        }
    }

    private final class HUDSpy: HUDPresenting {
        private(set) var states: [HUDState] = []
        func render(_ state: HUDState) { states.append(state) }
        var offersLocalTranscript: Bool { false }
    }

    private func run(
        transcript: String, mode: Mode, connection: Connection? = nil,
        llm: any LLMClient = EchoLLM(), historyEnabled: Bool, pressedAt: DispatchTime? = nil,
        snapshotAsync: (@MainActor () async -> TargetSnapshot)? = nil
    ) async -> DictationRecord? {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-record-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try? FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }

        try? ModeStore.write(mode, to: modesDir)
        if let connection {
            try? ConnectionStore.write(ConnectionSet(connections: [connection]), to: supportDir)
        }

        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        settings.history = .init(enabled: historyEnabled, retentionDays: 7)

        let provider = try! SpeechEngineProvider(engines: [FixedEngine(text: transcript)], activeId: "fixed")
        let controller = DictationController(
            settings: settings, provider: provider, config: ConfigCache(supportDir: supportDir),
            history: historyEnabled ? HistoryStore(supportDir: supportDir) : nil, hud: nil, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { _, _, _, _, _ in true },
            snapshot: { TargetSnapshot(bundleId: "test.bundle") },
            snapshotAsync: snapshotAsync,
            micStatus: { .granted },
            accessibilityGranted: { true },
            llmClient: llm)

        controller.setNextModeOverride(id: mode.id)
        if let pressedAt {
            controller.handleStart(pressedAt: pressedAt)
        } else {
            controller.handleStart()
        }
        await controller.captureBringUpTask?.value
        controller.handleCommit()
        await controller.dictationTask?.value
        return controller.lastRecord
    }

    private func mode(id: String, privacy: Bool = false, connectionId: String? = nil) -> Mode {
        var m = Mode(id: id, name: id)
        m.commands = .init(liveEdits: false, privacy: privacy)
        if let connectionId { m.aiRewrite = .init(connection: connectionId, prompt: "Rewrite it.", context: .init()) }
        return m
    }

    @Test func aTakeHeldForAPageThatTakesNoTextIsKeptInHistoryAndForPasteLast() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-held-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        let plain = mode(id: "plain")
        try ModeStore.write(plain, to: modesDir)
        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        settings.history = .init(enabled: true, retentionDays: 7)
        let history = HistoryStore(supportDir: supportDir)
        @MainActor final class Inserted { var count = 0 }
        let inserted = Inserted()
        let page = TargetSnapshot(bundleId: "test.bundle", takesNoText: true)
        let controller = DictationController(
            settings: settings, provider: try SpeechEngineProvider(engines: [FixedEngine(text: "hello world")], activeId: "fixed"),
            config: ConfigCache(supportDir: supportDir), history: history, hud: nil, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { _, _, _, _, _ in inserted.count += 1; return true },
            snapshot: { page }, snapshotAsync: { page },
            micStatus: { .granted }, accessibilityGranted: { true }, llmClient: EchoLLM())
        controller.setNextModeOverride(id: plain.id)
        controller.handleStart()
        await controller.captureBringUpTask?.value
        controller.handleCommit()
        await controller.dictationTask?.value
        controller.waitForHistoryWrites()
        #expect(inserted.count == 0)
        #expect(controller.lastResult == "hello world")
        let entry = try #require(history.entries().first)
        #expect(entry.outcome == .failed)
        #expect(entry.result == "hello world")
    }

    enum ClipboardEnding: CaseIterable, Sendable { case inserted, insertFailed, held, copied }

    @Test(arguments: ClipboardEnding.allCases)
    func aClipboardThatCouldNotBeKeptIsSaidOnEveryEndingThatDoesNotLeaveTheWordsOnIt(ending: ClipboardEnding) async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-clip-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        let plain = mode(id: "plain")
        try ModeStore.write(plain, to: modesDir)
        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        settings.history = .init(enabled: true, retentionDays: 7)
        let history = HistoryStore(supportDir: supportDir)
        let hud = HUDSpy()
        let target = TargetSnapshot(bundleId: "test.bundle", takesNoText: ending == .held)
        let controller = DictationController(
            settings: settings, provider: try SpeechEngineProvider(engines: [FixedEngine(text: "hello world")], activeId: "fixed"),
            config: ConfigCache(supportDir: supportDir), history: history, hud: hud, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { decision, _, _, _, _ in
                if case .clipboardFallback = decision { await TextInserter.clipboardChanged?(.holdsTheWords) }
                return ending != .insertFailed
            },
            snapshot: { target },
            snapshotAsync: {
                TextInserter.clipboardChanged?(.notKept(.textOnly))
                return target
            },
            micStatus: { .granted }, accessibilityGranted: { ending != .copied }, llmClient: EchoLLM())
        controller.setNextModeOverride(id: plain.id)
        controller.handleStart()
        await controller.captureBringUpTask?.value
        controller.handleCommit()
        await controller.dictationTask?.value
        controller.waitForHistoryWrites()
        let message = ClipboardLoss.textOnly.message
        let said = hud.states.last.map { state in
            if case .error(let shown, _, _, _) = state { return shown.hasSuffix(message) }
            return state.secondaryText?.hasSuffix(message) == true
        }
        #expect(said == (ending != .copied))
        let entry = try #require(history.entries().first)
        #expect((entry.facts?.contains(ClipboardLoss.textOnly.historyFact) == true) == (ending != .copied))
    }

    enum PressTarget: CaseIterable, Sendable {
        case confirmed, copiedInstead, typed, editsSelection, secureAtPress, secureOnceRead, movedBeforeRead
    }

    @Test(arguments: PressTarget.allCases)
    func theRecordingHUDNamesTheAppOnlyOnceItsTargetIsConfirmedAndNotAPasswordField(target: PressTarget) async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-dest-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        var plain = mode(id: "plain")
        if target == .typed { plain.insertion = .type }
        if target == .editsSelection { plain.output = .replaceSelection }
        try ModeStore.write(plain, to: modesDir)
        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        let hud = HUDSpy()
        let finder = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        let name = try #require(finder.localizedName)
        let pid = finder.processIdentifier
        let atPress = TargetSnapshot(
            bundleId: finder.bundleIdentifier, pid: pid, focusedWindowId: "w", isSecureField: target == .secureAtPress)
        let onceRead: TargetSnapshot = switch target {
        case .confirmed, .copiedInstead, .typed, .editsSelection, .secureAtPress: atPress
        case .secureOnceRead: TargetSnapshot(bundleId: finder.bundleIdentifier, pid: pid, focusedWindowId: "w", isSecureField: true)
        case .movedBeforeRead: TargetSnapshot(bundleId: "other.app", pid: pid + 1, focusedWindowId: "x")
        }
        let (read, readNow) = AsyncStream.makeStream(of: Void.self)
        @MainActor final class Once { var done = false }
        let readOnce = Once()
        let controller = DictationController(
            settings: settings, provider: try SpeechEngineProvider(engines: [FixedEngine(text: "hello world")], activeId: "fixed"),
            config: ConfigCache(supportDir: supportDir), history: nil, hud: hud, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { _, _, _, _, _ in true },
            pressSnapshot: { atPress }, snapshot: { onceRead },
            snapshotAsync: {
                if !readOnce.done {
                    readOnce.done = true
                    for await _ in read { break }
                }
                return onceRead
            },
            micStatus: { .granted }, accessibilityGranted: { target != .copiedInstead }, llmClient: EchoLLM())
        controller.setNextModeOverride(id: plain.id)
        controller.handleStart()
        await controller.captureBringUpTask?.value
        let beforeTheRead = hud.states.count
        #expect(hud.states.contains { if case .recording = $0 { true } else { false } })
        #expect(hud.states.allSatisfy { $0.destination == nil })
        readNow.yield()
        await controller.snapshotAdoptionTask?.value
        let afterTheRead = hud.states.dropFirst(beforeTheRead).compactMap(\.destination)
        controller.handleCommit()
        await controller.dictationTask?.value
        let completed = hud.states.compactMap { state -> HUDDestination? in
            if case .complete(.inserted, _, _, _, let destination) = state { return destination }
            return nil
        }
        if target == .typed {
            #expect(afterTheRead.map(\.kind) == [.app])
            #expect(completed.isEmpty)
            #expect(hud.states.contains { if case .complete(.inserted, _, _, _, nil) = $0 { true } else { false } })
        } else if target == .editsSelection {
            #expect(afterTheRead.map(\.kind) == [.selection])
            #expect(completed.map(\.kind) == [.insertedInto])
        } else if target == .copiedInstead {
            #expect(afterTheRead.map(\.name) == [name])
            #expect(completed.isEmpty)
            #expect(hud.states.contains { if case .complete(.copied, _, _, _, nil) = $0 { true } else { false } })
        } else if target == .confirmed {
            #expect(afterTheRead.map(\.name) == [name])
            #expect(afterTheRead.map(\.kind) == [.app])
            #expect(afterTheRead.first?.icon != nil)
            #expect(completed.map(\.name) == [name])
            #expect(completed.map(\.kind) == [.insertedInto])
        } else {
            #expect(hud.states.allSatisfy { $0.destination == nil })
        }
    }

    @Test func theRecordingHUDNamesTheAppWhenTheModeIsResolvedOnlyAfterTheTargetIsRead() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-dest-late-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        var titled = Mode(id: "inbox", name: "Inbox")
        titled.constraints = [Mode.Constraint(windowTitle: "Inbox")]
        try ModeStore.write(titled, to: modesDir)
        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        let hud = HUDSpy()
        let finder = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        let target = TargetSnapshot(bundleId: finder.bundleIdentifier, pid: finder.processIdentifier, focusedWindowId: "w")
        let controller = DictationController(
            settings: settings, provider: try SpeechEngineProvider(engines: [FixedEngine(text: "hello world")], activeId: "fixed"),
            config: ConfigCache(supportDir: supportDir), history: nil, hud: hud, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { _, _, _, _, _ in true },
            pressSnapshot: { target }, snapshot: { target }, snapshotAsync: { target },
            micStatus: { .granted }, accessibilityGranted: { true }, llmClient: EchoLLM())
        controller.handleStart()
        await controller.captureBringUpTask?.value
        await controller.snapshotAdoptionTask?.value
        await controller.modeResolveTask?.value
        controller.handleCommit()
        await controller.dictationTask?.value
        #expect(hud.states.compactMap(\.destination).last?.name == finder.localizedName)
    }

    @Test func lastRecordPopulatedWithHistoryDisabled() async {
        let record = await run(transcript: "hello world", mode: mode(id: "plain"), historyEnabled: false)
        #expect(record != nil)
        #expect(record?.outcome == .inserted)
        #expect(record?.modeName == "plain")
        #expect(record?.targetBundleId == "test.bundle")
        #expect(record?.stageMillis[.transcribe] != nil)
        #expect(record?.fingerprints[.raw] == TextFingerprint.of("hello world"))
        #expect(record?.fingerprints[.final] == TextFingerprint.of("hello world"))
        #expect(record?.cloudInvolved == false)
    }

    @Test func thePreInsertTargetCheckIsTimedApartFromTheInsert() async {
        let record = await run(
            transcript: "hello world", mode: mode(id: "plain"), historyEnabled: false,
            snapshotAsync: {
                try? await Task.sleep(for: .milliseconds(60))
                return TargetSnapshot(bundleId: "test.bundle")
            })
        #expect((record?.stageMillis[.targetCheck] ?? 0) >= 50)
        #expect((record?.stageMillis[.insert] ?? .infinity) < 50)
    }

    @Test func redactionBoundaryFingerprintsDifferAndOnlyCountIsKept() async {
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let record = await run(
            transcript: "email alice@example.com", mode: mode(id: "secure", privacy: true, connectionId: "c"),
            connection: conn, historyEnabled: false)

        #expect(record?.cloudInvolved == true)
        #expect(record?.redaction == true)
        #expect((record?.issuedTokenCount ?? 0) >= 1)
        #expect(record?.connection == "C")
        let sent = record?.fingerprints[.sentToLLM]
        let final = record?.fingerprints[.final]
        #expect(sent != nil)
        #expect(final != nil)
        #expect(sent != final)
        #expect(final == TextFingerprint.of("email alice@example.com"))
        #expect(!(record?.humanSummary().contains("alice@example.com") ?? true))
    }

    @Test func armIsMeasuredFromThePhysicalPressAndGraceIsItsOwnStage() async throws {
        let pressedAt = DispatchTime(uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds - 200_000_000)
        let record = await run(
            transcript: "hello world", mode: mode(id: "plain"), historyEnabled: false, pressedAt: pressedAt)
        let grace = try #require(record?.stageMillis[.grace])
        let arm = try #require(record?.stageMillis[.arm])
        #expect(grace >= 200)
        #expect(arm >= grace)
        #expect(record?.humanSummary().contains("grace ") == true)
    }

    @Test func noSpeechTranscriptRecordsNoSpeechOutcome() async {
        let record = await run(transcript: "   ", mode: mode(id: "plain"), historyEnabled: false)
        #expect(record?.outcome == .noSpeech)
    }

    @Test func wholeUtteranceAnnotationRoutesToNoSpeech() async {
        let record = await run(transcript: "[BLANK_AUDIO]", mode: mode(id: "plain"), historyEnabled: false)
        #expect(record?.outcome == .noSpeech)
    }

    @Test func completionReportsTheModeIdThatProducedTheText() async {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-record-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try? FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        try? ModeStore.write(mode(id: "polish-x"), to: modesDir)

        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        let provider = try! SpeechEngineProvider(engines: [FixedEngine(text: "hello world")], activeId: "fixed")
        let controller = DictationController(
            settings: settings, provider: provider, config: ConfigCache(supportDir: supportDir),
            history: nil, hud: nil, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { _, _, _, _, _ in true },
            snapshot: { TargetSnapshot(bundleId: "test.bundle") },
            micStatus: { .granted }, accessibilityGranted: { true })

        var fired = false
        var completion: DictationCompletion?
        controller.onDictationCompleted = { fired = true; completion = $0 }
        controller.setNextModeOverride(id: "polish-x")
        controller.handleStart()
        await controller.captureBringUpTask?.value
        controller.handleCommit()
        await controller.dictationTask?.value

        #expect(fired)
        #expect(completion?.modeId == "polish-x")
        #expect(completion?.outcome == .inserted)
    }

    @Test func aFailedTranscribeRecordsAFailedOutcomeWithError() async {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-record-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try? FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        try? ModeStore.write(mode(id: "plain"), to: modesDir)

        var settings = Settings.defaults
        settings.stt = .init(engine: "throwing", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        let provider = try! SpeechEngineProvider(engines: [ThrowingEngine()], activeId: "throwing")
        let controller = DictationController(
            settings: settings, provider: provider, config: ConfigCache(supportDir: supportDir),
            history: nil, hud: nil, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { _, _, _, _, _ in true },
            snapshot: { TargetSnapshot(bundleId: "test.bundle") },
            micStatus: { .granted }, accessibilityGranted: { true })

        controller.setNextModeOverride(id: "plain")
        controller.handleStart()
        await controller.captureBringUpTask?.value
        controller.handleCommit()
        await controller.dictationTask?.value

        #expect(controller.lastRecord?.outcome == .failed)
        #expect(controller.lastRecord?.error != nil)
    }
}
