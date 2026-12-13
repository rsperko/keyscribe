import Foundation
import Synchronization
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

extension ConfigRef {
    static func builtIn(_ id: String) -> ConfigRef { ConfigRef(origin: .builtIn(id)) }
}

@MainActor
struct UsageWiringTests {
    private final class FixedEngine: SpeechEngine, @unchecked Sendable {
        let id = "parakeet"
        let displayName = "Fixed"
        let supportsRecognitionBias = false
        private let text: String?
        init(text: String?) { self.text = text }
        struct Boom: Error {}
        func loadIfNeeded() async throws {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String {
            guard let text else { throw Boom() }
            return text
        }
        func evict() async {}
    }

    private final class FakeAudio: AudioCapturing, @unchecked Sendable {
        struct Unplugged: Error {}
        private let url: URL
        let fails: Bool
        let currentInputTransport: InputTransport?
        init(url: URL, transport: InputTransport? = .usb, fails: Bool = false) {
            self.url = url
            currentInputTransport = transport
            self.fails = fails
        }
        func start(sampleRate: Int) async throws -> URL {
            if fails { throw Unplugged() }
            return url
        }
        func stop() -> URL? { url }
    }

    private struct EchoLLM: LLMClient {
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            guard let start = user.range(of: "<content>\n"), let end = user.range(of: "\n</content>") else { return user }
            return String(user[start.upperBound..<end.lowerBound])
        }
    }

    private struct FailingLLM: LLMClient {
        struct Down: Error {}
        func complete(system: String, user: String, connection: Connection) async throws -> String { throw Down() }
    }

    final class Collected: UsageSink {
        let events = Mutex<[UsageEvent]>([])
        let stalls: Bool
        init(stalls: Bool = false) { self.stalls = stalls }
        func record(_ event: UsageEvent) async {
            events.withLock { $0.append(event) }
            if stalls { await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in } }
        }
        func drained(through channel: UsageChannel?) async -> [UsageEvent] {
            let marker = UsageEvent.commandResult(take: UUID(), .done)
            channel?.send(marker)
            await waitFor { events.withLock { $0.last == marker } }
            return events.withLock { Array($0.dropLast()) }
        }
        var takes: [UsageTake] {
            events.withLock { $0 }.compactMap { if case .take(let take) = $0 { take } else { nil } }
        }
    }

    private static let connection = Connection(id: "fast", name: "Fast", provider: .openaiCompatible, model: "small", keyRef: "keyscribe.llm.fast")

    private struct Fixture {
        let controller: DictationController
        let supportDir: URL
        let channel: UsageChannel?
    }

    private func fixture(
        transcript: String?, rewrite: Bool = false, llm: any LLMClient = EchoLLM(), sink: Collected?,
        trigger: String? = nil, audio: ((URL) -> any AudioCapturing)? = nil
    ) throws -> Fixture {
        let supportDir = FileManager.default.temporaryDirectory.appendingPathComponent("keyscribe-usage-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        var mode = Mode(id: "notes", name: "Notes")
        mode.commands = .init(liveEdits: false, privacy: false)
        if let trigger { mode.triggerKeys = [.init(key: trigger)] }
        if rewrite {
            mode.aiRewrite = .init(connection: Self.connection.id, prompt: "Rewrite it.", context: .init())
            try ConnectionStore.write(ConnectionSet(connections: [Self.connection]), to: supportDir)
        }
        try ModeStore.write(mode, to: modesDir)
        var settings = Settings.defaults
        settings.stt = .init(engine: "parakeet", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        settings.history = .init(enabled: false, retentionDays: 7)
        let controller = DictationController(
            settings: settings, provider: try SpeechEngineProvider(engines: [FixedEngine(text: transcript)], activeId: "parakeet"),
            config: ConfigCache(supportDir: supportDir), history: nil, hud: nil, permits: { _ in true },
            audio: (audio ?? { FakeAudio(url: $0) })(supportDir.appendingPathComponent("capture.wav")),
            insert: { _, _, _, _, _ in true },
            snapshot: { TargetSnapshot(bundleId: "test.bundle") },
            micStatus: { .granted }, accessibilityGranted: { true }, llmClient: llm)
        let channel = sink.map { UsageChannel(sink: $0) }
        controller.attach(usage: channel)
        if trigger == nil { controller.setNextModeOverride(id: mode.id) }
        return Fixture(controller: controller, supportDir: supportDir, channel: channel)
    }

    private func take(_ controller: DictationController, key: String? = nil, style: PressStyle = .holdOrTap) async {
        controller.handleStart(triggerKey: key, pressStyle: style)
        await controller.captureBringUpTask?.value
        controller.handleCommit()
        await controller.dictationTask?.value
    }

    @Test func anInsertedTakeReportsItsModeEngineAndInsertionEvenWithHistoryOff() async throws {
        let sink = Collected()
        let fixture = try fixture(transcript: "hello world", sink: sink)
        defer { try? FileManager.default.removeItem(at: fixture.supportDir) }
        await take(fixture.controller)
        await waitFor { sink.takes.count == 1 }
        let reported = try #require(sink.takes.first)
        #expect(reported.outcome == .inserted)
        #expect(reported.mode == .custom)
        #expect(reported.output == .cursor)
        #expect(reported.engine == .builtIn("parakeet"))
        #expect(reported.insertion == .init(method: .paste, decision: .insert))
        #expect(reported.rewrite == nil)
        #expect(reported.trigger == nil)
        #expect(reported.modeChoice == .oneShot)
        #expect(reported.inputTransport == .usb)
        #expect(reported.agent == nil)
        #expect(reported.stageMillis[.transcribe] != nil)
        #expect(await sink.drained(through: fixture.channel).count == 1)
    }

    @Test(arguments: [true, false])
    func aRewriteReportsItsConnectionAndWhetherItWasUsed(succeeds: Bool) async throws {
        let sink = Collected()
        let fixture = try fixture(transcript: "hello world", rewrite: true, llm: succeeds ? EchoLLM() : FailingLLM(), sink: sink)
        defer { try? FileManager.default.removeItem(at: fixture.supportDir) }
        await take(fixture.controller)
        await waitFor { sink.takes.count == 1 }
        let reported = try #require(sink.takes.first)
        #expect(reported.outcome == (succeeds ? .inserted : .localFallback))
        #expect(reported.rewrite?.connection == .custom)
        #expect(reported.rewrite?.model == .custom)
        #expect(reported.rewrite?.provider == .openaiCompatible)
        #expect(reported.rewrite?.result == (succeeds ? .used : .fellBack))
    }

    @Test(arguments: [("right_option", PressStyle.holdOrTap, UsageTake.KeyKind.modifier), ("cmd+shift+9", .doubleTap, .chord),
                      ("mouse4", .tapToToggle, .mouseButton)])
    func aKeyedTakeReportsItsPressStyleAndKindOfKeyAndThatTheKeyChoseTheMode(
        key: String, style: PressStyle, kind: UsageTake.KeyKind
    ) async throws {
        let sink = Collected()
        let fixture = try fixture(transcript: "hello world", sink: sink, trigger: key)
        defer { try? FileManager.default.removeItem(at: fixture.supportDir) }
        await take(fixture.controller, key: key, style: style)
        await waitFor { sink.takes.count == 1 }
        let reported = try #require(sink.takes.first)
        #expect(reported.trigger == .init(pressStyle: style, key: kind))
        #expect(reported.modeChoice == .triggerKey)
    }

    @Test func aMicrophoneThatFailsToStartReportsTheTransportItWasStartingOn() async throws {
        let sink = Collected()
        let fixture = try fixture(transcript: "hello world", sink: sink, audio: { FakeAudio(url: $0, transport: .bluetooth, fails: true) })
        defer { try? FileManager.default.removeItem(at: fixture.supportDir) }
        fixture.controller.handleStart()
        await fixture.controller.captureBringUpTask?.value
        await waitFor { sink.takes.count == 1 }
        let reported = try #require(sink.takes.first)
        #expect(reported.outcome == .failed(.microphone))
        #expect(reported.inputTransport == .bluetooth)
    }

    @Test func aDevBuildsScriptedCaptureReportsTheMicrophonesTransportAndNoneForAScriptedClip() async throws {
        let sink = Collected()
        var scripted: ScriptedCapture?
        let fixture = try fixture(transcript: "hello world", sink: sink, audio: { url in
            let capture = ScriptedCapture(FakeAudio(url: url))
            scripted = capture
            return capture
        })
        defer { try? FileManager.default.removeItem(at: fixture.supportDir) }
        await take(fixture.controller)
        await waitFor { sink.takes.count == 1 }
        let clip = fixture.supportDir.appendingPathComponent("clip.wav")
        try Data().write(to: clip)
        try #require(scripted).arm(clip)
        fixture.controller.setNextModeOverride(id: "notes")
        await take(fixture.controller)
        await waitFor { sink.takes.count == 2 }
        #expect(sink.takes.map(\.inputTransport) == [.usb, nil])
    }

    @Test func aFailedTranscriptionReportsItsKind() async throws {
        let sink = Collected()
        let fixture = try fixture(transcript: nil, sink: sink)
        defer { try? FileManager.default.removeItem(at: fixture.supportDir) }
        await take(fixture.controller)
        await waitFor { sink.takes.count == 1 }
        #expect(sink.takes.first?.outcome == .failed(.transcription))
    }

    @Test func aTakeCancelledWhileRecordingReportsACancelBeforeRelease() async throws {
        let sink = Collected()
        let fixture = try fixture(transcript: "hello world", sink: sink)
        defer { try? FileManager.default.removeItem(at: fixture.supportDir) }
        fixture.controller.handleStart()
        await fixture.controller.captureBringUpTask?.value
        fixture.controller.cancel()
        await waitFor { sink.takes.count == 1 }
        #expect(sink.takes.first?.outcome == .cancelled(afterRelease: false))
    }

    @Test func anEngagedPressThatIsDroppedIsNoTake() async throws {
        let sink = Collected()
        let fixture = try fixture(transcript: "hello world", sink: sink)
        defer { try? FileManager.default.removeItem(at: fixture.supportDir) }
        fixture.controller.handleEngage(triggerKey: nil)
        fixture.controller.handleEngageDropped(triggerKey: nil)
        await waitFor { !fixture.controller.isBusy }
        await take(fixture.controller)
        let events = await sink.drained(through: fixture.channel)
        #expect(events.count == 1, "\(events)")
        #expect(sink.takes.first?.outcome == .inserted)
    }

    @Test func eachTakeHasItsOwnId() async throws {
        let sink = Collected()
        let fixture = try fixture(transcript: "hello world", sink: sink)
        defer { try? FileManager.default.removeItem(at: fixture.supportDir) }
        await take(fixture.controller)
        fixture.controller.setNextModeOverride(id: "notes")
        await take(fixture.controller)
        await waitFor { sink.takes.count == 2 }
        #expect(Set(sink.takes.map(\.id)).count == 2)
    }

    @Test func aSinkThatNeverReturnsHoldsUpNoTake() async throws {
        let sink = Collected(stalls: true)
        let fixture = try fixture(transcript: "hello world", sink: sink)
        defer { try? FileManager.default.removeItem(at: fixture.supportDir) }
        await take(fixture.controller)
        fixture.controller.setNextModeOverride(id: "notes")
        await take(fixture.controller)
        #expect(fixture.controller.recordsPublished == 2)
        #expect(fixture.controller.lastRecord?.outcome == .inserted)
    }

    @Test func withoutASinkATakeHasNoUsageId() async throws {
        let fixture = try fixture(transcript: "hello world", sink: nil)
        defer { try? FileManager.default.removeItem(at: fixture.supportDir) }
        fixture.controller.handleStart()
        await fixture.controller.captureBringUpTask?.value
        #expect(fixture.controller.usageTake == nil)
        fixture.controller.handleCommit()
        await fixture.controller.dictationTask?.value
        #expect(fixture.controller.lastRecord?.outcome == .inserted)
    }

    @Test func aLateCommandResultIsReportedOnceForItsTake() async {
        let sink = Collected()
        let output = VoiceCommandOutput(
            runner: VoiceCommandRunner(findsInApps: { false }), hud: HUDChannel(hud: nil),
            reporter: TakeReporter(history: nil, replacementUsage: nil))
        let channel = UsageChannel(sink: sink)
        output.attach(usage: channel)
        let take = UUID()
        let late = VoiceCommandOutput.LateResult()
        late.take = take
        late.outcome = .failed(message: "The script exited with 1")
        output.applyLateResult(late)
        late.started = true
        output.applyLateResult(late)
        output.applyLateResult(late)
        #expect(await sink.drained(through: channel) == [.commandResult(take: take, .failed)])
    }

    enum AgentStep: Sendable { case register, notice(AgentReceipt), otherRequest, forget, forgetAll }

    nonisolated static let agentSequences: [([AgentStep], [UsageAgentDelivery])] = [
        ([.register, .notice(.queued("a")), .notice(.sent("a")), .notice(.sent("a"))], [.queued, .sent]),
        ([.register, .notice(.uncertain("a")), .notice(.waiting("a")), .notice(.notSent("a", reason: .stopped)), .notice(.sent("a"))],
         [.uncertain, .waiting, .notSent]),
        ([.register, .notice(.kept("a", reason: .composing)), .notice(.sent("a"))], [.kept]),
        ([.notice(.queued("a")), .register, .notice(.sent("a"))], [.sent]),
        ([.register, .otherRequest, .notice(.sent("a"))], [.sent]),
        ([.register, .forget, .notice(.sent("a"))], []),
        ([.register, .forgetAll, .notice(.sent("a"))], []),
    ]

    @Test(arguments: agentSequences)
    func aLateAgentReceiptIsReportedForItsTakeUntilItSettles(steps: [AgentStep], reported: [UsageAgentDelivery]) async {
        let sink = Collected()
        let output = AgentOutput(hud: HUDChannel(hud: nil), reporter: TakeReporter(history: nil, replacementUsage: nil))
        output.noticesBlocked = { true }
        let channel = UsageChannel(sink: sink)
        output.attach(usage: channel)
        let take = UUID()
        for step in steps {
            switch step {
            case .register: output.rememberSentWords("hi", request: "r1", take: take)
            case .notice(let receipt): output.showNotice(receipt, request: "r1")
            case .otherRequest:
                output.showNotice(.sent("b"), request: "r2")
                output.showNotice(.sent("b"))
            case .forget: output.forgetReceipt(request: "r1")
            case .forgetAll: output.forgetReceipts()
            }
        }
        #expect(await sink.drained(through: channel) == reported.map { .agentDelivery(take: take, $0) })
    }

    @Test func aDeliveryThatSettledAtOnceLeavesNoTakeForALateReceipt() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keyscribe-usage-agent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sink = Collected()
        let output = AgentOutput(hud: HUDChannel(hud: nil), reporter: TakeReporter(history: nil, replacementUsage: nil))
        output.noticesBlocked = { true }
        let channel = UsageChannel(sink: sink)
        output.attach(usage: channel)
        let hub = AgentHub(transport: NoTransport(), scan: { [] }, names: AgentNameStore(directory: dir))
        let (request, receipt) = await output.deliver("hi", to: "s1", via: hub, take: UUID())
        #expect(UsageAgentDelivery(receipt) == .notSent)
        output.showNotice(.sent("backend"), request: request)
        #expect(await sink.drained(through: channel).isEmpty)
    }

    private final class NoTransport: AgentTransport {
        func enqueue(_ command: AgentCommand, for session: String, instance: String?, waitsForInstance: Bool) {}
        func isLive(session: String) -> Bool { false }
        func isLive(instance: String) -> Bool { false }
        func liveness(sessions: Set<String>, instances: Set<String>) -> AgentLiveness { AgentLiveness(sessions: [], instances: []) }
        func forget(session: String) {}
        func withdraw(_ id: String) -> Bool { false }
        func rehello(session: String) {}
        func silence(agents: Set<String>) {}
    }
}
