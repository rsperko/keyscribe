import AppKit
import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct AgentDeliveryWiringTests {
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
        private let lock = NSLock()
        private var lost: (@Sendable () -> Void)?
        init(url: URL) { self.url = url }
        func start(sampleRate: Int) async throws -> URL { url }
        func stop() -> URL? { url }
        func setCaptureLostHandler(_ handler: @escaping @Sendable () -> Void) { lock.withLock { lost = handler } }
        func loseCapture() { lock.withLock { lost }?() }
    }

    private final class Transport: AgentTransport {
        var sent: [(AgentCommand, String)] = []
        var confirms = true
        var uncertainThenConfirmed = false
        var live = true
        var unreachable: Set<String> = []
        var refusal: String?
        var refusalWhenMerging: String?
        var onSubmit: (() -> Void)?
        var onMerge: (() -> Void)?
        var promptBox: String?
        var onCheck: (() -> Void)?
        var onFront: ((String) -> Void)?
        weak var hub: AgentHub?
        func rehello(session: String) {}
        func silence(agents: Set<String>) {}
        func enqueue(_ command: AgentCommand, for session: String, instance: String?, waitsForInstance: Bool) {
            sent.append((command, session))
            if case .front = command { onFront?(command.id); return }
            if case .submit = command { onSubmit?() }
            if case .check(let check, _, let request, _) = command {
                onCheck?()
                guard let promptBox else { return }
                Task { @MainActor [weak hub] in
                    hub?.handle(.checked(request: request, check: check, report: .init(state: .refused, reason: "filled", promptBox: promptBox)))
                }
                return
            }
            if case .submit(_, _, _, _, _, _, _, true) = command, let refusalWhenMerging {
                onMerge?()
                Task { @MainActor [weak hub] in hub?.handle(.refused(request: command.id, reason: refusalWhenMerging)) }
                return
            }
            if let refusal, case .submit = command {
                Task { @MainActor [weak hub] in hub?.handle(.refused(request: command.id, reason: refusal)) }
                return
            }
            if uncertainThenConfirmed {
                Task { @MainActor [weak hub] in
                    hub?.handle(.undelivered(request: command.id, reason: "", handedOff: true))
                    hub?.handle(.submitted(request: command.id, turn: ""))
                }
                return
            }
            guard confirms else { return }
            Task { @MainActor [weak hub] in hub?.handle(.submitted(request: command.id, turn: "")) }
        }
        func isLive(session: String) -> Bool { live && !unreachable.contains(session) }
        func isLive(instance: String) -> Bool { live }
        func liveness(sessions: Set<String>, instances: Set<String>) -> AgentLiveness {
            AgentLiveness(sessions: sessions.filter(isLive(session:)), instances: instances.filter(isLive(instance:)))
        }
        func forget(session: String) {}
        var withdrawable = false
        func withdraw(_ id: String) -> Bool { withdrawable }
    }

    private final class HUDSpy: HUDPresenting {
        var states: [HUDState] = []
        func render(_ state: HUDState) { states.append(state) }
    }

    private final class HangingLLM: LLMClient, @unchecked Sendable {
        let started = Signal()
        let release = Signal()
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            started.fire()
            await release.wait()
            return "rewritten"
        }
    }

    private final class SlowReasoningLLM: LLMClient, @unchecked Sendable {
        let asked = Signal()
        let release = Signal()
        func complete(system: String, user: String, connection: Connection) async throws -> String { "rewritten" }
        func reasoningOutcome(for connection: Connection) async -> ReasoningOutcome? {
            asked.fire()
            await release.wait()
            return nil
        }
    }

    private final class FailingLLM: LLMClient, @unchecked Sendable {
        struct Failure: Error {}
        func complete(system: String, user: String, connection: Connection) async throws -> String { throw Failure() }
    }

    private final class ChoiceRunner: VoiceCommandRunning {
        var onProgress: (@MainActor (VoiceCommandProgress) -> Void)?
        var pendingChoice: VoiceCommandPendingChoice?
        func run(
            transcript: String, places: [VoiceCommandPlace], scripts: [VoiceCommandScript], origin: VoiceCommandOrigin?,
            stillWanted: @escaping @MainActor () -> Bool, onLateResult: @escaping @MainActor (VoiceCommandOutcome) -> Void
        ) async -> VoiceCommandOutcome {
            .done(summary: "", command: "")
        }
    }

    private final class BackRunner: VoiceCommandRunning {
        var onProgress: (@MainActor (VoiceCommandProgress) -> Void)?
        var outcome: VoiceCommandOutcome = .done(summary: "TextEdit", command: "Returns to TextEdit.")
        var whileRunning: @MainActor () -> Void = {}
        private(set) var recorded: [VoiceCommandOrigin] = []
        private(set) var ran: [(transcript: String, origin: VoiceCommandOrigin?)] = []
        func run(
            transcript: String, places: [VoiceCommandPlace], scripts: [VoiceCommandScript], origin: VoiceCommandOrigin?,
            stillWanted: @escaping @MainActor () -> Bool, onLateResult: @escaping @MainActor (VoiceCommandOutcome) -> Void
        ) async -> VoiceCommandOutcome {
            ran.append((transcript, origin))
            whileRunning()
            return stillWanted() ? outcome : .abandoned
        }
        func recordReturn(to origin: VoiceCommandOrigin) { recorded.append(origin) }
        private(set) var sessions: SessionReturns?
        func returnToSessions(_ sessions: SessionReturns?) { self.sessions = sessions }
    }

    private final class Front: AgentFronting, @unchecked Sendable {
        var answer: FrontSession?
        var pane: String?
        var elsewhere: String?
        private(set) var asked = 0
        func focusProblem() async -> String? { pane }
        func answer(among agents: [AgentFrontCandidate], asking: @escaping @MainActor @Sendable (String) -> Void) async -> FrontAnswer {
            if let elsewhere { return .refused(elsewhere) }
            return await shown(among: agents, asking: asking).map { .shown($0) } ?? .nothing
        }
        func refusal() async -> String? { elsewhere }
        init(_ id: String? = nil, window: String? = "cg:3") {
            answer = id.map { FrontSession(id: $0, app: FrontApp(bundle: "com.mitchellh.ghostty", pid: 9, name: "Ghostty", window: window)) }
        }
        func shown(among agents: [AgentFrontCandidate], asking: @escaping @MainActor @Sendable (String) -> Void) async -> FrontSession? {
            asked += 1
            return answer
        }
    }

    private final class SlowFront: AgentFronting, @unchecked Sendable {
        let release = Signal("slow front released")
        private var calls = 0
        func shown(among agents: [AgentFrontCandidate], asking: @escaping @MainActor @Sendable (String) -> Void) async -> FrontSession? {
            calls += 1
            guard calls == 1 else { return nil }
            await release.wait()
            return FrontSession(id: "claude:s2", app: FrontApp(bundle: "com.mitchellh.ghostty", pid: 9, name: "Ghostty", window: "cg:3"))
        }
    }

    private final class BlockedEngine: SpeechEngine, @unchecked Sendable {
        let id = "fixed"
        let displayName = "Blocked"
        let supportsRecognitionBias = false
        let release = Signal("transcription released")
        func loadIfNeeded() async throws {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String {
            await release.wait()
            return "Run the tests."
        }
        func evict() async {}
    }

    private final class Captured: @unchecked Sendable {
        var insertedText: String?
    }

    @MainActor private final class Inputs {
        var latest: UInt64 = 0
        var onInput: ((UInt64) -> Void)?
        func note(at time: UInt64) {
            latest = max(latest, time)
            onInput?(time)
        }
        func typeNow() { note(at: DispatchTime.now().uptimeNanoseconds) }
        func clickNow() { typeNow() }
        func clickSeenBeforeItsCallback() -> () -> Void {
            let time = DispatchTime.now().uptimeNanoseconds
            latest = max(latest, time)
            return { [weak self] in self?.onInput?(time) }
        }
    }

    private final class Returns: @unchecked Sendable {
        var pressed: [Mode.Submit] = []
        var typedBy: String?
        weak var hub: AgentHub?
    }

    private final class FrontWindow: @unchecked Sendable {
        var snapshot: TargetSnapshot
        init(_ snapshot: TargetSnapshot) { self.snapshot = snapshot }
    }

    private final class Registry: @unchecked Sendable {
        var firstStatus = "idle"
        var firstWaitingFor: String?
        var unreadable = false
        var firstPid = 10
        var firstGone = false
        var none = false
        private let held = NSCondition()
        private var _holding = false
        var holding: Bool {
            get { held.withLock { _holding } }
            set { held.withLock { _holding = newValue } }
        }
        func waitWhileHeld() {
            held.withLock {
                while _holding { held.wait() }
            }
        }
        func release() {
            held.withLock {
                _holding = false
                held.broadcast()
            }
        }
    }

    @MainActor private final class Unconnected: AgentDiscovery {
        let kind = AgentKind.pi
        let candidates: [AgentCandidate]
        init(candidates: [AgentCandidate]) { self.candidates = candidates }
        func scan(rereadingTitles: Bool, reusingProcesses: Bool) async -> AgentScan { .found([], AgentScanExtras(candidates: candidates)) }
        func stillRunning(_ remembered: RememberedName) -> Bool { false }
    }

    private struct Rig {
        let controller: DictationController
        let hub: AgentHub
        let transport: Transport
        let hud: HUDSpy
        let captured: Captured
        let history: HistoryStore
        let supportDir: URL
        let registry: Registry
        let audio: FakeAudio
        let returns: Returns
        let inputs: Inputs
        let pasteboard: NSPasteboard

        func cleanUp() {
            pasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: supportDir)
        }

        var sent: [(AgentCommand, String)] { transport.sent }
        var texts: [String] {
            sent.compactMap { if case .submit(_, _, let text, _, _, _, _, _) = $0.0 { text } else { nil } }
        }
    }

    private func agentMode() -> Mode { Mode.agentMode }

    private final class FrontClock: @unchecked Sendable {
        private let lock = NSLock()
        private var instant = ContinuousClock.now
        private var waiting: [UUID: (ContinuousClock.Instant, CheckedContinuation<Void, Never>)] = [:]

        var now: ContinuousClock.Instant { lock.withLock { instant } }
        var wakes: [ContinuousClock.Instant] { lock.withLock { waiting.values.map { $0.0 }.sorted() } }
        var timing: AgentTake.Timing { .init(now: { self.now }, sleepUntil: sleep(until:)) }

        func advance(by duration: Duration) {
            let ready = lock.withLock {
                instant += duration
                let due = waiting.filter { $0.value.0 <= instant }
                for id in due.keys { waiting.removeValue(forKey: id) }
                return due.values.map { $0.1 }
            }
            for continuation in ready { continuation.resume() }
        }

        private func sleep(until deadline: ContinuousClock.Instant) async throws {
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let parked = lock.withLock {
                        guard !Task.isCancelled, instant < deadline else { return false }
                        waiting[id] = (deadline, continuation)
                        return true
                    }
                    if !parked { continuation.resume() }
                }
            } onCancel: {
                lock.withLock { waiting.removeValue(forKey: id) }?.1.resume()
            }
            try Task.checkCancellation()
        }
    }

    private func awaitTask(_ task: Task<Void, Never>?, _ name: String) async {
        guard let task else { return }
        let completed = await finishes { await task.value; return true }
        if completed == nil { task.cancel() }
        #expect(completed == true, "\(name) did not finish")
    }

    private func rig(
        _ transcript: String, modes: [Mode]? = nil, focused: String? = nil,
        connection: Connection? = nil, llm: (any LLMClient)? = nil, voiceCommands: VoiceCommandRunning? = nil,
        namesFile: String? = nil, focus: AgentTerminalFocusing? = nil, firstStatus: String = "idle", firstWaitingFor: String? = nil,
        firstPid: Int = 10,
        historyEnabled: Bool = true, receiptTimeout: Duration = .seconds(8), handOffLimit: Duration = .seconds(60),
        front: FrontWindow? = nil, sessionInFront: Front = Front(),
        glance: (any AgentFronting)? = nil, engine: (any SpeechEngine)? = nil, frontGrace: Duration = .seconds(1), clock: FrontClock? = nil,
        maxRecordingSeconds: Double = RecordingLimit.backstopSeconds, places: (any AgentPlaceReading)? = nil,
        clipboard: String? = nil, pasteboard: ((NSPasteboard) -> Void)? = nil, unconnected: [AgentCandidate] = [],
        hosts: [AgentHostIntegration] = [], addresses: [AgentNativeAddress] = [], discoveries: [any AgentDiscovery] = []
    ) async -> Rig {
        let board = Self.pasteboard(clipboard, pasteboard)
        let glance = glance ?? focused.map { Front($0) }
        let front = front ?? FrontWindow(glance == nil ? TargetSnapshot(bundleId: "test.bundle") : Self.terminal)
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-agent-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try? FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        for mode in modes ?? [agentMode()] { try? ModeStore.write(mode, to: modesDir) }
        if let connection { try? ConnectionStore.write(ConnectionSet(connections: [connection]), to: supportDir) }

        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        settings.history = .init(enabled: historyEnabled, retentionDays: 7)

        let transport = Transport()
        let registry = Registry()
        registry.firstStatus = firstStatus
        registry.firstWaitingFor = firstWaitingFor
        registry.firstPid = firstPid
        let entries: @Sendable () -> [ClaudeRegistryEntry]? = {
            registry.waitWhileHeld()
            return registry.unreadable ? nil : registry.none ? [] : [
                ClaudeRegistryEntry(pid: registry.firstPid, sessionId: "s1", cwd: "/src/keyscribe", name: nil, status: registry.firstStatus, waitingFor: registry.firstWaitingFor),
                ClaudeRegistryEntry(pid: 11, sessionId: "s2", cwd: "/src/keyscribe", name: nil, status: "idle", waitingFor: nil),
            ].filter { !registry.firstGone || $0.sessionId != "s1" }
        }
        let agentsDir = supportDir.appendingPathComponent("agents", isDirectory: true)
        if let namesFile {
            try? FileManager.default.createDirectory(at: agentsDir, withIntermediateDirectories: true)
            try? Data(namesFile.utf8).write(to: agentsDir.appendingPathComponent(AgentNameStore.fileName))
        }
        let hub = AgentHub(
            transport: transport, discovery: [ClaudeDiscovery(scan: { entries() }), Unconnected(candidates: unconnected)] + discoveries,
            names: AgentNameStore(directory: agentsDir), focus: focus, front: sessionInFront, glance: glance,
            receiptTimeout: receiptTimeout, handOffLimit: handOffLimit, scanDeadline: .seconds(30), places: places,
            hosts: hosts, addresses: addresses, hostAllowed: { _ in true }, accessibilityTrusted: { true })
        transport.hub = hub
        await hub.rescan()

        let captured = Captured()
        let returns = Returns()
        returns.hub = hub
        let hud = HUDSpy()
        let history = HistoryStore(supportDir: supportDir)
        let provider = try! SpeechEngineProvider(engines: [engine ?? FixedEngine(text: transcript)], activeId: "fixed")
        let config = ConfigCache(supportDir: supportDir)
        let audio = FakeAudio(url: supportDir.appendingPathComponent("capture.wav"))
        let controller = DictationController(
            settings: settings, provider: provider, config: config,
            history: history, hud: hud, permits: { _ in true },
            audio: audio,
            insert: { _, _, _, text, _ in captured.insertedText = text; return true },
            submitKey: { key in
                returns.pressed.append(key)
                if let session = returns.typedBy { await MainActor.run { returns.hub?.handle(.typed(session: session)) } }
            },
            clipboard: { clipboard },
            agentClipboard: AgentClipboard(pasteboard: board, folder: supportDir.appendingPathComponent("clipboard"), restorePending: {}),
            agentTiming: clock?.timing,
            snapshot: { front.snapshot },
            micStatus: { .granted },
            accessibilityGranted: { true },
            llmClient: llm ?? HTTPLLMClient(),
            voiceCommands: voiceCommands,
            maxRecordingSeconds: maxRecordingSeconds)
        controller.agents = hub
        controller.frontReadingGrace = frontGrace
        let inputs = Inputs()
        controller.inputAfter = { inputs.latest > $0 }
        controller.windowOwner = { _ in nil }
        inputs.onInput = { [weak controller] in controller?.noteUserInput(at: $0) }
        hub.onNotice = { [weak controller] in controller?.showAgentNotice($0, request: $1, conversation: $2) }
        hub.onForget = { [weak controller] in controller?.forgetAgentReceipt(request: $0) }
        hub.onLeftInPromptBox = { [weak controller] request, conversation, handle in
            Task { await controller?.sendLeftInPromptBox(request: request, conversation: conversation, handle: handle) }
        }
        hub.onDelivery = { [weak controller] in controller?.recordAgentDelivery($1, request: $0) }
        controller.agentNoticeDelayOverride = .milliseconds(10)
        return Rig(
            controller: controller, hub: hub, transport: transport, hud: hud, captured: captured, history: history,
            supportDir: supportDir, registry: registry, audio: audio, returns: returns, inputs: inputs, pasteboard: board)
    }

    private static func pasteboard(_ text: String?, _ fill: ((NSPasteboard) -> Void)?) -> NSPasteboard {
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        if let text { pasteboard.setString(text, forType: .string) }
        fill?(pasteboard)
        return pasteboard
    }

    private static func png() throws -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test(arguments: [(["images"], "Sent with 1 image"), ([String](), "Sent with the path to 1 image")])
    func theHUDSaysWhetherTheImageWentWithTheMessage(_ features: [String], _ detail: String) async throws {
        let png = try Self.png()
        let rig = await rig("Look at insert clipboard contents", focused: "claude:s1", pasteboard: { $0.setData(png, forType: .png) })
        defer { rig.cleanUp() }
        rig.hub.handle(.hello(.init(protocolVersion: 1, agent: "claude", agentVersion: "", instance: "i1", session: "claude:s1", pid: 0, features: features)))
        await take(rig)
        guard case .submit(let request, _, _, _, _, _, _, _) = rig.sent.last?.0 else { Issue.record("nothing handed off"); return }
        rig.hub.handle(.submitted(request: request, turn: ""))
        await rig.controller.dictationTask?.value
        #expect(rig.hud.states.contains(.commandDone(summary: "keyscribe", detail: detail)))
    }

    @Test func anEmptyClipboardSaysItsWordsWereSentAsSaid() async throws {
        let rig = await rig("Fix insert clipboard contents", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        guard case .submit(let request, _, let text, _, _, _, _, _) = rig.sent.last?.0 else { Issue.record("nothing handed off"); return }
        #expect(text.lowercased().contains("insert clipboard contents"))
        rig.hub.handle(.submitted(request: request, turn: ""))
        await rig.controller.dictationTask?.value
        #expect(rig.hud.states.contains(.advisory(
            message: "Sent to keyscribe, but the clipboard had nothing to insert, so \u{201C}insert clipboard contents\u{201D} went as words")))
    }

    @Test func anAgentTakeIsTitledByItsConversationFromRecordingThroughTheSend() async throws {
        let rig = await rig("run the tests", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        guard case .submit(let request, _, _, _, _, _, _, _) = rig.sent.last?.0 else { Issue.record("nothing handed off"); return }
        rig.hub.handle(.submitted(request: request, turn: ""))
        await rig.controller.dictationTask?.value
        let titles = rig.hud.states.compactMap { state -> String? in
            switch state {
            case .loadingModel, .transcribing, .waitingForCheck, .rewriting, .commandDone: state.primaryText
            default: nil
            }
        }
        let known = titles.drop { $0 == AgentRecipient.nothingFocused }
        #expect(!known.isEmpty)
        #expect(known.allSatisfy { $0 == "keyscribe" }, "\(titles)")
        #expect(rig.hud.states.contains(.transcribing(mode: "keyscribe", status: "Sending\u{2026}")))
        #expect(rig.hud.states.contains(.commandDone(summary: "keyscribe", detail: "Sent")))
        #expect((await settledEntry(rig))?.summary == "Sent to keyscribe")
    }

    @Test func anAgentTakeReportsTheShippedKindOfAgentItWentTo() async throws {
        let rig = await rig("run the tests", focused: "claude:s1")
        defer { rig.cleanUp() }
        let sink = UsageWiringTests.Collected()
        rig.controller.attach(usage: UsageChannel(sink: sink))
        await take(rig)
        guard case .submit(let request, _, _, _, _, _, _, _) = rig.sent.last?.0 else { Issue.record("nothing handed off"); return }
        rig.hub.handle(.submitted(request: request, turn: ""))
        await rig.controller.dictationTask?.value
        await waitFor { !sink.takes.isEmpty }
        let reported = try #require(sink.takes.first)
        #expect(reported.agent == .builtIn("claude"))
        #expect(reported.mode == .builtIn(Mode.agentModeId))
        #expect(rig.hub.registeredKinds.contains(.claude))
    }

    @Test func aCopiedImageReachesTheAgentAsAFileItCanOpen() async throws {
        let png = try Self.png()
        let rig = await rig("What is wrong here? Insert clipboard contents.", focused: "claude:s1", pasteboard: { $0.setData(png, forType: .png) })
        defer { rig.cleanUp() }
        rig.hub.handle(.hello(.init(protocolVersion: 1, agent: "claude", agentVersion: "", instance: "i1", session: "claude:s1", pid: 0, features: ["images"])))
        await take(rig)
        let folder = rig.supportDir.appendingPathComponent("clipboard")
        let saved = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(saved.count == 1)
        let path = folder.appendingPathComponent(try #require(saved.first)).path
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == png)
        guard case .submit(_, _, let text, _, _, let images, _, _) = rig.sent.last?.0 else { Issue.record("nothing handed off"); return }
        #expect(text == "What is wrong here \(path)?")
        #expect(images == [path])
    }

    @Test func copiedTextStillReachesTheAgentAsText() async throws {
        let rig = await rig("Use insert clipboard as code", focused: "claude:s1", clipboard: "x = 1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.texts.first?.contains("```\nx = 1\n```") == true)
    }

    private func take(_ rig: Rig, mode: String = Mode.agentModeId, readingTheFront: Bool = false) async {
        rig.controller.setNextModeOverride(id: mode)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        if readingTheFront { await rig.controller.agentFrontTask?.value }
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
    }

    private func rosters(_ rig: Rig) -> [AgentRoster?] {
        rig.hud.states.compactMap { if case .recording(_, _, _, _, let agents, _) = $0 { agents } else { nil } }
    }

    private func stoppedRig(
        _ inFront: String?, typed: Bool = true, refusal: String? = "filled", features: [String] = ["fill"], front: Front? = nil
    ) async -> Rig {
        let rig = await rig("Tell keyscribe, run the tests.", glance: front ?? Front(inFront))
        rig.hub.handle(.hello(.init(protocolVersion: 1, agent: "claude", agentVersion: "", instance: "i1", session: "claude:s1", pid: 10, features: features)))
        rig.transport.refusal = refusal
        rig.returns.typedBy = typed ? "claude:s1" : nil
        rig.controller.promptBoxConfirmation = .milliseconds(200)
        return rig
    }

    private func settledEntry(_ rig: Rig) async -> HistoryEntry? {
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return !rig.history.entries().isEmpty
        }
        return rig.history.entries().first
    }

    @Test func aMessageLeftInThePromptBoxOfTheConversationInFrontIsSentWithReturn() async {
        let rig = await stoppedRig("claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.returns.pressed == [.return])
        let entry = await settledEntry(rig)
        #expect(entry?.outcome == .inserted)
        #expect(entry?.summary == "Sent to keyscribe")
    }

    @Test func aMessageLeftInThePromptBoxOfAConversationNotInFrontWaitsThereForTheUser() async {
        let rig = await stoppedRig("claude:s2")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.returns.pressed.isEmpty)
        #expect(rig.hud.states.last == AgentOutput.receiptState(.kept("keyscribe", reason: .inPromptBox(.afterStop)), mode: "Agent", heard: ""))
    }

    @Test func aMessageLeftInThePromptBoxWithNoConversationKnownInFrontWaitsThereForTheUser() async {
        let rig = await stoppedRig(nil)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.returns.pressed.isEmpty)
    }

    @Test func aReturnTheConversationNeverSeesIsReportedAsUncertain() async {
        let rig = await stoppedRig("claude:s1", typed: false)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.returns.pressed == [.return])
        #expect((await settledEntry(rig))?.outcome == .failed)
        #expect(rig.hud.states.last == AgentOutput.receiptState(.uncertain("keyscribe"), mode: "Agent", heard: ""))
    }

    @Test(arguments: ["stopped", "draft", "typedSince", "busy elsewhere"])
    func noOtherRefusalPressesReturn(refusal: String) async {
        let rig = await stoppedRig("claude:s1", refusal: refusal)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.returns.pressed.isEmpty)
    }

    private func merged(_ rig: Rig) -> [Bool] {
        rig.sent.compactMap { if case .submit(_, _, _, _, _, _, _, let merge) = $0.0 { merge } else { nil } }
    }

    @Test func aDictationRefusedForTypedTextInTheConversationInFrontIsJoinedToItAndSentWithReturn() async {
        let rig = await stoppedRig("claude:s1", refusal: "draft", features: ["merge"])
        defer { rig.cleanUp() }
        rig.transport.refusalWhenMerging = "joined"
        await take(rig)
        #expect(merged(rig) == [false, true])
        #expect(rig.returns.pressed == [.return])
        let entry = await settledEntry(rig)
        #expect(entry?.outcome == .inserted)
        #expect(entry?.summary == "Sent to keyscribe with the text in its prompt box")
        #expect(entry?.facts?.first { $0.label == "Delivery" }?.value.contains("sent with the text already in its prompt box") == true)
    }

    @Test func aDictationToAnIdleConversationWithAnEmptyBoxNeverChecksWhatIsInFront() async {
        let plain = Front("claude:s1")
        let merging = Front("claude:s1")
        let without = await stoppedRig(nil, refusal: nil, features: [], front: plain)
        let with = await stoppedRig(nil, refusal: nil, features: ["merge"], front: merging)
        defer {
            try? FileManager.default.removeItem(at: without.supportDir)
            try? FileManager.default.removeItem(at: with.supportDir)
        }
        await take(without)
        await take(with)
        #expect(merged(with) == [false])
        #expect(merging.asked == plain.asked)
        #expect((await settledEntry(with))?.summary == "Sent to keyscribe")
    }

    @Test func aDictationForAConversationNotInFrontNeverJoinsWhatTheUserTyped() async {
        let rig = await stoppedRig("claude:s2", refusal: "draft", features: ["merge"])
        defer { rig.cleanUp() }
        await take(rig)
        #expect(merged(rig) == [false])
        #expect(rig.returns.pressed.isEmpty)
        #expect(rig.hud.states.last == AgentOutput.receiptState(.kept("keyscribe", reason: .composing), mode: "Agent", heard: ""))
    }

    @Test func aConnectorThatNeverSaidItJoinsDraftsIsNeverAskedTo() async {
        let rig = await stoppedRig("claude:s1", refusal: "draft", features: ["fill"])
        defer { rig.cleanUp() }
        await take(rig)
        #expect(merged(rig) == [false])
        #expect(rig.returns.pressed.isEmpty)
    }

    @Test func aJoinedDictationWhoseConversationLeavesTheFrontWaitsInItsPromptBox() async {
        let front = Front("claude:s1")
        let rig = await stoppedRig(nil, refusal: "draft", features: ["merge"], front: front)
        defer { rig.cleanUp() }
        rig.transport.refusalWhenMerging = "joined"
        rig.transport.onMerge = { front.answer = nil }
        await take(rig)
        #expect(merged(rig) == [false, true])
        #expect(rig.returns.pressed.isEmpty)
        #expect(rig.hud.states.last == AgentOutput.receiptState(.kept("keyscribe", reason: .inPromptBox(.joinedDraft)), mode: "Agent", heard: ""))
    }

    @Test func aDictationJoinedToADraftWhileTheConversationWorksIsSentWithReturnAsTyped() async {
        let rig = await workingRig(Front("claude:s1"), features: ["readiness", "fill", "box", "merge"])
        defer { rig.cleanUp() }
        rig.transport.refusal = "joinedMidTurn"
        await take(rig)
        #expect(boxed(rig) == [true])
        #expect(merged(rig) == [true])
        #expect(rig.returns.pressed == [.return])
        #expect((await settledEntry(rig))?.summary == "Sent to keyscribe with the text in its prompt box")
    }

    @Test func aConnectorThatNeverSaidItFillsThePromptBoxIsNotTrustedToHaveFilledIt() async {
        let rig = await stoppedRig("claude:s1", features: ["focus"])
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.returns.pressed.isEmpty)
        #expect((await settledEntry(rig))?.outcome == .failed)
    }

    private func workingRig(
        _ front: Front, said: String = "Use the other file.", features: [String] = ["readiness", "fill", "box"]
    ) async -> Rig {
        let rig = await rig(said, firstStatus: "busy", glance: front)
        rig.hub.handle(.hello(.init(protocolVersion: 1, agent: "claude", agentVersion: "", instance: "i1", session: "claude:s1", pid: 10,
                                    features: features, idle: false, gap: false)))
        rig.transport.refusal = "filled"
        rig.transport.promptBox = "ready"
        rig.controller.frontApp = { front.answer?.app }
        rig.returns.typedBy = "claude:s1"
        rig.controller.promptBoxConfirmation = .milliseconds(200)
        return rig
    }

    private func boxed(_ rig: Rig) -> [Bool] {
        rig.sent.compactMap { if case .submit(_, _, _, _, _, _, let box, _) = $0.0 { box } else { nil } }
    }

    @Test func aDictationForTheWorkingConversationInFrontIsEnteredInItsPromptBoxAsTyped() async {
        let rig = await workingRig(Front("claude:s1"))
        defer { rig.cleanUp() }
        await take(rig)
        #expect(boxed(rig) == [true])
        #expect(rig.returns.pressed == [.return])
        let entry = await settledEntry(rig)
        #expect(entry?.outcome == .inserted)
        #expect(entry?.summary == "Sent to keyscribe")
    }

    @Test func aDictationEnteredInThePromptBoxOfAConversationNoLongerInFrontWaitsThereForTheUser() async {
        let front = Front("claude:s1")
        let rig = await workingRig(front)
        defer { rig.cleanUp() }
        rig.transport.onSubmit = { front.answer = nil }
        await take(rig)
        #expect(boxed(rig) == [true])
        #expect(rig.returns.pressed.isEmpty)
        #expect(rig.hud.states.last == AgentOutput.receiptState(.kept("keyscribe", reason: .inPromptBox(.awaitingReturn)), mode: "Agent", heard: ""))
    }

    @Test(arguments: ["asking", "changed", nil] as [String?])
    func returnIsNeverPressedUnlessTheConnectorSaysTheBoxIsReady(_ promptBox: String?) async {
        let rig = await workingRig(Front("claude:s1"))
        defer { rig.cleanUp() }
        rig.transport.promptBox = promptBox
        rig.hub.promptBoxCheckWait = .milliseconds(100)
        await take(rig)
        #expect(boxed(rig) == [true])
        #expect(rig.returns.pressed.isEmpty)
        #expect(rig.hud.states.last == AgentOutput.receiptState(.kept("keyscribe", reason: .inPromptBox(.awaitingReturn)), mode: "Agent", heard: ""))
    }

    @Test func returnIsNeverPressedWhenFocusMovesWhileTheBoxIsChecked() async {
        let front = Front("claude:s1")
        let rig = await workingRig(front)
        defer { rig.cleanUp() }
        var focused = front.answer?.app
        rig.controller.frontApp = { focused }
        rig.transport.onCheck = { focused = FrontApp(bundle: "com.apple.Safari", pid: 11, name: "Safari", window: "cg:7") }
        await take(rig)
        #expect(boxed(rig) == [true])
        #expect(rig.returns.pressed.isEmpty)
        #expect(rig.hud.states.last == AgentOutput.receiptState(.kept("keyscribe", reason: .inPromptBox(.awaitingReturn)), mode: "Agent", heard: ""))
    }

    @Test(arguments: [false, true])
    func returnIsNeverPressedForAConversationDisconnectedWhileItsBoxIsChecked(afterTheAnswer: Bool) async {
        let front = Front("claude:s1")
        let rig = await workingRig(front)
        defer { rig.cleanUp() }
        let app = front.answer?.app
        if afterTheAnswer {
            rig.controller.frontApp = {
                rig.hub.disconnect("claude:s1")
                return app
            }
        } else {
            rig.controller.frontApp = { app }
            rig.transport.onCheck = { rig.hub.disconnect("claude:s1") }
        }
        await take(rig)
        #expect(boxed(rig) == [true])
        #expect(rig.returns.pressed.isEmpty)
    }

    @Test func returnIsNeverPressedWhenTheConversationIsDisconnectedAndReconnectedAfterItsBoxReadsReady() async {
        let front = Front("claude:s1")
        let rig = await workingRig(front)
        defer { rig.cleanUp() }
        let app = front.answer?.app
        rig.controller.frontApp = { app }
        rig.transport.promptBox = nil
        rig.transport.onCheck = {
            Task { @MainActor in
                guard case .check(let check, _, let request, _)? = rig.sent.last(where: { if case .check = $0.0 { true } else { false } })?.0 else { return }
                rig.hub.handle(.checked(request: request, check: check, report: .init(state: .refused, reason: "filled", promptBox: "ready")))
                rig.hub.disconnect("claude:s1")
                rig.hub.reconnect("claude:s1")
            }
        }
        await take(rig)
        #expect(boxed(rig) == [true])
        #expect(rig.returns.pressed.isEmpty)
    }

    @Test func returnIsNeverPressedWhenTheConversationIsDisconnectedAndReconnectedAfterItsWordsWereFilledIn() async {
        let front = Front("claude:s1")
        let rig = await workingRig(front)
        defer { rig.cleanUp() }
        let app = front.answer?.app
        rig.controller.frontApp = { app }
        rig.transport.refusal = nil
        rig.transport.onSubmit = {
            Task { @MainActor in
                guard let submit = rig.sent.last(where: { if case .submit = $0.0 { true } else { false } })?.0 else { return }
                rig.hub.handle(.refused(request: submit.id, reason: "filled"))
                rig.hub.disconnect("claude:s1")
                rig.hub.reconnect("claude:s1")
            }
        }
        await take(rig)
        #expect(boxed(rig) == [true])
        #expect(rig.returns.pressed.isEmpty)
    }

    @Test func returnIsNeverPressedWhenAnotherPaneOfTheSameWindowComesToFrontWhileTheBoxIsChecked() async {
        let front = Front("claude:s1")
        let rig = await workingRig(front)
        defer { rig.cleanUp() }
        let app = front.answer?.app
        rig.controller.frontApp = { app }
        rig.transport.onCheck = { front.answer = app.map { FrontSession(id: "claude:s2", app: $0) } }
        await take(rig)
        #expect(boxed(rig) == [true])
        #expect(rig.returns.pressed.isEmpty)
        #expect(rig.hud.states.last == AgentOutput.receiptState(.kept("keyscribe", reason: .inPromptBox(.awaitingReturn)), mode: "Agent", heard: ""))
    }

    @Test func aDictationAddedBesideTextTheUserTypedIsLeftForThemToReview() async {
        let rig = await workingRig(Front("claude:s1"))
        defer { rig.cleanUp() }
        rig.transport.refusal = "added"
        await take(rig)
        #expect(rig.returns.pressed.isEmpty)
        #expect(rig.hud.states.last == AgentOutput.receiptState(.kept("keyscribe", reason: .inPromptBox(.besideText)), mode: "Agent", heard: ""))
    }

    @Test func aMessageInThePromptBoxSaysWhyItWaitsThere() {
        #expect(AgentOutput.receiptState(.kept("docs", reason: .inPromptBox(.awaitingReturn)), mode: "Agent", heard: "")
            == .advisory(message: "Not sent to docs: the message is in its prompt box. Review it there and press Return to send it"))
        #expect(AgentOutput.receiptState(.kept("docs", reason: .inPromptBox(.besideText)), mode: "Agent", heard: "")
            == .advisory(message: "Not sent to docs: the message was added to its prompt box after text already there. Review it there and press Return to send it"))
    }

    @Test func aNewConversationTheHostWouldNotStartSaysWhatTheHostSaid() {
        let alone = AgentReceipt.kept("a new bb conversation", reason: .declined(by: "bb", saying: "Enter a prompt or attach a file.", besideText: false))
        #expect(AgentOutput.receiptState(alone, mode: "Agent", heard: "")
            == .advisory(message: "Not sent to a new bb conversation: bb said \u{201C}Enter a prompt or attach a file.\u{201D} Your words are in its prompt box"))
        let beside = AgentReceipt.kept("a new bb conversation", reason: .declined(by: "bb", saying: "Uploads failed.", besideText: true))
        #expect(AgentOutput.receiptState(beside, mode: "Agent", heard: "")
            == .advisory(message: "Not sent to a new bb conversation: bb said \u{201C}Uploads failed.\u{201D} Your words are in its prompt box, after the text already there"))
    }

    @Test func aDictationTheRunningTurnTookInHasThatTurnsReplyHeardForIt() async {
        let rig = await workingRig(Front("claude:s1"))
        defer { rig.cleanUp() }
        rig.hub.handle(.turnStarted(session: "claude:s1", turn: "t1"))
        var origins: [String?] = []
        rig.hub.onResult = { _, _, _, _, origin, _ in origins.append(origin) }
        await take(rig)
        rig.hub.handle(.absorbed(session: "claude:s1", turn: "t1", prompt: AgentPromptDigest.of("Use the other file.")))
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: "Used the other file."))
        #expect(origins == [submittedRequest(rig)])
    }

    @Test func aDictationTheRunningTurnEndedWithoutHasOnlyItsOwnTurnsReplyHeardForIt() async {
        let rig = await workingRig(Front("claude:s1"))
        defer { rig.cleanUp() }
        rig.hub.handle(.turnStarted(session: "claude:s1", turn: "t1"))
        var heard: [(String, String?)] = []
        rig.hub.onResult = { _, _, answer, _, origin, _ in heard.append((answer, origin)) }
        await take(rig)
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: "Finished the earlier work."))
        rig.hub.handle(.turnStarted(session: "claude:s1", turn: "t2", prompt: AgentPromptDigest.of("Use the other file.")))
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: "Used the other file."))
        #expect(heard.filter { $0.1 == submittedRequest(rig) }.map(\.0) == ["Used the other file."])
    }

    @Test func aDictationNeverClaimsATurnThatDidNotTakeItIn() async {
        let rig = await workingRig(Front("claude:s1"))
        defer { rig.cleanUp() }
        rig.hub.handle(.turnStarted(session: "claude:s1", turn: "t1"))
        var origins: [String?] = []
        rig.hub.onResult = { _, _, _, _, origin, _ in origins.append(origin) }
        await take(rig)
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: "Finished the earlier work."))
        rig.hub.handle(.typed(session: "claude:s1"))
        rig.hub.handle(.turnStarted(session: "claude:s1", turn: "t2", prompt: AgentPromptDigest.of("Something else.")))
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: "Something else."))
        #expect(!origins.contains(submittedRequest(rig)))
    }

    @Test func aDictationForAWorkingConversationNotInFrontWaitsForItsTurn() async {
        let rig = await workingRig(Front("claude:s2"), said: "Tell keyscribe, use the other file.")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(boxed(rig).isEmpty)
        #expect(rig.returns.pressed.isEmpty)
        #expect(rig.hud.states.last == AgentOutput.receiptState(.queued("keyscribe"), mode: "Agent", heard: ""))
    }

    @Test func aSubmissionThatGoesThroughNeverPressesReturn() async {
        let rig = await rig("Run the tests.", focused: "claude:s1", glance: Front("claude:s1"))
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.returns.pressed.isEmpty)
        #expect(rig.texts == ["Run the tests."])
    }

    @Test func aHostsRefusalShowsTheHostsReason() {
        #expect(AgentOutput.receiptState(.notSent("docs", reason: .hostRefused("Work bb isn\u{2019}t open.")), mode: "Agent", heard: "")
            == .error(message: "docs didn\u{2019}t take the message: Work bb isn\u{2019}t open. Nothing sent.", action: nil, heard: HeardExcerpt(heard: ""), pastesLast: true))
        #expect(AgentOutput.spokenRefusal(.notSent("docs", reason: .hostRefused("Work bb isn\u{2019}t open.")))
            == "docs didn\u{2019}t take that: Work bb isn\u{2019}t open")
    }

    @Test func aHostsReasonKeepsTheCaseOfTheCopyNameItStartsWith() {
        #expect(AgentOutput.receiptState(.notSent("docs", reason: .hostRefused("bb (Work) isn\u{2019}t open.")), mode: "Agent", heard: "")
            == .error(message: "docs didn\u{2019}t take the message: bb (Work) isn\u{2019}t open. Nothing sent.", action: nil, heard: HeardExcerpt(heard: ""), pastesLast: true))
        #expect(AgentOutput.receiptState(.notSent("docs", reason: .hostRefused("bb no longer lists this thread")), mode: "Agent", heard: "")
            == .error(message: "docs didn\u{2019}t take the message: bb no longer lists this thread. Nothing sent.", action: nil, heard: HeardExcerpt(heard: ""), pastesLast: true))
    }

    @Test func aStoppedConversationSaysWhatHappenedAndHowToGetPastIt() {
        #expect(AgentOutput.receiptState(.notSent("docs", reason: .stopped), mode: "Agent", heard: "")
            == .error(message: "docs\u{2019}s last turn was interrupted, so it takes only a message you type. Nothing sent. Type one there, then dictate again.",
                      action: nil, heard: HeardExcerpt(heard: ""), pastesLast: true))
        #expect(AgentOutput.receiptState(.kept("docs", reason: .inPromptBox(.afterStop)), mode: "Agent", heard: "")
            == .advisory(message: "Not sent to docs: its last turn was interrupted, so the message is waiting in its prompt box. Press Return there to send it"))
    }

    private func submittedRequest(_ rig: Rig) -> String? {
        rig.sent.compactMap { if case .submit(let id, _, _, _, _, _, _, _) = $0.0 { id } else { nil } }.first
    }

    private func heard(_ text: String, connection: String? = nil, origin: String?) -> SpokenResultOutput.Heard {
        .init(conversation: "claude:s1", name: "keyscribe", text: text, connection: connection, origin: origin)
    }

    private func entries(_ rig: Rig, count: Int) async -> [HistoryEntry] {
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return rig.history.entries().count >= count
        }
        rig.controller.waitForHistoryWrites()
        return rig.history.entries()
    }

    private func replied(_ rig: Rig) async -> HistoryEntry? {
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return rig.history.entries().first?.spokenReply != nil
        }
        return rig.history.entries().first
    }

    @Test func aReplyReadAloudIsKeptWithTheTakeThatAskedForIt() async {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        _ = await entries(rig, count: 1)
        rig.controller.recordSpokenReply(heard("keyscribe: The tests pass.", connection: "Local", origin: submittedRequest(rig)))
        let entry = await replied(rig)
        #expect(rig.history.entries().count == 1)
        #expect(entry?.heard == "Run the tests.")
        #expect(entry?.spokenReply?.text == "keyscribe: The tests pass.")
        #expect(entry?.spokenReply?.connection == "Local")
        #expect(entry?.spokenReply?.conversation == "keyscribe")
        #expect(entry?.spokenReply?.answers == nil)
    }

    @Test func aReplyReadAloudKeepsWhatItAnswered() async {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        _ = await entries(rig, count: 1)
        var spoken = heard("keyscribe, answering another agent: The race is fixed.", origin: submittedRequest(rig))
        spoken.cause = .sender(.agent)
        rig.controller.recordSpokenReply(spoken)
        let entry = await replied(rig)
        #expect(entry?.spokenReply?.answers == "agent")
        #expect(entry?.spokenReply?.answersLabel == "Another agent")
    }

    @Test func aReplyReadAloudKeepsItsSpokenAudioWithItsEntryAndSaysWhichVoiceReadIt() async throws {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        let attempts = SpokenAttempts()
        rig.controller.spokenAttempts = attempts
        await take(rig)
        _ = await entries(rig, count: 1)
        let attempt = attempts.begin(text: "keyscribe: The tests pass.", voice: "af_heart")
        _ = attempts.begin(text: "a later preview", voice: "af_heart")
        let original = attempts.begin(text: "keyscribe: The tests pass.", voice: "af_heart")
        var spoken = heard("keyscribe: The tests pass.", origin: submittedRequest(rig))
        spoken.attempt = original
        spoken.reader = .macOS
        spoken.reason = "the natural voice made silent audio"
        var recorded: [(String?, String)] = []
        rig.controller.onSpokenReplyRecorded = { recorded.append(($0.attempt, $1)) }
        rig.controller.recordSpokenReply(spoken)
        attempts.ended(original)
        let entry = try #require(await replied(rig))
        await waitFor { !recorded.isEmpty }
        #expect(recorded.map(\.0) == [original])
        #expect(recorded.map(\.1) == [entry.id])
        #expect(entry.spokenReply?.voice == "macos")
        #expect(entry.spokenReply?.reason == "the natural voice made silent audio")
        #expect(rig.controller.lastSpokenReplyEntry == entry.id)
        #expect(rig.controller.lastHeardReply?.entry == entry.id)
        #expect(!rig.controller.forgetSpokenReplies(["another"]))
        #expect(rig.controller.forgetSpokenReplies([try #require(entry.id)]))
        #expect(rig.controller.lastSpokenReplyEntry == nil)
        _ = attempts.begin(text: "keyscribe: The tests pass.", voice: "af_heart")
        #expect(attempts.attempt(forEntry: try #require(entry.id))?.id == original)
        #expect(attempts.attempt(attempt) == nil)
        attempts.forget(entries: [try #require(entry.id)])
        #expect(attempts.attempt(original) == nil)
    }

    @Test func aReplyHistoryLeavesOutKeepsNoSpokenAudio() async {
        var excluded = agentMode()
        excluded.excludeFromHistory = true
        let rig = await rig("Run the tests.", modes: [excluded], focused: "claude:s1")
        defer { rig.cleanUp() }
        let attempts = SpokenAttempts()
        rig.controller.spokenAttempts = attempts
        var spoken = heard("keyscribe: Done.", origin: nil)
        spoken.attempt = attempts.begin(text: "keyscribe: Done.", voice: "af_heart")
        rig.controller.recordSpokenReply(spoken)
        attempts.ended(spoken.attempt)
        #expect(attempts.attempt(spoken.attempt ?? "") == nil)
        #expect(rig.controller.lastHeardReply?.entry == nil)
        #expect(rig.controller.lastHeardReply?.conversation == spoken.name)
    }

    @Test func aReplyWhoseTakeWasDeletedBeforeItPlayedIsNotOfferedAndKeepsNoAudio() async throws {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        let attempts = SpokenAttempts()
        rig.controller.spokenAttempts = attempts
        await take(rig)
        let taken = try #require(await entries(rig, count: 1).first)
        rig.history.delete(taken)
        var recorded = 0
        rig.controller.onSpokenReplyRecorded = { _, _ in recorded += 1 }
        var spoken = heard("keyscribe: The tests pass.", origin: submittedRequest(rig))
        spoken.attempt = attempts.begin(text: "keyscribe: The tests pass.", voice: "af_heart")
        rig.controller.recordSpokenReply(spoken)
        attempts.ended(spoken.attempt)
        #expect(attempts.attempt(spoken.attempt ?? "") != nil)
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return attempts.attempt(spoken.attempt ?? "") == nil
        }
        #expect(attempts.attempt(spoken.attempt ?? "") == nil)
        #expect(rig.controller.lastSpokenReplyEntry == nil)
        #expect(recorded == 0)
    }

    @Test func aReplyNotReadBecauseItsConversationWasInFrontSaysSoInItsTake() async {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        _ = await entries(rig, count: 1)
        rig.controller.recordUnreadReply(.inFront(name: "keyscribe"), origin: submittedRequest(rig) ?? "")
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return (rig.history.entries().first?.steps?.count ?? 0) >= 2
        }
        let entry = rig.history.entries().first
        #expect(entry?.steps?.map(\.text) == ["Sent to keyscribe", "Not read aloud: keyscribe was in front when it finished"])
        #expect(entry?.summary == "Sent to keyscribe")
        #expect(entry?.outcome == .inserted)
        #expect(entry?.spokenReply == nil)
    }

    @Test(arguments: [
        ("check on keyscribe blue", "claude:s2"), ("check on this conversation", "claude:s1"), ("open session keyscribe blue", "claude:s2"),
        ("rename this conversation to otter", "claude:s1"),
    ])
    func anAgentCommandThatSendsNothingNamesTheConversationItActedOn(said: String, conversation: String) async {
        let rig = await rig(said, focused: "claude:s1", focus: Focus())
        defer { rig.cleanUp() }
        let before = rig.controller.scriptedTakeMarks
        await take(rig)
        let after = rig.controller.scriptedTakeMarks
        #expect(after.receipts == before.receipts)
        #expect(after.acted == before.acted + 1)
        #expect(after.actedOn?.conversation == conversation)
        #expect(after.actedOn?.agent == "claude")
        #expect(after.actedOn?.request == nil)
    }

    @Test func anOpenThatBroughtNothingForwardNamesNoConversation() async {
        let rig = await rig("open session keyscribe blue", focused: "claude:s1", focus: Focus(.none))
        defer { rig.cleanUp() }
        let before = rig.controller.scriptedTakeMarks
        await take(rig)
        #expect(rig.controller.scriptedTakeMarks.acted == before.acted)
    }

    @Test func aReplyToATakeHistoryLeftOutIsNotKeptAnywhere() async {
        var excluded = agentMode()
        excluded.excludeFromHistory = true
        let rig = await rig("Run the tests.", modes: [excluded], focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        rig.controller.recordSpokenReply(heard("keyscribe: The tests pass.", origin: submittedRequest(rig)))
        await waitFor { rig.controller.lastHeardReply != nil }
        rig.controller.waitForHistoryWrites()
        #expect(rig.history.entries().isEmpty)
    }

    @Test func aReplyNoTakeAskedForIsKeptOnItsOwn() async {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.controller.recordSpokenReply(heard("keyscribe: Done.", origin: nil))
        let kept = await entries(rig, count: 1)
        rig.controller.waitForHistoryWrites()
        #expect(kept.map(\.summary) == ["Reply from keyscribe"])
        #expect(kept.map(\.modeName) == ["Agent"])
        #expect(kept.allSatisfy { $0.heard.isEmpty && $0.result.isEmpty && $0.outcome == .command && $0.id != nil })
        #expect(kept.map(\.spokenReply?.text) == ["keyscribe: Done."])
    }

    @Test(arguments: [true, false])
    func aReplyOnItsOwnFollowsHistoryAndTheAgentModesChoice(historyOn: Bool) async {
        var excluded = agentMode()
        excluded.excludeFromHistory = historyOn
        let rig = await rig("Run the tests.", modes: [excluded], focused: "claude:s1", historyEnabled: historyOn)
        defer { rig.cleanUp() }
        rig.controller.recordSpokenReply(heard("keyscribe: Done.", origin: nil))
        await waitFor { rig.controller.lastHeardReply != nil }
        rig.controller.waitForHistoryWrites()
        #expect(rig.history.entries().isEmpty)
    }

    @Test func theTurnAMessageSentFromThePromptBoxStartsIsHeardForItsTake() async {
        let rig = await stoppedRig("claude:s1")
        defer { rig.cleanUp() }
        var origins: [String?] = []
        rig.hub.onResult = { _, _, _, _, origin, _ in origins.append(origin) }
        await take(rig)
        rig.hub.handle(.turnStarted(session: "claude:s1", turn: "t9"))
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: "Renamed."))
        #expect(origins == [submittedRequest(rig)])
    }

    @Test func aPromptBoxReturnTheConversationNeverSeesAwaitsNoTurn() async {
        let rig = await stoppedRig("claude:s1", typed: false)
        defer { rig.cleanUp() }
        var origins: [String?] = []
        rig.hub.onResult = { _, _, _, _, origin, _ in origins.append(origin) }
        await take(rig)
        rig.hub.handle(.typed(session: "claude:s1"))
        rig.hub.handle(.turnStarted(session: "claude:s1", turn: "t9"))
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: "typed by hand"))
        #expect(origins.isEmpty)
    }

    @Test func aPromptBoxMessageThatStartsNoTurnLendsItsTakeToNoLaterTypedTurn() async {
        let rig = await stoppedRig("claude:s1")
        defer { rig.cleanUp() }
        var origins: [String?] = []
        rig.hub.onResult = { _, _, _, _, origin, _ in origins.append(origin) }
        await take(rig)
        #expect(rig.returns.pressed == [.return])
        rig.hub.handle(.typed(session: "claude:s1"))
        rig.hub.handle(.turnStarted(session: "claude:s1", turn: "t9"))
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: "typed by hand"))
        #expect(origins.isEmpty)
    }

    @Test func aTurnStartingLongAfterThePromptBoxMessageIsNotItsTakes() async {
        let rig = await stoppedRig("claude:s1")
        defer { rig.cleanUp() }
        rig.hub.typedTurnWindow = 0.05
        var origins: [String?] = []
        rig.hub.onResult = { _, _, _, _, origin, _ in origins.append(origin) }
        await take(rig)
        await waitFor(within: .milliseconds(100)) { false }
        rig.hub.handle(.turnStarted(session: "claude:s1", turn: "t9"))
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: "something else"))
        #expect(origins.isEmpty)
    }

    @Test func aPaneRenamedJustBeforeRecordingIsReachedByItsNewNameOnceTheReadLandsDuringTheTake() async {
        let reader = AgentPlaceTrackerTests.Reader()
        let rig = await rig("architect, run the tests.", focused: "claude:s2", places: reader)
        defer { rig.cleanUp() }
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        let pane = "/s#pane:p1"
        reader.answers = ["claude:s1": .found(AgentPlace(
            surface: "herdr", labels: [.init(text: "architect", level: .pane, container: pane)], containers: [pane]))]
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(rig.sent.map(\.1) == ["claude:s1"])
        #expect(rig.texts == ["run the tests."])
        #expect(rosters(rig).compactMap { $0?.rows.map(\.name) }.allSatisfy { $0 == ["keyscribe", "keyscribe blue"] })
    }

    @Test func aPressTakesInBridgeEventsStillWaitingBeforeItReadsTheConversations() async {
        let rig = await rig("run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        var drained = 0
        var renamedWhenRead: String?
        rig.hub.drainEvents = {
            drained += 1
            rig.hub.handle(.title(session: "claude:s1", text: "release notes"))
        }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        renamedWhenRead = rig.controller.agentSnapshot?.conversations.first { $0.id == "claude:s1" }?.handle
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(drained >= 1)
        #expect(renamedWhenRead == "release notes")
    }

    private func herdrNamedRig(_ text: String, firstStatus: String = "idle", firstWaitingFor: String? = nil) async -> Rig {
        let reader = AgentPlaceTrackerTests.Reader()
        let rig = await rig(text, focused: "claude:s2", firstStatus: firstStatus, firstWaitingFor: firstWaitingFor, places: reader)
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        let pane = "/s#pane:p1", workspace = "/s#workspace:w9"
        reader.answers = ["claude:s1": .found(AgentPlace(
            surface: "herdr",
            labels: [
                .init(text: "marvin", level: .title, container: pane), .init(text: "cos", level: .agent, container: pane),
                .init(text: "chief", level: .workspace, container: workspace),
            ],
            containers: [pane, workspace]))]
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        return rig
    }

    @Test(arguments: [
        ("Ask cos what's outstanding and what we're waiting on.", "what's outstanding and what we're waiting on."),
        ("Ask Marvin what we should do next.", "what we should do next."),
    ])
    func theNameHerdrShowsAndTheAgentNameBothReachTheConversation(text: String, body: String) async {
        let rig = await herdrNamedRig(text)
        defer { rig.cleanUp() }
        #expect(rig.sent.map(\.1) == ["claude:s1"])
        #expect(rig.texts == [body])
    }

    @Test func aWorkspaceLabelThatLostTheNameIsHeldAndNamesTheConversation() async {
        let rig = await herdrNamedRig("Ask chief what we should do next.")
        defer { rig.cleanUp() }
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains {
            if case .error(let message, _, _, _) = $0 {
                message == "\u{201C}chief\u{201D} is the herdr workspace label of \u{201C}marvin\u{201D}. Nothing sent. Try \u{201C}ask marvin, \u{2026}\u{201D}. Your words are kept for Paste last dictation."
            } else { false }
        })
        #expect(await lastHistoryEntry(rig)?.failureReason == "\u{201C}chief\u{201D} is the herdr workspace label of \u{201C}marvin\u{201D}. Nothing sent.")
    }

    @Test(arguments: ["Check on cos.", "Check on marvin."])
    func aStatusCheckReachesTheConversationByEitherName(text: String) async {
        let rig = await herdrNamedRig(text, firstStatus: "waiting", firstWaitingFor: "permission prompt")
        defer { rig.cleanUp() }
        #expect(rig.sent.isEmpty)
        #expect(showsAnswer(rig, "Status for marvin: waiting for approval. Say \u{201C}open marvin\u{201D} to see it."))
    }

    @Test func aRetryUsesTheNameAPaneTookDuringTheTakeNotTheOneItLeft() async {
        let reader = AgentPlaceTrackerTests.Reader()
        let rig = await rig("Tell zeta green to run the tests.", focused: "claude:s1", places: reader)
        defer { rig.cleanUp() }
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        let pane = "/s#pane:p1"
        reader.answers = ["claude:s1": .found(AgentPlace(
            surface: "herdr", labels: [.init(text: "zeta", level: .pane, container: pane)], containers: [pane]))]
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains {
            if case .error(let message, _, _, _) = $0 {
                message == "No conversation named \u{201C}zeta green\u{201D}. Nothing sent. Try \u{201C}tell zeta, \u{2026}\u{201D}. Your words are kept for Paste last dictation."
            } else { false }
        })
    }

    final class SlowReader: AgentPlaceReading, @unchecked Sendable {
        private let lock = NSLock()
        private var _answers: [String: AgentPlaceAnswer] = [:]
        private var _delay: TimeInterval = 0
        let release = DispatchSemaphore(value: 0)
        private var _blocking = false
        private var _reads = 0
        var reads: Int { lock.withLock { _reads } }
        var answers: [String: AgentPlaceAnswer] {
            get { lock.withLock { _answers } }
            set { lock.withLock { _answers = newValue } }
        }
        var delay: TimeInterval {
            get { lock.withLock { _delay } }
            set { lock.withLock { _delay = newValue } }
        }
        var blocking: Bool {
            get { lock.withLock { _blocking } }
            set { lock.withLock { _blocking = newValue } }
        }
        func read(_ queries: [AgentPlaceQuery]) -> [String: AgentPlaceAnswer] {
            lock.withLock { _reads += 1 }
            if blocking { _ = release.wait(timeout: .now() + 5) }
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            let known = answers
            return Dictionary(uniqueKeysWithValues: queries.map { ($0.id, known[$0.id] ?? .absent) })
        }
    }

    private func architect() -> [String: AgentPlaceAnswer] {
        let pane = "/s#pane:p1"
        return ["claude:s1": .found(AgentPlace(
            surface: "herdr", labels: [.init(text: "architect", level: .pane, container: pane)], containers: [pane]))]
    }

    private struct PressOutcome: Equatable {
        var sent: [String]
        var texts: [String]
        var placeReadStartedOnPress: Bool
        var placeReads: Int
    }

    private func pressWithEveryScanHeld(after events: Int) async -> PressOutcome {
        let reader = SlowReader()
        reader.answers = architect()
        let rig = await rig("architect, run the tests.", focused: "claude:s2", places: reader)
        defer { rig.cleanUp() }
        for index in 0..<events / 2 {
            let session = index.isMultiple(of: 2) ? "claude:s1" : "claude:s2"
            rig.hub.handle(.turnStarted(session: session, turn: "t\(index)"))
            rig.hub.handle(.turnComplete(session: session, reason: "answer", answer: "done", turn: "t\(index)"))
        }
        await rig.hub.scansSettled()
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        rig.registry.holding = true
        let before = reader.reads
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        let started = rig.hub.placeTracker?.reading != nil
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        let outcome = PressOutcome(sent: rig.sent.map(\.1), texts: rig.texts, placeReadStartedOnPress: started, placeReads: reader.reads - before)
        rig.registry.release()
        await rig.hub.scansSettled()
        return outcome
    }

    @Test func aTakeAfterLongTrafficWithEveryScanHeldGoesWhereATakeOnAFreshStartDoes() async {
        let fresh = await pressWithEveryScanHeld(after: 0)
        let replayed = await pressWithEveryScanHeld(after: 10_000)
        #expect(fresh == PressOutcome(sent: ["claude:s1"], texts: ["run the tests."], placeReadStartedOnPress: true, placeReads: 1))
        #expect(replayed == fresh)
    }

    @Test func aTakeWaitingOnALabelReadThatDoesNotFinishIsHeldInsteadOfGoingToTheCurrentConversation() async {
        let reader = SlowReader()
        let rig = await rig("architect, run the tests.", focused: "claude:s2", places: reader)
        defer { rig.cleanUp() }
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        rig.controller.placeNamesGrace = .milliseconds(50)
        reader.answers = architect()
        reader.blocking = true
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.captured.insertedText == nil)
        reader.blocking = false
        reader.release.signal()
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
    }

    @Test func aTakeWhileAConversationsFirstReadIsStillRunningPastTheGraceIsHeld() async {
        let reader = SlowReader()
        reader.answers = architect()
        reader.blocking = true
        let rig = await rig("architect, run the tests.", focused: "claude:s2", places: reader)
        defer { rig.cleanUp() }
        rig.controller.placeNamesGrace = .milliseconds(50)
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.captured.insertedText == nil)
        reader.blocking = false
        reader.release.signal()
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
    }

    @Test func aFirstReadThatFailsIsShownAndTheTakeGoesToTheCurrentConversation() async {
        let reader = SlowReader()
        reader.answers = ["claude:s1": .unknown]
        let rig = await rig("Run the tests.", focused: "claude:s2", places: reader)
        defer { rig.cleanUp() }
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        #expect(rig.hub.placeTracker?.failingSince["claude:s1"] != nil)
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
    }

    @Test func aTakeAfterAFailedReadOfAPlaceReadBeforeKeepsItsNamesAndGoesToTheCurrentConversation() async {
        let reader = SlowReader()
        reader.answers = architect()
        let rig = await rig("Run the tests.", focused: "claude:s2", places: reader)
        defer { rig.cleanUp() }
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        reader.answers = ["claude:s1": .unknown]
        rig.hub.readPlaces()
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        #expect(rig.hub.names["architect"] == "claude:s1")
        #expect(rig.hub.placeTracker?.failingSince["claude:s1"] != nil)
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
    }

    @Test func aTakeNamingAKnownConversationIsSentEvenWhileAnotherConversationsLabelIsUnchecked() async {
        let reader = SlowReader()
        let rig = await rig("Tell keyscribe blue to run the tests.", focused: "claude:s1", places: reader)
        defer { rig.cleanUp() }
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        reader.answers = ["claude:s1": .unknown]
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
    }

    @Test func aTakeWaitsBrieflyForALabelReadStillRunningAndReachesTheRenamedPane() async {
        let reader = SlowReader()
        let rig = await rig("architect, run the tests.", focused: "claude:s2", places: reader)
        defer { rig.cleanUp() }
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        rig.controller.placeNamesGrace = .seconds(3)
        reader.answers = architect()
        reader.delay = 0.3
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s1"])
        #expect(rig.texts == ["run the tests."])
    }

    @Test func whileRecordingTheHUDMarksTheConversationInFrontWithoutMovingIt() async {
        let rig = await rig("Run the tests.", focused: "claude:s2")
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        let roster = try? #require(rosters(rig).last ?? nil)
        #expect(roster?.rows.map(\.name) == ["keyscribe", "keyscribe blue"])
        #expect(roster?.targetName == "keyscribe blue")
    }

    @Test func aPressNoAgentModeCanServeReadsNoPlacesAndFreezesNoConversations() async {
        let reader = SlowReader()
        let rig = await rig("hello", modes: [.direct], focused: "claude:s1", places: reader)
        defer { rig.cleanUp() }
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        let before = reader.reads
        rig.controller.setNextModeOverride(id: Mode.directId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        #expect(!rig.controller.hasFrozenAgentSnapshot)
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        #expect(reader.reads == before)
    }

    @Test func aConnectorThatResumedPollingWithoutAHelloIsReachableAtThePress() async {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.transport.live = false
        rig.hub.refresh()
        #expect(rig.hub.directory.conversations.first { $0.id == "claude:s1" }?.connectorLive == false)
        rig.transport.live = true
        await take(rig)
        #expect(rosters(rig).compactMap { $0 }.first?.rows.first { $0.id == "claude:s1" }?.available == true)
        #expect(rig.sent.map(\.1) == ["claude:s1"])
    }

    @Test func anOrdinaryDictationShowsNoSessionList() async {
        let rig = await rig("hello", modes: [agentMode(), .direct], focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig, mode: Mode.directId)
        #expect(!rosters(rig).isEmpty)
        #expect(rosters(rig).allSatisfy { $0 == nil })
    }

    @Test func aSpokenNameSendsTheRestToThatConversation() async {
        let rig = await rig("Tell keyscribe blue to run the tests.")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
        #expect(rig.texts == ["to run the tests."])
        #expect(rig.captured.insertedText == nil)
    }

    @Test func insertClipboardContentsAfterANameSendsTheClipboardToThatConversation() async {
        let rig = await rig("Tell keyscribe blue, review this. Insert clipboard contents.", clipboard: "func f() {}")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
        #expect(rig.texts.count == 1 && rig.texts[0].hasPrefix("review this") && rig.texts[0].contains("func f() {}"))
    }

    @Test func insertClipboardContentsAloneSendsTheClipboardToTheConversationInFront() async {
        let rig = await rig("Insert clipboard contents.", focused: "claude:s1", clipboard: "func f() {}")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.texts.count == 1 && rig.texts[0].contains("func f() {}") && !rig.texts[0].lowercased().contains("clipboard"))
    }

    @Test func aLeadingNameWithoutTellSendsTheRestToThatConversation() async {
        let rig = await rig("keyscribe what is going on with this right now?", focused: "claude:s2")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s1"])
        #expect(rig.texts == ["what is going on with this right now?"])
    }

    @Test(arguments: [("claude:s1", "claude:s1"), ("claude:s2", "claude:s2")])
    func equallyStrongAddressesSendToTheConversationInFrontBeforeTheAlphabeticallyFirst(front: String, sent: String) async {
        let rig = await rig("Tell blue, run the tests.", focused: front,
                      namesFile: #"{"schema_version":1,"names":{"claude:s1":"web blue","claude:s2":"api blue"}}"#)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == [sent])
        #expect(rig.texts == ["run the tests."])
    }

    @Test(arguments: ["Session to run the build", "Keyscrib run the tests"])
    func aMisheardAddressWithoutTellSendsNothingToTheCurrentConversation(transcript: String) async {
        let rig = await rig(transcript, focused: "claude:s2")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.captured.insertedText == nil)
    }

    @Test func aWordThatSoundsLikeTheCurrentConversationSendsTheWholeTakeThere() async {
        let rig = await rig("Keyscrib run the tests", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s1"])
        #expect(rig.texts == ["Keyscrib run the tests"])
    }

    @Test func aSpokenNameIsNotReplacedByTheCurrentConversationItSoundsLike() async {
        let rig = await rig("Tell keyscribe glue the adapters together", focused: "claude:s2")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s1"])
        #expect(rig.texts == ["glue the adapters together"])
    }

    private static let twoFirst = #"{"schema_version":1,"names":{"claude:s1":"two","claude:s2":"zeta"}}"#

    @Test func aSentenceStartingWithANumberNameGoesWholeToTheCurrentConversation() async {
        let rig = await rig("Two tests failed.", focused: "claude:s2", namesFile: Self.twoFirst)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
        #expect(rig.texts == ["Two tests failed."])
    }

    @Test func tellReachesANumberNameAtADifferentRowAndSessionReachesTheRow() async {
        let told = await rig("Tell two, run tests.", focused: "claude:s2", namesFile: Self.twoFirst)
        defer { try? FileManager.default.removeItem(at: told.supportDir) }
        await take(told)
        #expect(told.sent.map(\.1) == ["claude:s1"])
        #expect(told.texts == ["run tests."])

        let row = await rig("Session two, run tests.", focused: "claude:s1", namesFile: Self.twoFirst)
        defer { try? FileManager.default.removeItem(at: row.supportDir) }
        await take(row)
        #expect(row.sent.map(\.1) == ["claude:s2"])
        #expect(row.texts == ["run tests."])
    }

    @Test func openingANumberNoConversationHasHoldsAndSaysSo() async {
        let focus = Focus()
        let rig = await rig("Open two.", focused: "claude:s1", focus: focus)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(focus.sessions.isEmpty)
        #expect(rig.hud.states.contains { if case .error(let message, _, _, _) = $0 { message == "No conversation named \u{201C}two\u{201D}" } else { false } })
    }

    @Test func sessionBeforeANameAddressesThatConversation() async {
        let rig = await rig("Session keyscribe blue, run unit tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
        #expect(rig.texts == ["run unit tests."])
    }

    @Test func openSessionAndANameOpensThatConversation() async {
        let focus = Focus()
        let rig = await rig("Open session keyscribe blue", focused: "claude:s1", focus: focus)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(focus.sessions == ["claude:s2"])
    }

    @Test func anUnaddressedTakeGoesToTheConversationFocusedAtThePress() async {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s1"])
        #expect(rig.captured.insertedText == nil)
    }

    private func inFront(
        _ transcript: String = "Run the tests.", modes: [Mode]? = nil, press: TargetSnapshot = terminal,
        glance: any AgentFronting = Front("claude:s2"), engine: (any SpeechEngine)? = nil, frontGrace: Duration = .seconds(1)
    ) async -> Rig {
        await rig(transcript, modes: modes, front: FrontWindow(press), glance: glance, engine: engine, frontGrace: frontGrace)
    }

    private func saidNothingFocused(_ rig: Rig) -> Bool {
        rig.hud.states.contains { state in
            guard case .error(let shown, _, _, _) = state else { return false }
            return shown.hasPrefix("\(AgentRecipient.nothingFocused). \(AgentOutput.nothingSent) \(AgentRecipient.nothingFocusedAdvice)")
        }
    }

    private final class ScriptedEngine: SpeechEngine, @unchecked Sendable {
        let id = "fixed"
        let displayName = "Scripted"
        let supportsRecognitionBias = false
        private var lines: [String]
        init(_ lines: [String]) { self.lines = lines }
        func loadIfNeeded() async throws {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String { lines.isEmpty ? "" : lines.removeFirst() }
        func evict() async {}
    }

    @Test func anUnaddressedTakeGoesToTheConversationInFront() async {
        let rig = await inFront()
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
        let roster = try? #require(rosters(rig).last ?? nil)
        #expect(roster?.rows.map(\.name) == ["keyscribe", "keyscribe blue"])
        #expect(roster?.targetName == "keyscribe blue")
        #expect(fact(await lastHistoryEntry(rig), "Chosen by") == "The conversation in front")
    }

    @Test func aLocalAgentStatusAnswerRecordsACommandRatherThanAMessageDelivery() async {
        let rig = await rig("check on keyscribe")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.controller.lastRecord?.outcome == .command)
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains { if case .advisory(let text) = $0 { text.hasPrefix("Status for keyscribe:") } else { false } })
    }

    @Test func anExplicitAddressAffectsOnlyItsOwnRecordingAndTheNextUnnamedOneUsesItsOwnFocus() async {
        let front = Front("claude:s1")
        let rig = await rig("", glance: front, engine: ScriptedEngine(["Tell keyscribe blue to run the tests.", "Run the build."]))
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        await take(rig, readingTheFront: true)
        #expect(rig.sent.map(\.1) == ["claude:s2", "claude:s1"])
        #expect(rig.texts == ["to run the tests.", "Run the build."])
    }

    @Test func theNextUnnamedRecordingFollowsTheFocusCapturedAtItsOwnPress() async {
        let front = Front("claude:s1")
        let rig = await rig("Run the tests.", glance: front)
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        front.answer = Front("claude:s2").answer
        await take(rig, readingTheFront: true)
        #expect(rig.sent.map(\.1) == ["claude:s1", "claude:s2"])
    }

    @Test func focusMovingDuringTheRecordingNeverRedirectsIt() async {
        let front = Front("claude:s1")
        let rig = await rig("Run the tests.", glance: front)
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        await rig.controller.agentFrontTask?.value
        front.answer = Front("claude:s2").answer
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(rig.sent.map(\.1) == ["claude:s1"])
    }

    private final class SilentFront: AgentFronting, @unchecked Sendable {
        let unread: Bool
        let neverAsked: String?
        init(unread: Bool = false, neverAsked: String? = nil) {
            self.unread = unread
            self.neverAsked = neverAsked
        }
        func shown(among agents: [AgentFrontCandidate], asking: @escaping @MainActor @Sendable (String) -> Void) async -> FrontSession? { nil }
        func answer(among agents: [AgentFrontCandidate], asking: @escaping @MainActor @Sendable (String) -> Void) async -> FrontAnswer {
            if let neverAsked { return .neverAsked(bundle: neverAsked, name: "Ghostty") }
            if unread { return .unread }
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            return .nothing
        }
    }

    @Test(arguments: [true, false])
    func aTerminalNeverAllowedUnderAutomationAsksForItOnlyWhenItIsThePressedOneAndKeepsTheWords(_ pressed: Bool) async {
        let bundle = pressed ? "com.mitchellh.ghostty" : "com.googlecode.iterm2"
        let rig = await inFront(glance: SilentFront(neverAsked: bundle))
        defer { rig.cleanUp() }
        rig.controller.appName = { $0 == 9 ? "Ghostty" : nil }
        await take(rig, readingTheFront: true)
        let errors = rig.hud.states.compactMap { if case .error(let shown, let action, _, _) = $0 { (shown, action) } else { nil } }
        let line = pressed
            ? AgentHistoryFacts.frontNeverAsked(app: Branding.appName, terminal: "Ghostty").value
            : "Ghostty didn\u{2019}t answer in time."
        let action: HUDErrorAction? = pressed ? .askAutomation(bundle) : nil
        #expect(rig.sent.isEmpty)
        #expect(errors.contains { $0.0.hasPrefix("\(line) \(AgentOutput.nothingSent)") && $0.0.hasSuffix(AgentOutput.keptHint) && $0.1 == action },
                "\(errors)")
        #expect(!errors.contains { $0.1 == .askAutomation(bundle) } == !pressed)
        #expect(rig.controller.lastResult?.lowercased().contains("run the tests") == true)
        let said = await settledEntry(rig)?.facts?.first { $0.label == AgentHistoryFacts.inFrontLabel }?.value
        #expect(said == line)
    }

    @Test(arguments: [false, true])
    func aTerminalThatDoesNotAnswerTheFrontReadSaysSoAndKeepsTheWords(failsToRead: Bool) async {
        let rig = await inFront(glance: SilentFront(unread: failsToRead), frontGrace: .milliseconds(200))
        defer { rig.cleanUp() }
        rig.controller.appName = { $0 == 9 ? "Ghostty" : nil }
        await take(rig)
        let errors = rig.hud.states.compactMap { if case .error(let shown, _, _, _) = $0 { shown } else { nil } }
        #expect(rig.sent.isEmpty)
        #expect(errors.contains { $0.hasPrefix("Ghostty didn\u{2019}t answer in time. \(AgentOutput.nothingSent)") && $0.hasSuffix(AgentOutput.keptHint) },
                "\(errors)")
        let said = await settledEntry(rig)?.facts?.first { $0.label == AgentHistoryFacts.inFrontLabel }?.value
        #expect(said == "Ghostty didn\u{2019}t answer in time.")
    }

    @Test(arguments: ["Check on this conversation.", "Rename this conversation to auth."])
    func aCommandOnTheConversationInFrontSaysTheTerminalDidNotAnswer(said: String) async {
        let rig = await inFront(said, glance: SilentFront(), frontGrace: .milliseconds(200))
        defer { rig.cleanUp() }
        rig.controller.appName = { $0 == 9 ? "Ghostty" : nil }
        await take(rig)
        let errors = rig.hud.states.compactMap { if case .error(let shown, _, _, _) = $0 { shown } else { nil } }
        let outcome = said.hasPrefix("Rename") ? AgentOutput.nothingRenamed : AgentOutput.nothingSent
        #expect(errors.contains { $0.hasPrefix("Ghostty didn\u{2019}t answer in time. \(outcome)") }, "\(errors)")
        if said.hasPrefix("Rename") {
            let recorded = await settledEntry(rig)?.facts?.first { $0.label == AgentHistoryFacts.inFrontLabel }?.value
            #expect(recorded == "Ghostty didn\u{2019}t answer in time.")
        }
    }

    @Test func switchingPanesBeforeTheFocusReadLandsHoldsTheInstruction() async {
        let slow = SlowFront()
        let rig = await inFront(glance: slow, frontGrace: .seconds(30))
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.inputs.typeNow()
        slow.release.fire()
        await rig.controller.agentFrontTask?.value
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(rig.sent.isEmpty)
        #expect(saidNothingFocused(rig))
        #expect(rosters(rig).compactMap { $0 }.allSatisfy { $0.targetName == nil })
    }

    @Test func inputThatArrivesLateButHappenedBeforeTheReadStillHoldsTheInstruction() async {
        let slow = SlowFront()
        let rig = await inFront(glance: slow, frontGrace: .seconds(30))
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        let switchedAt = DispatchTime.now().uptimeNanoseconds
        slow.release.fire()
        await rig.controller.agentFrontTask?.value
        rig.inputs.note(at: switchedAt)
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(rig.sent.isEmpty)
        #expect(saidNothingFocused(rig))
    }

    @Test func lateInputDropsTheConversationInFrontFromTheHUDAtOnce() async {
        let front = Front("claude:s1")
        let rig = await rig("Run the tests.", glance: front)
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        let switchedAt = (rig.controller.takePressedAt ?? .now()).uptimeNanoseconds + 1
        await rig.controller.agentFrontTask?.value
        #expect(rosters(rig).compactMap { $0 }.last?.targetName == "keyscribe")
        rig.inputs.note(at: switchedAt)
        #expect(rosters(rig).compactMap { $0 }.last?.targetName == nil)
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(rig.sent.isEmpty)
        #expect(saidNothingFocused(rig))
    }

    @Test func aLongTakeKeepsItsConversationInFrontThroughHeavyInputAfterTheRead() async {
        let front = Front("claude:s1")
        let rig = await rig("Run the tests.", glance: front)
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        await rig.controller.agentFrontTask?.value
        for _ in 0..<300 { rig.inputs.typeNow() }
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(rig.sent.map(\.1) == ["claude:s1"])
    }

    @Test func withoutAWayToSeeInputTheConversationInFrontIsNotTrusted() async {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.controller.inputAfter = { _ in nil }
        await take(rig, readingTheFront: true)
        #expect(rig.sent.isEmpty)
        #expect(!saidNothingFocused(rig))
        #expect(rig.hud.states.contains {
            if case .error(let shown, .openAccessibilitySettings?, _, _) = $0 { shown.hasPrefix(AgentTake.unconfirmedLine) } else { false }
        })
    }

    @Test func inputAfterTheFocusReadDoesNotUndoIt() async {
        let front = Front("claude:s1")
        let rig = await rig("Run the tests.", glance: front)
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        await rig.controller.agentFrontTask?.value
        rig.inputs.typeNow()
        front.answer = Front("claude:s2").answer
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(rig.sent.map(\.1) == ["claude:s1"])
    }

    @Test func withNothingFocusedAnExplicitAddressStillSends() async {
        let rig = await rig("Tell keyscribe blue to run the tests.")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
    }

    @Test func withNothingFocusedAnUnnamedInstructionSendsNothingAndSaysWhatToDo() async {
        let rig = await rig("Run the tests.")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.captured.insertedText == nil)
        #expect(saidNothingFocused(rig))
        #expect(AgentRecipient.nothingFocusedLine == "No conversation focused. Open one, or name a conversation in your instruction.")
    }

    @Test func withAPaneRunningSomethingElseInFrontTheHoldNamesItAndStillSaysWhatToDo() async {
        let glance = Front()
        glance.pane = "The focused pane runs dashboard."
        let rig = await rig("Run the tests.", glance: glance)
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains { state in
            guard case .error(let shown, _, _, _) = state else { return false }
            return shown.hasPrefix("No conversation focused. The focused pane runs dashboard. Nothing sent. Open one, or name a conversation in your instruction.")
        })
        #expect(fact(await lastHistoryEntry(rig), "Conversation in front") == "The focused pane runs dashboard.")
    }

    @Test(arguments: [false, true])
    func aTerminalShowingAnotherMachineSaysSoFromTheReadTakenAtThePress(noLocalConversations: Bool) async {
        let glance = Front()
        glance.elsewhere = "herdr is showing cloud box, and \(Branding.appName) can only send to conversations on this Mac."
        glance.pane = "The focused pane runs dashboard."
        let rig = await rig("Run the tests.", glance: glance)
        defer { rig.cleanUp() }
        rig.registry.none = noLocalConversations
        await rig.hub.rescan()
        #expect(rig.hub.frontCandidates.isEmpty == noLocalConversations)
        await take(rig, readingTheFront: true)
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains { state in
            guard case .error(let shown, _, _, _) = state else { return false }
            return shown.hasPrefix("No conversation focused. \(glance.elsewhere!) \(AgentOutput.nothingSent)")
        })
        #expect(fact(await lastHistoryEntry(rig), "Conversation in front") == glance.elsewhere)
    }

    @Test(arguments: ["Tell frontend to run the tests.", "Tell session five to run the build."])
    func anUnknownExplicitAddressNeverFallsBackToTheConversationInFront(_ transcript: String) async {
        let rig = await rig(transcript, focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(!saidNothingFocused(rig))
    }

    @Test func anUnavailableExplicitAddressNeverFallsBackToTheConversationInFront() async {
        let rig = await rig("Tell keyscribe blue to run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.hub.disconnect("claude:s2")
        await take(rig)
        #expect(rig.texts.isEmpty)
        #expect(rig.hud.states.contains { if case .error(let shown, .openAgents(_, ["claude:s2"])?, _, _) = $0 { shown.hasPrefix("keyscribe blue is disconnected.") } else { false } })
    }

    @Test(arguments: ["Select keyscribe blue.", "Choose keyscribe blue."])
    func selectNoLongerPicksAConversationAndLeavesNothingBehind(_ said: String) async {
        let rig = await rig("", glance: Front("claude:s1"), engine: ScriptedEngine([said, "Run the tests."]))
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        await take(rig, readingTheFront: true)
        #expect(rig.sent.map(\.1) == ["claude:s1"])
        #expect(rig.texts == [said])
        #expect(await lastHistoryEntry(rig)?.summary == "Queued for keyscribe")
    }

    @Test func aFollowTheFrontPhraseIsJustAnInstruction() async {
        let rig = await rig("Follow the front.", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s1"])
        #expect(rig.texts == ["Follow the front."])
    }

    @Test func retainedCommandsLeaveTheNextUnnamedRecordingToItsOwnFocus() async {
        let focus = Focus()
        let front = Front("claude:s1")
        let rig = await rig(
            "", focus: focus, glance: front,
            engine: ScriptedEngine(["Open keyscribe blue.", "Check on keyscribe blue.", "Rename this conversation to builder.", "Run the tests."]))
        defer { rig.cleanUp() }
        for _ in 0..<4 { await take(rig, readingTheFront: true) }
        #expect(focus.sessions == ["claude:s2"])
        #expect(rig.hub.handle(of: "claude:s1") == "builder")
        #expect(rig.sent.map(\.1) == ["claude:s1"])
    }

    @Test(arguments: ["Run the tests.", "Rename this conversation to docs", "Check on this conversation."])
    func aTakeStartedInOurOwnWindowNamesItAndActsOnNothingBehindIt(_ transcript: String) async {
        let rig = await inFront(transcript, press: TargetSnapshot(bundleId: "dev.example.own", pid: getpid(), focusedWindowId: "cg:5"),
                                glance: Front("claude:s1"))
        defer { rig.cleanUp() }
        let name = rig.hub.directory.conversation(id: "claude:s1")?.handle
        await take(rig, readingTheFront: true)
        #expect(rig.texts.isEmpty)
        #expect(rig.hub.directory.conversation(id: "claude:s1")?.handle == name)
        #expect(rig.hud.states.contains {
            if case .error(let shown, _, _, _) = $0 { shown.contains("\(Branding.appName)\u{2019}s own window is in front.") } else { false }
        })
    }

    private final class SharedPane: AgentFronting, @unchecked Sendable {
        var tty = "/dev/ttys01"
        let ids: [String]
        let app = FrontApp(bundle: "com.mitchellh.ghostty", pid: 9, name: "Ghostty", window: "cg:3")
        init(_ ids: [String]) { self.ids = ids }
        func shown(among agents: [AgentFrontCandidate], asking: @escaping @MainActor @Sendable (String) -> Void) async -> FrontSession? {
            await answer(among: agents, asking: asking).session
        }
        func answer(among agents: [AgentFrontCandidate], asking: @escaping @MainActor @Sendable (String) -> Void) async -> FrontAnswer {
            let present = ids.filter { id in agents.contains { $0.id == id } }
            let pane = FrontPane(app: app.bundle, tty: tty, multiplexers: [])
            if present.count == 1 { return .shown(FrontSession(id: present[0], app: app), pane: pane) }
            if present.isEmpty { return .nothing }
            return .several(ids: present, app: app, pane: pane)
        }
    }

    enum SharedFrontReply: CaseIterable, Sendable { case own, another, untied, none, refused, late }

    @Test(arguments: [1, 2, 3], SharedFrontReply.allCases)
    func anUnnamedAgentTakeUsesOnlyAConfirmedConversationInAOneTwoOrThreeConversationPane(count: Int, reply: SharedFrontReply) async {
        await sharedPaneTake(count: count, reply: reply)
    }

    enum SharedFrontEdge: Sendable { case disconnected, differentProcess, differentProcessUnsupported, changedPane, unsupported }

    @Test(arguments: [(1, SharedFrontEdge.changedPane), (2, .changedPane), (2, .disconnected),
                      (2, .differentProcess), (2, .differentProcessUnsupported), (2, .unsupported)])
    func anUnnamedAgentTakeDoesNotSendWhenTheSharedPaneCannotBeResolvedOrItsConversationIsDisconnected(scenario: (Int, SharedFrontEdge)) async {
        let (count, edge) = scenario
        await sharedPaneTake(count: count, reply: edge == .changedPane ? .own : .another, edge: edge)
    }

    private func sharedPaneTake(count: Int, reply: SharedFrontReply, edge: SharedFrontEdge? = nil) async {
        let kind = AgentKind(id: "shared", displayName: "Shared Agent", connectorName: "Shared Connector")
        let discovery = ExtensionDiscovery(kind: kind, processStart: { _ in .gone }, isRunning: { _ in true }, processes: { _ in .init() })
        let ids = (1...count).map { "shared:s\($0)" }
        let differentProcess = edge == .differentProcess || edge == .differentProcessUnsupported
        let offersFront = edge != .unsupported && edge != .differentProcessUnsupported
        let pane = SharedPane(differentProcess ? [ids[0], "claude:s2"] : ids)
        let rig = await rig("Run the tests.", front: FrontWindow(Self.terminal), glance: pane, frontGrace: .seconds(30), discoveries: [discovery])
        defer { rig.cleanUp() }
        for (index, id) in ids.enumerated() {
            rig.hub.handle(.hello(.init(protocolVersion: 3, agent: kind.id, agentVersion: "", instance: "i\(index)", session: id, pid: 70,
                                       connectorPid: 71 + index, features: offersFront ? ["readiness", "front"] : ["readiness"], idle: true)))
        }
        await rig.hub.rescan()
        #expect(rig.hub.frontCandidates.filter { $0.pid == 70 }.map(\.id).sorted() == ids)
        if edge == .disconnected {
            rig.hub.disconnect(ids[1])
            rig.transport.sent = []
        }
        var request: String?
        rig.transport.onFront = { wire in
            request = wire
            if edge == .changedPane { pane.tty = "/dev/ttys02" }
            switch reply {
            case .own: rig.hub.handle(.fronted(request: wire, session: ids[0]))
            case .another: rig.hub.handle(.fronted(request: wire, session: "shared:s2"))
            case .untied: rig.hub.handle(.fronted(request: wire, session: "shared:other"))
            case .none: rig.hub.handle(.fronted(request: wire))
            case .refused: rig.hub.handle(.refused(request: wire, reason: "unavailable"))
            case .late: break
            }
        }
        defer { rig.transport.onFront = nil }
        let asked = offersFront && !differentProcess
        if !asked { #expect(await rig.hub.terminalAnswerInFrontWithoutAsking() == .nothing) }
        await take(rig, readingTheFront: true)
        if reply == .late, let request { rig.hub.handle(.fronted(request: request, session: ids[0])) }
        let queries = rig.sent.compactMap { command, _ in
            if case .front(_, let expected, _, false) = command { expected } else { nil }
        }
        #expect(queries == (asked ? [ids[0]] : []))
        let target = if reply == .own && edge == nil { ids[0] }
            else if count > 1 && reply == .another && edge == nil { ids[1] }
            else { nil as String? }
        let delivered = rig.sent.compactMap { command, id in if case .submit = command { id } else { nil } }
        #expect(delivered == (target.map { [$0] } ?? []))
        if !asked {
            #expect(saidNothingFocused(rig))
        } else if target == nil {
            let name = kind.displayName
            let unlisted = reply == .untied || count == 1 && reply == .another
            let expected = edge == .disconnected ? "The conversation in front is disconnected."
                : unlisted && edge == nil ? "The \(name) conversation in front isn’t connected to \(Branding.appName)."
                : "\(name) didn’t confirm which conversation this pane shows, so \(Branding.appName) can’t tell which one is in front."
            #expect(rig.hud.states.contains {
                if case .error(let shown, _, _, _) = $0 { shown.contains(expected) && shown.contains(AgentOutput.nothingSent) } else { false }
            })
        }
    }

    @Test func aConversationInFrontThatWasDisconnectedSendsNothing() async {
        let rig = await inFront(glance: Front("claude:s1"))
        defer { rig.cleanUp() }
        rig.hub.disconnect("claude:s1")
        await take(rig, readingTheFront: true)
        #expect(rig.texts.isEmpty)
        #expect(rig.hud.states.contains { if case .error(let shown, .openAgents(_, ["claude:s1"])?, _, _) = $0 { shown.hasPrefix("The conversation in front is disconnected.") } else { false } })
    }

    @Test func aSpokenNameWinsOverTheConversationInFront() async {
        let rig = await inFront("Tell keyscribe to run the tests.")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s1"])
    }

    @Test func aSpokenNameDoesNotWaitForTheFrontReading() async {
        let slow = SlowFront()
        let rig = await inFront("Tell keyscribe to run the tests.", glance: slow, frontGrace: .seconds(30))
        defer { rig.cleanUp() }
        await take(rig)
        slow.release.fire()
        #expect(rig.sent.map(\.1) == ["claude:s1"])
    }

    @Test func aNameSeveralConversationsShareWaitsForTheFrontReadingToPickTheOneInFront() async {
        let slow = SlowFront()
        let rig = await rig(
            "Tell blue, run the tests.", namesFile: #"{"schema_version":1,"names":{"claude:s1":"api blue","claude:s2":"web blue"}}"#,
            front: FrontWindow(Self.terminal), glance: slow, frontGrace: .seconds(30))
        defer { rig.cleanUp() }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            slow.release.fire()
        }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
    }

    @Test func thePressNeverReadsTheFrontThroughTheReaderThatMayAskForAccess() async {
        let rig = await rig("Run the tests.", front: FrontWindow(Self.terminal), sessionInFront: Front("claude:s2"))
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        #expect(rig.sent.isEmpty)
        #expect(saidNothingFocused(rig))
    }

    @Test(arguments: [
        TargetSnapshot(bundleId: "com.apple.Safari", pid: 4, focusedWindowId: "cg:3"),
        TargetSnapshot(bundleId: "com.mitchellh.ghostty", pid: 9, focusedWindowId: "cg:5"),
    ])
    func aFrontReadingFromAnotherAppOrWindowThanThePressSendsNothing(press: TargetSnapshot) async {
        let rig = await inFront(press: press)
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        #expect(rig.sent.isEmpty)
        #expect(saidNothingFocused(rig))
    }

    @Test func aConversationInFrontThatIsNotInTheListSendsNothing() async {
        let rig = await inFront(glance: Front("claude:s9"))
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        #expect(rig.sent.isEmpty)
        #expect(saidNothingFocused(rig))
    }

    @Test func aFrontReadingThatDoesNotSettleInTimeSendsNothingAndSaysTheAppDidNotAnswer() async {
        let slow = SlowFront()
        let rig = await inFront(glance: slow, frontGrace: .milliseconds(50))
        defer { rig.cleanUp() }
        rig.controller.appName = { _ in nil }
        await take(rig)
        slow.release.fire()
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains { if case .error(let shown, _, _, _) = $0 { shown.hasPrefix("The app in front didn\u{2019}t answer in time.") } else { false } })
    }

    @Test func aFrontReadingThatLandsAfterReleaseAndGraceWhileTranscribingIsIgnored() async {
        let slow = SlowFront()
        let engine = BlockedEngine()
        let rig = await inFront(glance: slow, engine: engine, frontGrace: .milliseconds(50))
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await waitFor(within: .milliseconds(150)) { false }
        slow.release.fire()
        await rig.controller.agentFrontTask?.value
        engine.release.fire()
        await rig.controller.dictationTask?.value
        #expect(rig.sent.isEmpty)
    }

    @Test func aFrontReadingThatLandsAfterItsTakeWasCancelledNeverReachesTheNextTake() async {
        let slow = SlowFront()
        let rig = await inFront(glance: slow)
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        let first = rig.controller.agentFrontTask
        rig.controller.cancel()
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        await rig.controller.agentFrontTask?.value
        slow.release.fire()
        await first?.value
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(rig.sent.isEmpty)
    }

    @Test func anUnknownNameSendsNothingAndInsertsNothing() async {
        let rig = await rig("Tell frontend to run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.captured.insertedText == nil)
    }

    @Test func whileNamesCannotBeLoadedASpokenNameSendsNothing() async {
        let rig = await rig("Tell keyscribe blue to run the tests.", focused: "claude:s1", namesFile: "not json")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.captured.insertedText == nil)
        #expect(rig.hub.directory.conversations.isEmpty)
        #expect(rosters(rig).compactMap { $0 }.last?.namesAvailable == false)
    }

    @Test(arguments: ["Tell my api to run the tests.", "Tell the api to run the tests."])
    func whileNamesCannotBeLoadedANameThatReadsLikeProseStillSendsNothing(transcript: String) async {
        let rig = await rig(transcript, focused: "claude:s1", namesFile: "not json")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.captured.insertedText == nil)
    }

    @Test func whileSavedChoicesCannotBeLoadedEvenARowNumberSendsNothing() async {
        let rig = await rig("Tell session 2 to run the tests.", focused: "claude:s1", namesFile: "not json")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
    }

    @Test func theAddressIsReadBeforeTheTextStagesWhichThenApplyToTheMessageOnly() async {
        var mode = agentMode()
        mode.replacements = .init(includeGlobal: false, rules: [
            .init(heard: "keyscribe blue", replace: "keyscribe", regex: false),
            .init(heard: "tests", replace: "specs", regex: false),
        ])
        let rig = await rig("Tell keyscribe blue to run the tests.", modes: [mode])
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
        #expect(rig.texts == ["to run the specs."])
    }

    @Test func aNameTheReplacementsCorrectIsOpened() async {
        var mode = agentMode()
        mode.replacements = .init(includeGlobal: false, rules: [.init(heard: "Keys Crab", replace: "keyscribe", regex: false)])
        let focus = Focus()
        let rig = await rig("Go to Keys Crab Blue.", modes: [mode], focused: "claude:s1", focus: focus)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(focus.sessions == ["claude:s2"])
        #expect(rig.sent.isEmpty)
    }

    @Test func aLiveEditRightAfterACorrectedNameReachesTheMessage() async {
        var mode = agentMode()
        mode.replacements = .init(includeGlobal: false, rules: [.init(heard: "Keys Crab", replace: "keyscribe", regex: false)])
        let rig = await rig("Tell Keys Crab Blue insert new line hello", modes: [mode], focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
        #expect(rig.texts == ["\nhello"])
    }

    private func slashResumeMode() -> Mode {
        var mode = agentMode()
        mode.replacements = .init(includeGlobal: false, rules: [.init(heard: "slash resume", replace: "/resume", regex: false)])
        return mode
    }

    @Test func aWholeUtteranceRuleAfterANameIsSentToThatConversationAsWritten() async {
        let rig = await rig("tell keyscribe blue slash resume", modes: [slashResumeMode()], focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
        #expect(rig.texts == ["/resume"])
    }

    @Test func aTakeThatIsAWholeUtteranceRuleGoesToTheCurrentConversation() async {
        let rig = await rig("slash resume", modes: [slashResumeMode()], focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s1"])
        #expect(rig.texts == ["/resume"])
    }

    @Test func verbatimTextThatStartsWithTellIsNeverAnAddress() async {
        let rig = await rig("begin verbatim tell keyscribe blue to stop end verbatim", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s1"])
        #expect(rig.texts.first?.contains("tell keyscribe blue to stop") == true)
    }

    @Test func skippingASlowRewriteSendsTheLocalTextToTheAgentAndNeverPastes() async {
        var mode = agentMode()
        mode.aiRewrite = .init(connection: "c", prompt: "Tidy it.")
        let llm = HangingLLM()
        let rig = await rig(
            "Tell keyscribe blue to run the tests.", modes: [mode],
            connection: Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k"), llm: llm)
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await llm.started.wait()
        rig.controller.insertLocalTranscriptNow()
        llm.release.fire()
        await waitFor { !rig.controller.isBusy }

        #expect(rig.captured.insertedText == nil)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
        #expect(rig.texts == ["to run the tests."])
    }

    @Test func aSkipCancelledBeforeItRunsNeverReachesTheNextTake() async {
        var mode = agentMode()
        mode.aiRewrite = .init(connection: "c", prompt: "Tidy it.")
        let llm = HangingLLM()
        let rig = await rig(
            "Tell keyscribe blue to run the tests.", modes: [mode],
            connection: Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k"), llm: llm)
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await llm.started.wait()
        rig.controller.insertLocalTranscriptNow()
        rig.controller.cancel()
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        await waitFor(within: .milliseconds(200)) { false }
        llm.release.fire()

        #expect(rig.sent.isEmpty)
        #expect(rig.controller.isBusy)
        #expect(!rig.hud.states.contains { $0.primaryText == "The recipient was lost. Nothing sent." })
    }

    @Test func aSkipDuringTheReasoningLookupKeepsTheSkipInTheRecord() async {
        var mode = agentMode()
        mode.aiRewrite = .init(connection: "c", prompt: "Tidy it.")
        let llm = SlowReasoningLLM()
        let rig = await rig(
            "Tell keyscribe blue to run the tests.", modes: [mode],
            connection: Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k"), llm: llm)
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await llm.asked.wait()
        let rewriting = rig.controller.dictationTask
        rig.transport.confirms = false
        rig.controller.insertLocalTranscriptNow()
        await waitFor { !rig.sent.isEmpty }
        llm.release.fire()
        await rewriting?.value
        let request = try? #require(rig.sent.first).0.id
        rig.hub.handle(.submitted(request: request ?? "", turn: ""))
        await waitFor { !rig.controller.isBusy }

        #expect(rig.controller.lastRecord?.fallbackReason == "skipped by the user")
        #expect(rig.controller.lastRecord?.fingerprints[.llmOut] == nil)
        #expect(rig.texts == ["to run the tests."])
    }

    @Test func cancellingWhileTheMessageIsBeingSentKeepsTheTruthfulReceipt() async throws {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.transport.confirms = false
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await waitFor { !rig.sent.isEmpty }
        let sent = try #require(rig.sent.first)

        rig.controller.cancel()
        rig.hub.handle(.submitted(request: sent.0.id, turn: ""))
        await rig.controller.dictationTask?.value
        await waitFor { !rig.controller.isBusy }

        #expect(rig.hud.states.contains(.commandDone(summary: "keyscribe", detail: "Sent")))
        #expect(rig.hud.states.last != .hidden)
    }

    @Test func aSpokenPhraseNeverTurnsADictationIntoAnAgentMessage() async {
        var plain = Mode(id: "plain", name: "Plain")
        plain.output = .cursor
        var agent = agentMode()
        agent.triggerPhrases = ["over to agents"]
        let rig = await rig("Tell keyscribe blue to run the tests over to agents", modes: [plain, agent])
        defer { rig.cleanUp() }
        await take(rig, mode: "plain")
        #expect(rig.sent.isEmpty)
        #expect(rig.captured.insertedText?.hasPrefix("Tell keyscribe blue to run the tests over to agents") == true)
    }

    @Test func silenceSendsNothingAndAsksNothing() async {
        let rig = await rig("", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(!rig.hud.states.contains { if case .error = $0 { true } else { false } })
    }

    @Test func aTakeTheTimeLimitCutsOffIsNeverSentToTheAgent() async {
        let rig = await rig("run the tests", focused: "claude:s1", maxRecordingSeconds: 0.05)
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        let stopped = { rig.hud.states.contains { if case .error(let message, _, _, _) = $0 { message.hasPrefix("Stopped at the ") } else { false } } }
        await waitFor { stopped() }
        await rig.controller.dictationTask?.value
        #expect(stopped())
        #expect(rig.sent.isEmpty)
        #expect(rig.controller.lastResult == "run the tests")
    }

    @Test func aNameHeardAfterTheMicrophoneStoppedSelectsNothing() async {
        let rig = await rig("Tell keyscribe blue.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.audio.loseCapture()
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(rig.hud.states.contains(.error(message: "The microphone stopped, so the command did not run.", action: nil)))
    }

    @Test func aMessageToANamedConversationAfterTheMicrophoneStoppedNeitherSendsNorSwitches() async {
        let rig = await rig("Tell keyscribe blue to run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.audio.loseCapture()
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(rig.sent.isEmpty)
    }

    final class Focus: AgentTerminalFocusing, @unchecked Sendable {
        var sessions: [String] = []
        let result: AgentFocusResult
        let askingApp: String?
        var whileFocusing: @MainActor @Sendable () -> Void = {}
        init(_ result: AgentFocusResult = .exact, asking: String? = nil) {
            self.result = result
            askingApp = asking
        }
        func focus(
            session: String, pid: Int, environment: [String: String], stillWanted: @escaping @MainActor @Sendable () -> Bool,
            asking: @escaping @MainActor @Sendable (String) -> Void
        ) async -> AgentFocusResult {
            sessions.append(session)
            if let askingApp { await asking(askingApp) }
            await whileFocusing()
            return result
        }
    }

    @Test func anOpenThatCameForwardWithoutSelectingTheTabInTheSameWindowRecordsNothing() async {
        let runner = BackRunner()
        let rig = await rig("Switch to keyscribe blue.", focused: "claude:s1", voiceCommands: runner, focus: Focus(.app("Ghostty")),
                      front: FrontWindow(Self.terminal), sessionInFront: Front("claude:s1"))
        defer { rig.cleanUp() }
        await take(rig)
        #expect(runner.recorded.isEmpty)
    }

    @Test func anOpenCancelledWhileItMovesFocusRecordsNoReturnDestination() async {
        let runner = BackRunner()
        let front = FrontWindow(Self.textEdit)
        let focus = Focus()
        let rig = await rig("Switch to keyscribe blue.", focused: "claude:s1", voiceCommands: runner, focus: focus, front: front)
        defer { rig.cleanUp() }
        let controller = rig.controller
        focus.whileFocusing = {
            front.snapshot = Self.terminal
            controller.cancel()
        }
        await take(rig)
        #expect(focus.sessions == ["claude:s2"])
        #expect(runner.recorded.isEmpty)
    }

    @Test func aSessionReadInAnotherAppThanThePressIsNotAttachedToThatWindow() async {
        let runner = BackRunner()
        let front = FrontWindow(Self.textEdit)
        let rig = await rig("Switch to keyscribe blue.", focused: "claude:s1", voiceCommands: runner, focus: Focus(), front: front, sessionInFront: Front("claude:s1"))
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        front.snapshot = Self.terminal
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(runner.recorded == [VoiceCommandOrigin(bundleId: "com.apple.TextEdit", pid: 42, windowId: "cg:7")])
    }

    @Test func sleepingWhileGoingBackLeavesTheControllerFreeForTheNextTake() async {
        let runner = BackRunner()
        let rig = await rig("go back", focused: "claude:s1", voiceCommands: runner, focus: Focus())
        defer { rig.cleanUp() }
        runner.whileRunning = rig.controller.handleSystemSleep
        await take(rig)
        #expect(!rig.controller.isBusy)
        #expect(rig.hud.states.last == .hidden)
        #expect(!rig.hud.states.contains(.commandDone(summary: "TextEdit")))
        runner.whileRunning = {}
        await take(rig)
        #expect(runner.ran.count == 2)
        #expect(rig.hud.states.contains(.commandDone(summary: "TextEdit")))
    }

    @Test func systemSleepClosesARunningTerminalScriptGateAtOnce() async {
        let rig = await rig("", focused: "claude:s1")
        defer { rig.cleanUp() }
        let sleeping = StopGate.watching({ true }, every: .seconds(10))
        rig.controller.handleSystemSleep()
        #expect(!sleeping.isOpen)
        await sleeping.finish()
    }

    @Test func aSessionWhoseWindowCannotBeReadIsNotAttachedToACapturedWindow() async {
        let runner = BackRunner()
        let rig = await rig("Switch to keyscribe blue.", focused: "claude:s1", voiceCommands: runner, focus: Focus(),
                      front: FrontWindow(Self.terminal), sessionInFront: Front("claude:s1", window: nil))
        defer { rig.cleanUp() }
        await take(rig)
        #expect(runner.recorded.isEmpty)
    }

    @Test func systemSleepWhileGoingBackOnTheAgentTriggerStopsTheReturn() async {
        let runner = BackRunner()
        let rig = await rig("go back", focused: "claude:s1", voiceCommands: runner, focus: Focus())
        defer { rig.cleanUp() }
        let controller = rig.controller
        runner.whileRunning = { controller.handleSystemSleep() }
        await take(rig)
        #expect(!rig.controller.isBusy)
        #expect(!rig.hud.states.contains(.commandDone(summary: "TextEdit")))
        #expect(rig.history.entries().isEmpty)
    }

    nonisolated private static let textEdit = TargetSnapshot(bundleId: "com.apple.TextEdit", pid: 42, focusedWindowId: "cg:7")
    nonisolated private static let terminal = TargetSnapshot(bundleId: "com.mitchellh.ghostty", pid: 9, focusedWindowId: "cg:3")

    nonisolated private static let hostApp = TargetSnapshot(bundleId: "dev.example.app", pid: 50, focusedWindowId: "cg:7")

    @Test func aConversationCreatedInThePageBeforePressTakesDictationOnItsFirstDiscovery() async throws {
        let host = AgentHostTests.FakeHost()
        let app = AgentHostApp(bundle: "dev.example.app", pid: 50, name: "Example", window: "cg:7", instance: AgentHostTests.instance)
        host.window = app
        let rig = await rig("Plan the release.", front: FrontWindow(Self.hostApp), frontGrace: waitForLimit,
                            hosts: [AgentHostIntegration(kind: AgentHostTests.kind, make: { host })])
        defer { rig.cleanUp() }
        host.conversations = [AgentHostTests.thread("fresh")]
        host.front = .shown(AgentHostTests.location("fresh"), in: app)
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        rig.hub.handle(.hello(.init(protocolVersion: 3, agent: "example", agentVersion: "", instance: "fresh-instance",
                                   session: AgentHostTests.id("fresh"), pid: 0, features: ["shown"])))
        rig.hub.handle(.shown(session: AgentHostTests.id("fresh"), on: true))
        await rig.controller.captureBringUpTask?.value
        await rig.controller.agentFrontTask?.value
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(host.delivered.map(\.0) == ["Plan the release."])
        #expect(host.delivered.map(\.2) == [AgentHostTests.location("fresh")])
        #expect(fact(await lastHistoryEntry(rig), "Chosen by") == "The conversation in front")
        #expect(rosters(rig).compactMap { $0 }.first?.rows.map(\.name) == ["keyscribe", "keyscribe blue"])
    }

    @Test func aPageReportArrivingWithinTheFrontReadingBudgetIsUsed() async throws {
        let host = AgentHostTests.FakeHost()
        let app = AgentHostApp(bundle: "dev.example.app", pid: 50, name: "Example", window: "cg:7", instance: AgentHostTests.instance)
        host.window = app
        host.copy = AgentHostCopy(name: "Example", instance: AgentHostTests.instance, enrolled: true)
        host.conversations = [AgentHostTests.thread("t1")]
        let rig = await rig("Plan the release.", front: FrontWindow(Self.hostApp), frontGrace: waitForLimit,
                            hosts: [AgentHostIntegration(kind: AgentHostTests.kind, make: { host })])
        defer { rig.cleanUp() }
        rig.hub.handle(.hello(.init(protocolVersion: 3, agent: "example", agentVersion: "", instance: "i9",
                                   session: AgentHostTests.id("t1"), pid: 0, features: ["shown"])))
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        try #require(await waitUntilParkedOnHostReport(rig.hub))
        host.front = .shown(AgentHostTests.location("t1"), in: app)
        rig.hub.handle(.shown(session: AgentHostTests.id("t1"), on: true))
        await rig.controller.agentFrontTask?.value
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(host.delivered.map(\.0) == ["Plan the release."])
        #expect(fact(await lastHistoryEntry(rig), "Chosen by") == "The conversation in front")
    }

    nonisolated private static let tickets = AgentNativeAddress(agent: "example") { words in
        guard words.first == "flex", let number = SpokenNumber.read(words.dropFirst(), forms: [.whole, .grouped, .digits]) else { return nil }
        return .init(native: number.value.map { "FLEX-\($0)" }, words: 1 + number.words)
    }

    @Test(arguments: [
        ("tell flex two forty, reply ready", ["reply ready"]),
        ("Tell FLEX-240: reply ready", ["reply ready"]),
        ("tell flex two four zero reply ready", ["reply ready"]),
        ("tell flex 999 reply ready", []),
        ("tell flex two forty two, reply ready", []),
    ])
    func aTakeReadsAHostsOwnAddressesFromTheRosterFrozenAtThePress(said: String, texts: [String]) async {
        let host = AgentHostTests.FakeHost()
        var ticket = AgentHostTests.thread("FLEX-240")
        ticket.explicitName = "Login bug"
        host.conversations = [ticket]
        var integration = AgentHostIntegration(kind: AgentHostTests.kind, make: { host })
        integration.addresses = Self.tickets
        let rig = await rig(said, focused: "claude:s1", hosts: [integration])
        defer { rig.cleanUp() }
        await take(rig)
        #expect(host.delivered.map(\.0) == texts)
        #expect(host.delivered.map(\.2) == texts.map { _ in AgentHostTests.location("FLEX-240") })
        #expect(rig.sent.isEmpty)
    }

    @Test(arguments: ["tell login bug", "tell flex two forty"], [false, true])
    func aNameAloneOffersOpenOnlyForAConversationItsHostCanOpenHoweverItWasNamed(said: String, opens: Bool) async throws {
        let host = AgentHostTests.FakeHost()
        host.opensConversations = opens
        var ticket = AgentHostTests.thread("FLEX-240")
        ticket.explicitName = "Login bug"
        host.conversations = [ticket]
        var integration = AgentHostIntegration(kind: AgentHostTests.kind, make: { host })
        integration.addresses = Self.tickets
        let rig = await rig(said, focused: "claude:s1", hosts: [integration])
        defer { rig.cleanUp() }
        await take(rig)
        let message = try #require(rig.hud.states.compactMap { state in if case .error(let message, _, _, _) = state { message } else { nil } }.last)
        #expect(message.hasPrefix("Only a name was heard"))
        #expect(message.contains("to bring it forward") == opens)
    }

    @Test func aTerminalAgentsAddressIsNarrowedByTheWorkspaceItsPaneShows() async {
        let reader = AgentPlaceTrackerTests.Reader()
        reader.answers = [
            "claude:s1": .found(AgentPlace(surface: "herdr", labels: [], containers: ["/a"], workspace: "app")),
            "claude:s2": .found(AgentPlace(surface: "herdr", labels: [], containers: ["/w"], workspace: "web")),
        ]
        let sessions = AgentNativeAddress(agent: "claude") { words in
            guard words.first == "pane", let number = SpokenNumber.read(words.dropFirst(), forms: [.whole]) else { return nil }
            return .init(native: number.value.map { "s\($0 % 2 + 1)" }, words: 1 + number.words)
        }
        let rig = await rig("tell web pane one, run the tests.", focused: "claude:s1", places: reader, addresses: [sessions])
        defer { rig.cleanUp() }
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        await rig.hub.rescan()
        #expect(Dictionary(uniqueKeysWithValues: rig.hub.nativeRoster.members.map { ($0.id, $0.workspace) }) == ["claude:s1": "app", "claude:s2": "web"])
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
    }

    @Test func aPlaceLabelEqualToAnotherConversationsAddressAsksRatherThanPickingTheAddress() async {
        let reader = AgentPlaceTrackerTests.Reader()
        reader.answers = [
            "claude:s1": .found(AgentPlace(surface: "herdr", labels: [
                .init(text: "marvin", level: .pane, container: "/t1#p"), .init(text: "pane one", level: .tab, container: "/t1"),
            ], containers: ["/t1", "/t1#p"])),
            "claude:s2": .found(AgentPlace(surface: "herdr", labels: [], containers: ["/t2"])),
        ]
        let sessions = AgentNativeAddress(agent: "claude") { words in
            guard words.first == "pane", let number = SpokenNumber.read(words.dropFirst(), forms: [.whole]) else { return nil }
            return .init(native: number.value.map { "s\($0 % 2 + 1)" }, words: 1 + number.words)
        }
        let rig = await rig("tell pane one, run the tests.", focused: "claude:s1", places: reader, addresses: [sessions])
        defer { rig.cleanUp() }
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        await rig.hub.rescan()
        #expect(rig.hub.names["marvin"] == "claude:s1")
        #expect(AgentRecipient.afterVerbNames(rig.hub.sharedNames).contains("pane one"))
        await take(rig)
        #expect(rig.sent.isEmpty)
    }

    @discardableResult
    private func waitUntilParkedOnHostReport(_ hub: AgentHub) async -> Bool {
        await waitFor { hub.parkedOnHostReport }
    }

    @Test func waitingForALatePageReportReadsTheFrontWindowOnlyWhenSomethingArrives() async {
        let host = AgentHostTests.FakeHost()
        let app = AgentHostApp(bundle: "dev.example.app", pid: 50, name: "Example", window: "cg:7", instance: AgentHostTests.instance)
        host.window = app
        host.copy = AgentHostCopy(name: "Example", instance: AgentHostTests.instance, enrolled: true)
        host.conversations = [AgentHostTests.thread("t1")]
        let rig = await rig("Plan the release.", front: FrontWindow(Self.hostApp), frontGrace: waitForLimit,
                            hosts: [AgentHostIntegration(kind: AgentHostTests.kind, make: { host })])
        defer { rig.cleanUp() }
        rig.hub.handle(.hello(.init(protocolVersion: 3, agent: "example", agentVersion: "", instance: "i9",
                                   session: AgentHostTests.id("t1"), pid: 0, features: ["shown"])))
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        await waitUntilParkedOnHostReport(rig.hub)
        #expect(rig.hub.parkedOnHostReport)
        let readsWhileWaiting = host.windowReads
        await waitFor(within: .milliseconds(200)) { false }
        #expect(host.windowReads == readsWhileWaiting)
        host.front = .shown(AgentHostTests.location("t1"), in: app)
        rig.hub.handle(.shown(session: AgentHostTests.id("t1"), on: true))
        await rig.controller.agentFrontTask?.value
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(host.delivered.map(\.0) == ["Plan the release."])
        #expect(fact(await lastHistoryEntry(rig), "Chosen by") == "The conversation in front")
    }

    private func newConversationRig(_ said: String = "Plan the release.", window: String = "cg:7") async -> (Rig, AgentHostTests.FakeHost) {
        let host = AgentHostTests.FakeHost()
        host.window = AgentHostApp(bundle: "dev.example.app", pid: 50, name: "Example", window: window, instance: AgentHostTests.instance)
        let rig = await rig(said, front: FrontWindow(Self.hostApp), hosts: [AgentHostIntegration(kind: AgentHostTests.kind, make: { host })])
        let carrier = AgentHostTests.id("t1")
        rig.hub.handle(.hello(.init(
            protocolVersion: 3, agent: "example", agentVersion: "", instance: "i9", session: carrier, pid: 0, features: ["promptDigest", "start"])))
        rig.hub.handle(.shown(session: carrier, on: false, newConversation: true))
        return (rig, host)
    }

    @Test func aHostWhoseListingHangsDoesNotDelayStartingTheNewConversationInFront() async {
        let (rig, host) = await newConversationRig()
        defer {
            host.scanGate.open()
            rig.cleanUp()
        }
        host.scanGate.closed = true
        let release = Task.detached {
            try? await Task.sleep(for: .seconds(30))
            await MainActor.run { host.scanGate.open() }
        }
        defer { release.cancel() }
        await take(rig, readingTheFront: true)
        #expect(host.scanGate.closed)
        #expect(starts(rig) == ["Plan the release."])
    }

    private func hostPageShowingNothing() async -> (Rig, AgentHostTests.FakeHost) {
        let host = AgentHostTests.FakeHost()
        host.copy = AgentHostCopy(name: "Example Work", instance: AgentHostTests.instance, enrolled: true)
        host.window = AgentHostApp(bundle: "dev.example.app", pid: 50, name: "Example", window: "cg:7", instance: AgentHostTests.instance)
        host.conversations = [AgentHostTests.thread("t1")]
        let rig = await rig("Plan the release.", front: FrontWindow(Self.hostApp), frontGrace: waitForLimit,
                            hosts: [AgentHostIntegration(kind: AgentHostTests.kind, make: { host })])
        rig.hub.handle(.hello(.init(protocolVersion: 3, agent: "example", agentVersion: "", instance: "i9",
                                   session: AgentHostTests.id("t1"), pid: 0, features: ["shown"])))
        return (rig, host)
    }

    @Test func aHostWhoseListingHangsHoldsAnUnreadyPageWithinTheFrontReadingGrace() async {
        let (rig, host) = await hostPageShowingNothing()
        defer {
            host.scanGate.open()
            rig.cleanUp()
        }
        rig.controller.frontReadingGrace = .milliseconds(300)
        host.scanGate.closed = true
        let release = Task.detached {
            try? await Task.sleep(for: .seconds(30))
            await MainActor.run { host.scanGate.open() }
        }
        defer { release.cancel() }
        await take(rig, readingTheFront: true)
        #expect(host.scanGate.closed)
        let line = "Example Work hasn\u{2019}t shown \(Branding.appName) a conversation. Nothing sent."
        #expect(rig.hud.states.contains { if case .error(let message, nil, _, _) = $0 { message.hasPrefix(line) } else { false } })
    }

    @Test func stoppingTheHubWhileAPressWaitsForItsPageEndsTheWaitInsteadOfRereadingTheFront() async {
        let (rig, host) = await hostPageShowingNothing()
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        await waitUntilParkedOnHostReport(rig.hub)
        rig.hub.stop()
        let reads = host.windowReads
        await waitFor(within: .milliseconds(300)) { false }
        #expect(host.windowReads - reads <= 2)
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
    }

    @Test func reportsAboutOtherAgentsAndOtherCopiesDoNotWakeAPressWaitingForItsPage() async {
        let (rig, host) = await hostPageShowingNothing()
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        await waitUntilParkedOnHostReport(rig.hub)
        #expect(rig.hub.parkedOnHostReport)
        let reads = host.windowReads
        let scans = host.scans
        for n in 0..<30 {
            rig.hub.handle(.hello(.init(protocolVersion: 1, agent: "claude", agentVersion: "", instance: "c\(n)", session: "claude:s\(n)", pid: 10, features: [])))
            rig.hub.handle(.shown(session: "claude:s\(n)", on: false))
            rig.hub.handle(.shown(session: AgentHostTests.id("t\(n)", instance: "http://127.0.0.1:10"), on: false))
        }
        await waitFor(within: .milliseconds(100)) { false }
        let wokenByScans = (host.scans - scans) * 3
        #expect(host.windowReads - reads <= wokenByScans, "\(host.windowReads - reads) reads, \(host.scans - scans) scans")
        host.front = .shown(AgentHostTests.location("t1"), in: host.window!)
        rig.hub.handle(.shown(session: AgentHostTests.id("t1"), on: true))
        await rig.controller.agentFrontTask?.value
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(host.delivered.map(\.0) == ["Plan the release."])
    }

    @Test(arguments: ["beforePress", "duringDocumentRead", "afterRefresh", "afterWindowSwitch", "never"])
    func ultimateFocusReportOrderingsResolveTheRightConversationOrHoldCleanly(timing: String) async {
        let home = "/u/.ultimate/projects/app-1234"
        let browser = AgentHostApp(bundle: "com.google.Chrome.app.x", pid: 40, name: "Ultimate", window: "cg:400")
        let project = UltimateHost.Running(home: home, project: .init(root: "/w/app", name: "app"), lock: .init(pid: 9, port: 4747))
        let id53 = AgentSessionID.make(agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: home, native: "53").conversationKey)
        let id61 = AgentSessionID.make(agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: home, native: "61").conversationKey)
        @MainActor final class State {
            var url = "http://ultimate.localhost:4747/?conversation=61"
            var onRead: (@MainActor () -> Void)?
        }
        let state = State()
        let ultimate = UltimateHost(
            home: "/u", enrolled: { [UltimateNamingTests.setup] }, readProjects: { _ in [project] },
            readConversations: { _, _ in .connector([.init(id: "53", handle: "@ultimate", folder: "/w/app"), .init(id: "61", folder: "/w/61")]) },
            readFront: { _, _ in .declined }, show: { _, _ in .unanswered }, retitle: { _, _, _ in false },
            frontApp: { browser },
            documentURL: { _ in
                await MainActor.run {
                    state.onRead?()
                    state.onRead = nil
                    return URL(string: state.url)
                }
            },
            activate: { _, _ in false })
        let snapshot = TargetSnapshot(bundleId: browser.bundle, pid: Int32(browser.pid), focusedWindowId: browser.window)
        let rig = await rig("Plan the release.", front: FrontWindow(snapshot), frontGrace: timing == "never" ? .milliseconds(250) : waitForLimit,
                            hosts: [AgentHostIntegration(kind: UltimateHost.kind, make: { ultimate })])
        defer { rig.cleanUp() }
        for id in [id53, id61] {
            var hello = AgentHostTests.hello(id)
            hello.agent = "ultimate"
            hello.instance = "plugin/" + hello.session
            hello.features = ["shown", "readiness"]
            rig.hub.handle(.hello(hello))
        }
        if timing == "beforePress" {
            rig.hub.handle(.shown(session: id61, on: true, pageConversation: "61"))
        } else if timing == "afterWindowSwitch" {
            rig.hub.handle(.shown(session: id61, on: true, pageConversation: "61"))
            state.url = "http://ultimate.localhost:4747/?conversation=53"
        } else if timing == "duringDocumentRead" {
            state.onRead = { rig.hub.handle(.shown(session: id61, on: true, pageConversation: "61")) }
        }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        if timing == "afterRefresh" {
            await waitUntilParkedOnHostReport(rig.hub)
            rig.hub.handle(.shown(session: id61, on: true, pageConversation: "61"))
        } else if timing == "afterWindowSwitch" {
            await waitUntilParkedOnHostReport(rig.hub)
            rig.hub.handle(.shown(session: id53, on: true, pageConversation: "53"))
        }
        await rig.controller.agentFrontTask?.value
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        let submitted = rig.sent.compactMap { if case .submit(_, let session, let text, _, _, _, _, _) = $0.0 { (session, text) } else { nil } }
        switch timing {
        case "beforePress", "duringDocumentRead", "afterRefresh":
            #expect(submitted.map(\.0) == [id61])
            #expect(submitted.map(\.1) == ["Plan the release."])
        case "afterWindowSwitch":
            #expect(submitted.map(\.0) == [id53])
            #expect(submitted.map(\.1) == ["Plan the release."])
        default:
            #expect(submitted.isEmpty)
            #expect(rig.hud.states.contains { if case .error(let message, nil, _, _) = $0 { message.contains("Ultimate for app") } else { false } })
        }
    }

    enum PageChange: String, CaseIterable, Sendable {
        case none, clickedBeforePress, clickedWhileSpeaking, clickedElsewhereWhileSpeaking, typedWhileSpeaking, clickedAfterRelease
        case severalBoxesAtPress, clickedBeforePressOnAnOlderConnector, clickedWhileSpeakingOnAnOlderConnector, clickedTwiceWhileSpeaking
        case clickedIntoSeveralBoxesWhileSpeaking, clickedAnotherWindowWithADialogWhileSpeaking
        case showsAConversationNotListedYet, composerNotReadyAtPressThenReady, olderReportAfterAFreshNoAndAnUnansweredRead
    }

    @Test(arguments: PageChange.allCases)
    func aTakeGoesToTheBoxThePageShowsWhenAsked(change: PageChange) async {
        let home = "/u/.ultimate/projects/app-1234"
        let browser = AgentHostApp(bundle: "com.google.Chrome.app.x", pid: 40, name: "Ultimate", window: "cg:400")
        let project = UltimateHost.Running(home: home, project: .init(root: "/w/app", name: "app"), lock: .init(pid: 9, port: 4747))
        @MainActor final class Page {
            var shows = "62"; var problem: String?; var answers = true; var reads = 0; var front: AgentHostApp?; var lists70 = false
        }
        let page = Page()
        page.front = browser
        let ultimate = UltimateHost(
            home: "/u", enrolled: { [UltimateNamingTests.setup] }, readProjects: { _ in [project] },
            readConversations: { _, _ in
                await MainActor.run {
                    .connector([.init(id: "61", folder: "/w/61"), .init(id: "62", folder: "/w/62")]
                               + (page.lists70 ? [.init(id: "70", folder: "/w/70")] : []))
                }
            },
            readFront: { _, _ in
                await MainActor.run {
                    page.reads += 1
                    guard page.answers else { return .declined }
                    return .answered(UltimateHost.Report(
                        conversation: page.problem == nil ? page.shows : nil, pageConversation: nil, on: page.problem == nil,
                        newConversation: false, problem: page.problem))
                }
            },
            show: { _, _ in .unanswered }, retitle: { _, _, _ in false }, frontApp: { page.front },
            documentURL: { app in app.bundle == browser.bundle ? URL(string: "http://ultimate.localhost:4747/") : nil }, activate: { _, _ in false })
        let snapshot = TargetSnapshot(bundleId: browser.bundle, pid: Int32(browser.pid), focusedWindowId: browser.window)
        let rig = await rig("Ping.", front: FrontWindow(snapshot), frontGrace: .seconds(1),
                            hosts: [AgentHostIntegration(kind: UltimateHost.kind, make: { ultimate })])
        defer { rig.cleanUp() }
        var front = FrontApp(bundle: browser.bundle, pid: browser.pid, name: browser.name, window: browser.window)
        rig.controller.frontApp = { front }
        func id(_ native: String) -> String {
            AgentSessionID.make(agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: home, native: native).conversationKey)
        }
        func greet(_ native: String) {
            var hello = AgentHostTests.hello(id(native))
            hello.agent = "ultimate"
            hello.features = ["shown", "readiness"]
            hello.instance = "ultimate-\(native)"
            rig.hub.handle(.hello(hello))
        }
        for native in ["61", "62"] { greet(native) }
        rig.hub.handle(.shown(session: id("62"), on: true))
        await rig.hub.refreshHostsForPress()
        switch change {
        case .clickedBeforePress:
            page.shows = "61"
            rig.inputs.clickNow()
        case .clickedBeforePressOnAnOlderConnector:
            page.answers = false
            page.shows = "61"
            rig.inputs.clickNow()
        case .severalBoxesAtPress:
            page.problem = "Ultimate shows several message boxes (ultimate 61, ultimate 62). Click in the one to use, or say its name."
        case .showsAConversationNotListedYet:
            page.shows = "70"
            page.lists70 = true
            greet("70")
        case .olderReportAfterAFreshNoAndAnUnansweredRead:
            page.problem = "Ultimate shows several message boxes (ultimate 61, ultimate 62). Click in the one to use, or say its name."
            Task { @MainActor in
                while page.reads == 0 { try? await Task.sleep(for: .milliseconds(5)) }
                try? await Task.sleep(for: .milliseconds(50))
                page.answers = false
                rig.hub.handle(.shown(session: id("61"), on: true))
            }
        case .composerNotReadyAtPressThenReady:
            page.problem = "Ultimate\u{2019}s composer is not ready."
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                page.problem = nil
                rig.hub.handle(.shown(session: id("62"), on: true))
            }
        default: break
        }
        await waitFor(within: .milliseconds(20)) { false }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        await rig.controller.agentFrontTask?.value
        switch change {
        case .clickedWhileSpeaking:
            page.shows = "61"
            rig.inputs.clickNow()
        case .clickedElsewhereWhileSpeaking:
            rig.inputs.clickNow()
            front = FrontApp(bundle: "com.tinyspeck.slackmacgap", pid: 77, name: "Slack", window: "cg:9")
            page.front = AgentHostApp(bundle: "com.tinyspeck.slackmacgap", pid: 77, name: "Slack", window: "cg:9")
            page.problem = "The page has no focus."
        case .typedWhileSpeaking:
            rig.inputs.typeNow()
        case .clickedWhileSpeakingOnAnOlderConnector:
            page.answers = false
            page.shows = "61"
            rig.inputs.clickNow()
        case .clickedTwiceWhileSpeaking:
            page.shows = "61"
            rig.inputs.clickNow()
            page.shows = "62"
            rig.inputs.clickNow()
            await rig.controller.agentFrontTask?.value
            page.shows = "61"
            rig.inputs.clickNow()
        case .clickedIntoSeveralBoxesWhileSpeaking:
            page.problem = "Ultimate shows several message boxes (ultimate 61, ultimate 62). Click in the one to use, or say its name."
            rig.inputs.clickNow()
        case .clickedAnotherWindowWithADialogWhileSpeaking:
            rig.inputs.clickNow()
            page.front = AgentHostApp(bundle: browser.bundle, pid: browser.pid, name: browser.name, window: "cg:401")
            front = FrontApp(bundle: browser.bundle, pid: browser.pid, name: browser.name, window: "cg:401")
            page.problem = "A dialog covers Ultimate\u{2019}s composer."
        default: break
        }
        await rig.controller.agentFrontTask?.value
        rig.controller.handleCommit()
        if change == .clickedAfterRelease {
            page.shows = "61"
            rig.inputs.clickNow()
        }
        await rig.controller.dictationTask?.value
        let sent = rig.sent.compactMap { if case .submit(_, let session, _, _, _, _, _, _) = $0.0 { session } else { nil } }
        let errors = rig.hud.states.compactMap { if case .error(let shown, _, _, _) = $0 { shown } else { nil } }
        switch change {
        case .none, .clickedElsewhereWhileSpeaking, .typedWhileSpeaking, .clickedAfterRelease,
             .clickedWhileSpeakingOnAnOlderConnector, .clickedAnotherWindowWithADialogWhileSpeaking:
            #expect(sent == [id("62")], "\(errors)")
        case .clickedBeforePressOnAnOlderConnector:
            #expect(sent.isEmpty, "\(errors)")
            #expect(errors.contains { $0.hasPrefix(AgentRecipient.nothingFocused) }, "\(errors)")
        case .clickedBeforePress, .clickedWhileSpeaking, .clickedTwiceWhileSpeaking:
            #expect(sent == [id("61")], "\(errors)")
        case .showsAConversationNotListedYet:
            #expect(sent == [id("70")], "\(errors)")
        case .composerNotReadyAtPressThenReady:
            #expect(sent == [id("62")], "\(errors)")
        case .olderReportAfterAFreshNoAndAnUnansweredRead:
            #expect(sent.isEmpty, "\(errors)")
        case .severalBoxesAtPress, .clickedIntoSeveralBoxesWhileSpeaking:
            #expect(sent.isEmpty)
            #expect(errors.contains { $0.contains("several message boxes (ultimate 61, ultimate 62)") }, "\(errors)")
        }
        #expect(page.reads >= 1)
        if change == .clickedWhileSpeaking {
            let read = await settledEntry(rig)?.facts?.first { $0.label == AgentHistoryFacts.frontReadLabel }?.value
            #expect(read?.hasSuffix("again after your click or key") == true, "\(String(describing: read))")
        }
    }

    enum PressOrigin: String, CaseIterable, Sendable { case sameWindow, anotherWindow, anotherPid, none, addressNamesAnotherConversation, anotherWindowThenAClickAndAnUnansweredRead
        case anotherWindowThenAClickAndSeveralBoxes, addressRecheckOutlastsTheWait, sameWindowThenAClickAndSeveralBoxes, recheckFindsNoPage
        case foreignWindow, foreignWindowAnotherPid
    }

    @Test(arguments: PressOrigin.allCases)
    func aFocusedReadBesideThePagesOwnConversationDeliversOnlyFromThePressWindowAndAFailedTakeNamesTheCheck(origin: PressOrigin) async {
        let home = "/u/.ultimate/projects/app-1234"
        let browser = AgentHostApp(bundle: "com.google.Chrome.app.x", pid: 40, name: "Ultimate", window: "cg:1")
        let project = UltimateHost.Running(home: home, project: .init(root: "/w/app", name: "app"), lock: .init(pid: 9, port: 4747))
        let page = [.addressNamesAnotherConversation, .addressRecheckOutlastsTheWait, .recheckFindsNoPage].contains(origin) ? "77" : "93"
        let answer = Data(#"{"result":{"read":true,"focused":true,"conversation":77,"pageConversation":"\#(page)"}}"#.utf8)
        @MainActor final class Reads {
            var count = 0, addressReads = 0, stalled = false, released = false
            var held: [CheckedContinuation<Void, Never>] = []
            func hold(_ waiter: CheckedContinuation<Void, Never>) { released ? waiter.resume() : held.append(waiter) }
            func release() { released = true; held.forEach { $0.resume() }; held = [] }
        }
        let reads = Reads()
        let ultimate = UltimateHost(
            home: "/u", enrolled: { [UltimateNamingTests.setup] }, readProjects: { _ in [project] },
            readConversations: { _, _ in .connector(["93", "77", "64", "26"].map { .init(id: $0, folder: "/w/\($0)") }) },
            readFront: { _, _ in
                let count = await MainActor.run { reads.count += 1; return reads.count }
                guard count > 1 else { return UltimateHost.freshRead(answer) }
                switch origin {
                case .anotherWindowThenAClickAndAnUnansweredRead: return .silent
                case .anotherWindowThenAClickAndSeveralBoxes, .sameWindowThenAClickAndSeveralBoxes:
                    return UltimateHost.freshRead(Data(#"{"result":{"read":true,"focused":true,"conversation":null,"pageConversation":"93","problem":"Ultimate shows several message boxes.","choices":[93,64,26]}}"#.utf8))
                default: return UltimateHost.freshRead(answer)
                }
            },
            show: { _, _ in .unanswered }, retitle: { _, _, _ in false }, frontApp: { browser },
            documentURL: { app in
                let stalls = await MainActor.run {
                    reads.addressReads += 1
                    let first = origin == .addressRecheckOutlastsTheWait && reads.count >= 1 && !reads.stalled
                    if first { reads.stalled = true }
                    return first
                }
                if stalls { await withCheckedContinuation { waiter in Task { @MainActor in reads.hold(waiter) } } }
                if origin == .recheckFindsNoPage, await MainActor.run(body: { reads.count >= 1 }) { return nil }
                return app.bundle == browser.bundle ? URL(string: "http://ultimate.localhost:4747/?conversation=93") : nil
            },
            activate: { _, _ in false })
        let snapshot = switch origin {
        case .sameWindow, .addressNamesAnotherConversation, .addressRecheckOutlastsTheWait, .sameWindowThenAClickAndSeveralBoxes, .recheckFindsNoPage: TargetSnapshot(bundleId: browser.bundle, pid: Int32(browser.pid), focusedWindowId: "cg:1")
        case .anotherWindow, .anotherWindowThenAClickAndAnUnansweredRead, .anotherWindowThenAClickAndSeveralBoxes:
            TargetSnapshot(bundleId: browser.bundle, pid: Int32(browser.pid), focusedWindowId: "cg:2")
        case .anotherPid: TargetSnapshot(bundleId: browser.bundle, pid: 41, focusedWindowId: "cg:1")
        case .foreignWindow: TargetSnapshot(bundleId: browser.bundle, pid: Int32(browser.pid), focusedWindowId: "cg:3", focusedWindowIsForeign: true)
        case .foreignWindowAnotherPid: TargetSnapshot(bundleId: browser.bundle, pid: 41, focusedWindowId: "cg:3", focusedWindowIsForeign: true)
        case .none: TargetSnapshot(bundleId: nil)
        }
        let rig = await rig("Ping.", front: FrontWindow(snapshot), frontGrace: .seconds(1),
                            hosts: [AgentHostIntegration(kind: UltimateHost.kind, make: { ultimate })])
        defer {
            reads.release()
            rig.cleanUp()
        }
        if origin == .addressRecheckOutlastsTheWait { rig.controller.frontHoldLimit = .milliseconds(50) }
        rig.controller.frontApp = { FrontApp(bundle: browser.bundle, pid: browser.pid, name: browser.name, window: browser.window) }
        rig.controller.windowOwner = { ["cg:1": 40, "cg:2": 40, "cg:3": 57268][$0] }
        func id(_ native: String) -> String {
            AgentSessionID.make(agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: home, native: native).conversationKey)
        }
        for native in ["93", "77", "64", "26"] {
            var hello = AgentHostTests.hello(id(native))
            hello.agent = "ultimate"
            hello.features = ["shown", "readiness"]
            hello.instance = "ultimate-\(native)"
            rig.hub.handle(.hello(hello))
        }
        if origin != .addressRecheckOutlastsTheWait { rig.hub.handle(.shown(session: id("77"), on: true, pageConversation: "93", seq: 4, choices: [93, 77])) }
        await rig.hub.refreshHostsForPress()
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        if origin == .addressRecheckOutlastsTheWait {
            await waitFor { reads.stalled }
        } else {
            await rig.controller.agentFrontTask?.value
        }
        if [.anotherWindowThenAClickAndAnUnansweredRead, .anotherWindowThenAClickAndSeveralBoxes, .sameWindowThenAClickAndSeveralBoxes].contains(origin) {
            rig.inputs.clickNow()
            await waitFor { reads.count == 2 }
            await rig.controller.agentFrontTask?.value
        }
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        let sent = rig.sent.compactMap { if case .submit(_, let session, _, _, _, _, _, _) = $0.0 { session } else { nil } }
        let errors = rig.hud.states.compactMap { if case .error(let shown, _, _, _) = $0 { shown } else { nil } }
        if [.sameWindow, .foreignWindow].contains(origin) {
            #expect(sent == [id("77")], "\(errors)")
            return
        }
        #expect(sent.isEmpty, "\(errors)")
        let facts = await settledEntry(rig)?.facts ?? []
        let dropped = facts.first { $0.label == FrontReadTrace.droppedLabel }?.value
        #expect(facts.first { $0.label == FrontReadTrace.readLabel }?.value.hasPrefix("conversation 77, page \(page), focused") == true, "\(facts)")
        if origin == .addressNamesAnotherConversation {
            #expect(dropped == "matches: the page reports page 77, the window's address names 93 (93 on recheck)", "\(facts)")
            return
        }
        if origin == .recheckFindsNoPage {
            #expect(dropped == "recheck: no Ultimate page in front when the address was read again", "\(facts)")
            return
        }
        if origin == .addressRecheckOutlastsTheWait {
            #expect(dropped?.hasPrefix("pending:") == true, "\(facts)")
            return
        }
        if origin == .sameWindowThenAClickAndSeveralBoxes {
            #expect(dropped == "notReady: unavailable on a later read", "\(facts)")
            #expect(facts.first { $0.label == FrontReadTrace.countLabel }?.value == "2", "\(facts)")
            return
        }
        #expect(dropped?.hasPrefix("admits:") == true, "\(facts)")
        #expect(dropped?.contains("shown app com.google.Chrome.app.x/40/cg:1 (owner 40)") == true, "\(facts)")
        switch origin {
        case .anotherWindow: #expect(dropped?.contains("leaving: origin com.google.Chrome.app.x/40/cg:2 (owner 40),") == true, "\(facts)")
        case .anotherPid: #expect(dropped?.contains("leaving: origin com.google.Chrome.app.x/41/cg:1 (owner 40),") == true, "\(facts)")
        case .foreignWindowAnotherPid:
            #expect(dropped?.contains("leaving: origin com.google.Chrome.app.x/41/foreign cg:3 (owner 57268),") == true, "\(facts)")
        default: break
        }
        let windowChanged = [.anotherWindow, .anotherPid, .anotherWindowThenAClickAndSeveralBoxes, .foreignWindowAnotherPid].contains(origin)
        #expect(errors.contains { $0.hasPrefix(AgentTake.windowChangedLine) } == windowChanged, "\(errors)")
        #expect(facts.first { $0.label == FrontReadTrace.reportLabel }?.value.hasPrefix("conversation 77, page 93, focused, choices 93 77, seq 4") == true, "\(facts)")
        #expect(facts.first { $0.label == FrontReadTrace.readLabel }?.value.contains("ms after the press") == true, "\(facts)")
        if [.anotherWindowThenAClickAndAnUnansweredRead, .anotherWindowThenAClickAndSeveralBoxes].contains(origin) {
            #expect(facts.first { $0.label == FrontReadTrace.countLabel }?.value == "2", "\(facts)")
        }
    }

    enum FrontReadDrop: String, CaseIterable, Sendable {
        case windowChangedAfterTheRead, noListedConversation, unlistedConversation, slotNotHeldByItsConnector
        case inputAfterTheAsk, inputAfterTheRelease, inputUnobservable, landedAfterTheCutoff, namedTakeWindowChangedAfterTheRead
        case windowChangedDuringTheAddressRecheck, inputAfterTheAskThenTheRereadDelivers, checkOnAllAfterTheWindowChanged
    }

    @Test(arguments: FrontReadDrop.allCases)
    func eachCheckThatDropsAFrontReadSaysWhyOnScreenAndInHistory(drop: FrontReadDrop) async {
        let home = "/u/.ultimate/projects/app-1234"
        let browser = AgentHostApp(bundle: "com.google.Chrome.app.x", pid: 40, name: "Ultimate", window: "cg:1")
        let project = UltimateHost.Running(home: home, project: .init(root: "/w/app", name: "app"), lock: .init(pid: 9, port: 4747))
        @MainActor final class Page { var reads = 0; var open = true; var moved = false; var silentAfterFirst = false }
        let page = Page()
        page.open = ![.inputAfterTheAsk, .inputAfterTheAskThenTheRereadDelivers, .inputAfterTheRelease, .landedAfterTheCutoff].contains(drop)
        page.silentAfterFirst = drop == .inputAfterTheAsk
        let shows = drop == .unlistedConversation ? "55" : "61"
        let moves = [.windowChangedAfterTheRead, .namedTakeWindowChangedAfterTheRead, .checkOnAllAfterTheWindowChanged].contains(drop)
        let rechecks = drop == .windowChangedDuringTheAddressRecheck
        let ultimate = UltimateHost(
            home: "/u", enrolled: { [UltimateNamingTests.setup] }, readProjects: { _ in [project] },
            readConversations: { _, _ in .connector(drop == .noListedConversation ? [] : ["61", "62"].map { .init(id: $0, folder: "/w/\($0)") }) },
            readFront: { _, _ in
                let count = await MainActor.run { page.reads += 1; return page.reads }
                if count > 1, await MainActor.run(body: { page.silentAfterFirst }) { return .silent }
                while await MainActor.run(body: { !page.open }) {
                    try? await Task.sleep(for: .milliseconds(5))
                    if Task.isCancelled { return .silent }
                }
                if moves { await MainActor.run { page.moved = true } }
                return .answered(UltimateHost.Report(
                    conversation: shows, pageConversation: rechecks ? "62" : nil, on: true, newConversation: false, problem: nil))
            },
            show: { _, _ in .unanswered }, retitle: { _, _, _ in false },
            frontApp: { page.moved ? AgentHostApp(bundle: "com.tinyspeck.slackmacgap", pid: 77, name: "Slack", window: "cg:9") : browser },
            documentURL: { app in
                guard app.bundle == browser.bundle else { return nil }
                if rechecks, await MainActor.run(body: { page.reads > 0 }) {
                    await MainActor.run { page.moved = true }
                    return nil
                }
                return URL(string: rechecks ? "http://ultimate.localhost:4747/?conversation=61" : "http://ultimate.localhost:4747/")
            }, activate: { _, _ in false })
        let snapshot = TargetSnapshot(bundleId: browser.bundle, pid: Int32(browser.pid), focusedWindowId: browser.window)
        let engine = BlockedEngine()
        let named = drop == .namedTakeWindowChangedAfterTheRead
        let builder = AgentSessionID.make(agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: home, native: "62").conversationKey)
        let transcript = named ? "Tell builder, ping." : drop == .checkOnAllAfterTheWindowChanged ? "Check on all conversations." : "Ping."
        let cutoff = drop == .landedAfterTheCutoff
        let rig = await rig(transcript, namesFile: named ? #"{"schema_version":1,"names":{"\#(builder)":"builder"}}"# : nil,
                            front: FrontWindow(snapshot), engine: cutoff ? engine : nil, frontGrace: cutoff ? .milliseconds(300) : .seconds(2),
                            hosts: [AgentHostIntegration(kind: UltimateHost.kind, make: { ultimate })])
        defer { rig.cleanUp() }
        if cutoff { rig.controller.frontHoldLimit = .milliseconds(50) }
        if drop == .inputUnobservable { rig.controller.inputAfter = { _ in nil } }
        func id(_ native: String) -> String {
            AgentSessionID.make(agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: home, native: native).conversationKey)
        }
        let connected: [String] = switch drop {
        case .noListedConversation: []
        case .slotNotHeldByItsConnector: ["62"]
        default: ["61", "62"]
        }
        for native in connected {
            var hello = AgentHostTests.hello(id(native))
            hello.agent = "ultimate"
            hello.features = ["shown", "readiness"]
            hello.instance = "ultimate-\(native)"
            rig.hub.handle(.hello(hello))
        }
        await rig.hub.refreshHostsForPress()
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        await waitFor { page.reads > 0 }
        switch drop {
        case .inputAfterTheAsk, .inputAfterTheAskThenTheRereadDelivers:
            rig.inputs.clickNow()
            page.open = true
            await waitFor { page.reads > 1 }
        case .inputAfterTheRelease:
            rig.controller.handleCommit()
            rig.inputs.clickNow()
            page.open = true
        case .landedAfterTheCutoff:
            rig.controller.handleCommit()
            await waitFor(within: .milliseconds(450)) { false }
            page.open = true
        default:
            break
        }
        await rig.controller.agentFrontTask?.value
        if ![.inputAfterTheRelease, .landedAfterTheCutoff].contains(drop) { rig.controller.handleCommit() }
        engine.release.fire()
        await rig.controller.dictationTask?.value
        let errors = rig.hud.states.compactMap { if case .error(let shown, _, _, _) = $0 { shown } else { nil } }
        let sent = rig.sent.compactMap { if case .submit(_, let session, _, _, _, _, _, _) = $0.0 { session } else { nil } }
        let facts = await settledEntry(rig)?.facts ?? []
        let dropped = facts.first { $0.label == FrontReadTrace.droppedLabel }?.value
        let nothingShown = "Ultimate for app hasn\u{2019}t shown KeyScribe a conversation."
        let unanswered = "Ultimate for app didn\u{2019}t answer in time."
        let expected: (dropped: String, shown: String) = switch drop {
        case .windowChangedAfterTheRead, .namedTakeWindowChangedAfterTheRead, .checkOnAllAfterTheWindowChanged:
            ("window: com.tinyspeck.slackmacgap/77/cg:9 in front after the read, com.google.Chrome.app.x/40/cg:1 before it",
             AgentTake.windowChangedLine)
        case .windowChangedDuringTheAddressRecheck:
            ("window: com.tinyspeck.slackmacgap/77/cg:9 in front on recheck, com.google.Chrome.app.x/40/cg:1 before it", AgentTake.windowChangedLine)
        case .inputAfterTheAskThenTheRereadDelivers: ("accept: input after the read was asked", "")
        case .noListedConversation: ("inFront (mine): no listed Ultimate conversation; the read shows 61", "Ultimate for app isn\u{2019}t connected.")
        case .unlistedConversation: ("inFront (locations): 55 is not among the listed conversations of its copy", nothingShown)
        case .slotNotHeldByItsConnector: ("inFront (reported): the read shows 61, the hub's slot for its copy shows ", nothingShown)
        case .inputAfterTheAsk: ("accept: input after the read was asked", unanswered)
        case .inputAfterTheRelease: ("accept: input after the release", AgentRecipient.nothingFocused)
        case .inputUnobservable: ("accept: input after the read could not be observed", AgentTake.unconfirmedLine)
        case .landedAfterTheCutoff: ("accept: the read landed after the release cutoff", unanswered)
        }
        #expect(dropped?.hasPrefix(expected.dropped) == true, "\(facts)")
        if drop == .namedTakeWindowChangedAfterTheRead {
            #expect(sent == [id("62")], "\(errors)")
            return
        }
        if drop == .inputAfterTheAskThenTheRereadDelivers {
            #expect(sent == [id("61")], "\(errors)")
            return
        }
        if drop == .checkOnAllAfterTheWindowChanged { return }
        #expect(sent.isEmpty, "\(errors)")
        #expect(errors.contains { $0.hasPrefix(expected.shown) }, "\(errors)")
    }

    enum SlowRead: String, CaseIterable, Sendable {
        case answersAnotherBoxAfterTheCutoff, answersAnotherBoxWhileSpeaking, neverAnswers, missesItsDeadline
        case missesItsDeadlineAfterAClickBeforePress, neverAnswersAfterAClickBeforePress, neverAnswersAfterAClickWhileSpeaking
        case neverAnswersAfterAClickAfterRelease, neverReportedAndNeverAnswers, answersAnUnlistedBoxInTheSameWindow
        case clickedWhileSpeakingThenAnswersAnotherBox, declinesWithNoReport, missesItsDeadlineWhileNotConnected
        case missesItsDeadlineThenAClickReadsAnotherBox, clickedWhileTheFirstReadIsOutThenItMisses
        case noReportClickedWhileTheFirstReadIsOutThenItMisses, noReportReleasedWhileTheFirstReadIsOutThenItMisses
        case noReportClickedWhileWaitingForAReport
        case noReportAnswersWhileHeld, noReportAnswersInAnotherWindowWhileHeld, noReportCancelledWhileHeld
        case neverAnswersWhileNotConnected, noReportAnswersAfterTheCutoffWhileTranscribing, noReportClickedAfterReleaseWhileHeld
        case noReportPageReportsWhileHeld, noReportClickedWhileSpeakingThenAnswersWhileHeld, noReportReadExpiresWhileHeldThenAnswers,
             noReportReadExpiresWhileHeldInputUnseen
    }

    enum UnfocusedPage: CaseIterable {
        case focusesWhileHeld, neverFocuses, readEndsUnfocusedWithNoReport, readEndsUnfocusedWhileHeldThenFocuses, focusesWhileTheReadStalls,
             clickedInWhileHeld, clickedInWhileHeldAnsweredBeforeTheClickIsHandled, clickedInBeforeTheCutoff,
             clickedInAfterTheReadEndedUnfocusedWhileTheNextReadStalls, clickedInThenAnotherAppCameToTheFront
    }

    @Test(arguments: UnfocusedPage.allCases)
    func aPageReportingUnfocusedHoldsTheTakeAndSaysItIsNotFocusedIfItNeverFocuses(page kind: UnfocusedPage) async {
        let home = "/u/.ultimate/projects/app-1234"
        let browser = AgentHostApp(bundle: "com.google.Chrome.app.x", pid: 40, name: "Ultimate", window: "cg:400")
        let project = UltimateHost.Running(home: home, project: .init(root: "/w/app", name: "app"), lock: .init(pid: 9, port: 4747))
        let view = AgentPageView(hasFocus: false, visibility: "visible", active: "textarea")
        @MainActor final class Page { var answers = false; var endsUnfocused = false; var reads = 0; var front: AgentHostApp? }
        let page = Page()
        page.front = browser
        let ultimate = UltimateHost(
            home: "/u", enrolled: { [UltimateNamingTests.setup] }, readProjects: { _ in [project] },
            readConversations: { _, _ in .connector([.init(id: "61", folder: "/w/61")]) },
            readFront: { _, _ in
                await MainActor.run { page.reads += 1 }
                while await MainActor.run(body: { !page.answers && !page.endsUnfocused }) {
                    try? await Task.sleep(for: .milliseconds(5))
                    if Task.isCancelled { return .silent }
                }
                if await MainActor.run(body: { page.endsUnfocused }) { return .unfocused(view) }
                return .answered(UltimateHost.Report(conversation: "61", pageConversation: nil, on: true, newConversation: false, problem: nil))
            },
            show: { _, _ in .unanswered }, retitle: { _, _, _ in false },
            frontApp: { page.front },
            documentURL: { app in app.bundle == browser.bundle ? URL(string: "http://ultimate.localhost:4747/") : nil }, activate: { _, _ in false })
        let snapshot = TargetSnapshot(bundleId: browser.bundle, pid: Int32(browser.pid), focusedWindowId: browser.window)
        let engine = BlockedEngine()
        let rig = await rig("Ping.", front: FrontWindow(snapshot), engine: engine, frontGrace: .milliseconds(300),
                            hosts: [AgentHostIntegration(kind: UltimateHost.kind, make: { ultimate })])
        defer { rig.cleanUp() }
        let readsInRecording: [UnfocusedPage] = [.clickedInAfterTheReadEndedUnfocusedWhileTheNextReadStalls, .clickedInThenAnotherAppCameToTheFront]
        rig.controller.frontHoldLimit = ([.neverFocuses, .focusesWhileTheReadStalls] + readsInRecording).contains(kind) ? .milliseconds(300) : waitForLimit
        rig.controller.hostRereadInterval = .milliseconds(50)
        let id = AgentSessionID.make(agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: home, native: "61").conversationKey)
        var hello = AgentHostTests.hello(id)
        hello.agent = "ultimate"
        hello.features = ["shown", "readiness"]
        hello.instance = "ultimate-61"
        rig.hub.handle(.hello(hello))
        if kind != .readEndsUnfocusedWithNoReport { rig.hub.handle(.shown(session: id, on: false, away: [.init(pageConversation: nil, view: view)])) }
        await rig.hub.refreshHostsForPress()
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        await waitFor { page.reads > 0 }
        let saysClick = kind != .readEndsUnfocusedWithNoReport
        let waiting = { rig.hud.states.contains { if case .waitingForFront(_, "Ultimate for app", saysClick) = $0 { true } else { false } } }
        if readsInRecording.contains(kind) {
            page.endsUnfocused = true
            #expect(await waitFor { if case .pageUnfocused = rig.controller.agentHostCopyNotReady { true } else { false } }, "the read ended unfocused while recording")
            page.endsUnfocused = false
            rig.inputs.typeNow()
            rig.hub.handle(.shown(session: id, on: true, away: []))
            if kind == .clickedInThenAnotherAppCameToTheFront {
                page.front = AgentHostApp(bundle: "com.apple.Terminal", pid: 41, name: "Terminal", window: "cg:500")
            }
        }
        rig.controller.handleCommit()
        if kind == .clickedInBeforeTheCutoff {
            rig.inputs.clickNow()
            rig.hub.handle(.shown(session: id, on: true, away: []))
            page.answers = true
        }
        var handleTheClick: (() -> Void)?
        if kind != .neverFocuses, kind != .clickedInBeforeTheCutoff, !readsInRecording.contains(kind) {
            engine.release.fire()
            #expect(await waitFor { waiting() })
            let readsAtHold = page.reads
            switch kind {
            case .focusesWhileHeld: page.answers = true
            case .readEndsUnfocusedWithNoReport, .readEndsUnfocusedWhileHeldThenFocuses:
                page.endsUnfocused = true
                #expect(await waitFor { page.reads >= readsAtHold + 2 }, "a read that ends unfocused is asked again while the take holds")
                if kind == .readEndsUnfocusedWithNoReport {
                    rig.controller.frontHoldLimit = .zero
                } else {
                    page.endsUnfocused = false
                    page.answers = true
                }
            case .focusesWhileTheReadStalls: rig.hub.handle(.shown(session: id, on: true, away: []))
            case .clickedInWhileHeld:
                rig.inputs.clickNow()
                rig.hub.handle(.shown(session: id, on: true, away: []))
                page.answers = true
            case .clickedInWhileHeldAnsweredBeforeTheClickIsHandled:
                handleTheClick = rig.inputs.clickSeenBeforeItsCallback()
                rig.hub.handle(.shown(session: id, on: true, away: []))
                page.answers = true
                #expect(await waitFor { page.reads > readsAtHold })
            case .neverFocuses, .clickedInBeforeTheCutoff, .clickedInAfterTheReadEndedUnfocusedWhileTheNextReadStalls,
                 .clickedInThenAnotherAppCameToTheFront: break
            }
        }
        handleTheClick?()
        engine.release.fire()
        await rig.controller.dictationTask?.value
        let sent = rig.sent.compactMap { if case .submit(_, let session, _, _, _, _, _, _) = $0.0 { session } else { nil } }
        let errors = rig.hud.states.compactMap { if case .error(let shown, _, _, _) = $0 { shown } else { nil } }
        if !readsInRecording.contains(kind), kind != .clickedInBeforeTheCutoff { #expect(waiting(), "\(rig.hud.states)") }
        switch kind {
        case .focusesWhileHeld, .readEndsUnfocusedWhileHeldThenFocuses, .clickedInWhileHeld, .clickedInWhileHeldAnsweredBeforeTheClickIsHandled,
             .clickedInBeforeTheCutoff:
            #expect(sent == [id], "\(errors)")
        case .focusesWhileTheReadStalls, .clickedInAfterTheReadEndedUnfocusedWhileTheNextReadStalls, .clickedInThenAnotherAppCameToTheFront:
            #expect(!errors.contains { $0.contains("isn\u{2019}t focused") }, "a page that came back is not called unfocused: \(errors)")
        case .neverFocuses, .readEndsUnfocusedWithNoReport:
            #expect(sent.isEmpty)
            #expect(errors.contains { $0.hasPrefix("Ultimate for app\u{2019}s page isn\u{2019}t focused. \(AgentOutput.nothingSent) Click in its message box") },
                    "\(errors)")
            #expect(!errors.contains { $0.contains("reporting") || $0.contains("didn\u{2019}t answer") }, "\(errors)")
            let facts = await settledEntry(rig)?.facts ?? []
            #expect(facts.first { $0.label == AgentHistoryFacts.pageViewLabel }?.value == view.described, "\(facts)")
        }
    }

    @Test(arguments: SlowRead.allCases)
    func theReportAtThePressIsTheFrontUntilAFreshReadSaysOtherwise(read: SlowRead) async {
        let home = "/u/.ultimate/projects/app-1234"
        let browser = AgentHostApp(bundle: "com.google.Chrome.app.x", pid: 40, name: "Ultimate", window: "cg:400")
        let project = UltimateHost.Running(home: home, project: .init(root: "/w/app", name: "app"), lock: .init(pid: 9, port: 4747))
        @MainActor final class Page {
            var shows = "62"; var answers = false; var misses = false; var declines = false; var reads = 0; var holdsFirst = false; var letGo = false
            var missesFirst = false; var window = "cg:400"; var goesSilent = false
        }
        let page = Page()
        page.misses = [.missesItsDeadline, .missesItsDeadlineAfterAClickBeforePress, .missesItsDeadlineWhileNotConnected,
                       .missesItsDeadlineThenAClickReadsAnotherBox].contains(read)
        page.declines = read == .declinesWithNoReport
        page.missesFirst = read == .noReportClickedWhileWaitingForAReport
        page.holdsFirst = [.clickedWhileTheFirstReadIsOutThenItMisses, .noReportClickedWhileTheFirstReadIsOutThenItMisses,
                           .noReportReleasedWhileTheFirstReadIsOutThenItMisses].contains(read)
        let noReport: [SlowRead] = [.neverReportedAndNeverAnswers, .declinesWithNoReport, .missesItsDeadlineWhileNotConnected,
                                    .noReportClickedWhileTheFirstReadIsOutThenItMisses, .noReportReleasedWhileTheFirstReadIsOutThenItMisses,
                                    .noReportClickedWhileWaitingForAReport, .noReportAnswersWhileHeld,
                                    .noReportAnswersInAnotherWindowWhileHeld, .noReportCancelledWhileHeld, .neverAnswersWhileNotConnected,
                                    .noReportAnswersAfterTheCutoffWhileTranscribing, .noReportClickedAfterReleaseWhileHeld, .noReportPageReportsWhileHeld,
                                    .noReportClickedWhileSpeakingThenAnswersWhileHeld, .noReportReadExpiresWhileHeldThenAnswers,
                                    .noReportReadExpiresWhileHeldInputUnseen]
        let held: [SlowRead] = [.noReportAnswersWhileHeld, .noReportAnswersInAnotherWindowWhileHeld, .noReportCancelledWhileHeld,
                                .noReportClickedAfterReleaseWhileHeld, .noReportPageReportsWhileHeld,
                                .noReportClickedWhileSpeakingThenAnswersWhileHeld, .noReportReadExpiresWhileHeldThenAnswers,
                                .noReportReadExpiresWhileHeldInputUnseen]
        let heldUntilItRunsOut: [SlowRead] = [.neverReportedAndNeverAnswers, .neverAnswersAfterAClickBeforePress, .neverAnswersAfterAClickWhileSpeaking]
        let ultimate = UltimateHost(
            home: "/u", enrolled: { [UltimateNamingTests.setup] }, readProjects: { _ in [project] },
            readConversations: { _, _ in .connector([.init(id: "61", folder: "/w/61"), .init(id: "62", folder: "/w/62")]) },
            readFront: { _, _ in
                let (declines, misses, held) = await MainActor.run {
                    page.reads += 1
                    return (page.declines, page.misses || page.missesFirst && page.reads == 1, page.holdsFirst && page.reads == 1)
                }
                if declines { return .declined }
                if misses { return .silent }
                if held {
                    await waitFor { await MainActor.run { page.letGo } }
                    return .silent
                }
                guard await waitFor(within: waitForLimit * 2, { await MainActor.run { page.answers || page.goesSilent } }) else { return .silent }
                if await MainActor.run(body: { page.goesSilent }) { return .silent }
                return await MainActor.run {
                    .answered(UltimateHost.Report(conversation: page.shows, pageConversation: nil, on: true, newConversation: false, problem: nil))
                }
            },
            show: { _, _ in .unanswered }, retitle: { _, _, _ in false },
            frontApp: { AgentHostApp(bundle: browser.bundle, pid: browser.pid, name: browser.name, window: page.window) },
            documentURL: { app in app.bundle == browser.bundle ? URL(string: "http://ultimate.localhost:4747/") : nil }, activate: { _, _ in false })
        let snapshot = TargetSnapshot(bundleId: browser.bundle, pid: Int32(browser.pid), focusedWindowId: browser.window)
        let engine = BlockedEngine()
        let grace: Duration = switch read {
        case .noReportClickedWhileWaitingForAReport: waitForLimit * 10
        case .noReportReleasedWhileTheFirstReadIsOutThenItMisses: .seconds(60)
        default: .milliseconds(300)
        }
        let crossesCutoff = heldUntilItRunsOut + [.noReportAnswersAfterTheCutoffWhileTranscribing, .answersAnotherBoxAfterTheCutoff,
                                                  .noReportClickedAfterReleaseWhileHeld]
        let clock = crossesCutoff.contains(read) ? FrontClock() : nil
        let rig = await rig("Ping.", front: FrontWindow(snapshot), engine: engine, frontGrace: grace, clock: clock,
                            hosts: [AgentHostIntegration(kind: UltimateHost.kind, make: { ultimate })])
        defer { rig.cleanUp() }
        rig.controller.frontHoldLimit = held.contains(read) || read == .noReportAnswersAfterTheCutoffWhileTranscribing
            ? waitForLimit : .milliseconds(300)
        if read == .noReportReadExpiresWhileHeldInputUnseen { rig.controller.inputAfter = { _ in nil } }
        func id(_ native: String) -> String {
            AgentSessionID.make(agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: home, native: native).conversationKey)
        }
        for native in ["61", "62"] where read != .missesItsDeadlineWhileNotConnected && read != .neverAnswersWhileNotConnected {
            var hello = AgentHostTests.hello(id(native))
            hello.agent = "ultimate"
            hello.features = ["shown", "readiness"]
            hello.instance = "ultimate-\(native)"
            rig.hub.handle(.hello(hello))
        }
        if !noReport.contains(read) {
            rig.hub.handle(.shown(session: id("62"), on: true))
        }
        await rig.hub.refreshHostsForPress()
        let press = DispatchTime.now()
        if read == .neverAnswersAfterAClickBeforePress || read == .missesItsDeadlineAfterAClickBeforePress {
            rig.inputs.note(at: press.uptimeNanoseconds - 1)
        }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart(pressedAt: press)
        await rig.controller.captureBringUpTask?.value
        await waitFor { page.reads > 0 }
        switch read {
        case .answersAnotherBoxAfterTheCutoff, .neverAnswers, .neverAnswersAfterAClickWhileSpeaking, .neverAnswersAfterAClickAfterRelease,
             .answersAnUnlistedBoxInTheSameWindow, .clickedWhileSpeakingThenAnswersAnotherBox, .missesItsDeadlineThenAClickReadsAnotherBox,
             .clickedWhileTheFirstReadIsOutThenItMisses:
            await waitFor { rig.controller.agentFocus?.id == id("62") }
        default:
            break
        }
        switch read {
        case .answersAnotherBoxWhileSpeaking:
            page.shows = "61"
            page.answers = true
            await waitFor { rig.controller.agentFocus?.id == id("61") }
        case .neverAnswersAfterAClickWhileSpeaking, .noReportClickedWhileSpeakingThenAnswersWhileHeld:
            rig.inputs.clickNow()
            #expect(rig.controller.agentFocus == nil)
        case .clickedWhileSpeakingThenAnswersAnotherBox:
            rig.inputs.clickNow()
            page.shows = "61"
            page.answers = true
            await waitFor { rig.controller.agentFocus?.id == id("61") }
        case .answersAnUnlistedBoxInTheSameWindow:
            page.shows = "99"
            page.answers = true
            await awaitTask(rig.controller.agentFrontTask, "front read")
        case .noReportClickedWhileWaitingForAReport:
            await waitUntilParkedOnHostReport(rig.hub)
            page.shows = "61"
            page.answers = true
            rig.inputs.clickNow()
            #expect(await waitFor { rig.controller.agentFocus?.id == id("61") })
        case .noReportClickedWhileTheFirstReadIsOutThenItMisses:
            rig.inputs.clickNow()
            page.shows = "61"
            page.answers = true
            page.letGo = true
            await waitFor { rig.controller.agentFocus?.id == id("61") }
        case .clickedWhileTheFirstReadIsOutThenItMisses:
            rig.inputs.clickNow()
            page.shows = "61"
            page.answers = true
            page.letGo = true
            await waitFor { rig.controller.agentFocus?.id == id("61") }
        case .missesItsDeadlineThenAClickReadsAnotherBox:
            await awaitTask(rig.controller.agentFrontTask, "front read")
            page.misses = false
            page.shows = "61"
            page.answers = true
            rig.inputs.clickNow()
            await waitFor { rig.controller.agentFocus?.id == id("61") }
        default:
            break
        }
        if read == .noReportReleasedWhileTheFirstReadIsOutThenItMisses { rig.inputs.clickNow() }
        rig.controller.handleCommit()
        if read == .noReportReleasedWhileTheFirstReadIsOutThenItMisses {
            page.shows = "61"
            page.answers = true
            page.letGo = true
        }
        if read == .neverAnswersAfterAClickAfterRelease { rig.inputs.clickNow() }
        let readsAtRelease = page.reads
        let waiting = { rig.hud.states.contains { if case .waitingForFront(_, "Ultimate for app", false) = $0 { true } else { false } } }
        if held.contains(read) || heldUntilItRunsOut.contains(read) {
            clock?.advance(by: grace + .milliseconds(1))
            engine.release.fire()
            #expect(await waitFor { waiting() })
            switch read {
            case .noReportAnswersWhileHeld:
                page.shows = "61"
                page.answers = true
            case .noReportAnswersInAnotherWindowWhileHeld:
                page.window = "cg:401"
                page.shows = "61"
                page.answers = true
            case .noReportClickedAfterReleaseWhileHeld:
                rig.inputs.clickNow()
            case _ where heldUntilItRunsOut.contains(read):
                clock?.advance(by: rig.controller.frontHoldLimit)
            case .noReportPageReportsWhileHeld:
                rig.hub.handle(.shown(session: id("61"), on: true))
                page.goesSilent = true
                #expect(await waitFor { page.reads > readsAtRelease + 1 })
                rig.inputs.clickNow()
            case .noReportClickedWhileSpeakingThenAnswersWhileHeld:
                page.shows = "61"
                page.answers = true
            case .noReportReadExpiresWhileHeldThenAnswers, .noReportReadExpiresWhileHeldInputUnseen:
                page.goesSilent = true
                #expect(await waitFor { page.reads > readsAtRelease })
                page.goesSilent = false
                page.shows = "61"
                page.answers = true
            default:
                rig.controller.cancel()
            }
        }
        if read == .noReportAnswersAfterTheCutoffWhileTranscribing {
            clock?.advance(by: grace + .milliseconds(1))
            page.shows = "61"
            page.answers = true
            #expect(await waitFor { rig.controller.agentFocus?.id == id("61") })
        }
        if read == .answersAnotherBoxAfterTheCutoff {
            clock?.advance(by: grace + .milliseconds(1))
            page.shows = "61"
            page.answers = true
            await awaitTask(rig.controller.agentFrontTask, "front read")
        }
        engine.release.fire()
        await awaitTask(rig.controller.dictationTask, "dictation")
        let sent = rig.sent.compactMap { if case .submit(_, let session, _, _, _, _, _, _) = $0.0 { session } else { nil } }
        let errors = rig.hud.states.compactMap { if case .error(let shown, _, _, _) = $0 { shown } else { nil } }
        let source = { await self.settledEntry(rig)?.facts?.first { $0.label == AgentHistoryFacts.frontReadLabel }?.value }
        let actions = rig.hud.states.compactMap { if case .error(_, let action?, _, _) = $0 { action } else { nil } }
        #expect(waiting() == (held + heldUntilItRunsOut).contains(read), "\(rig.hud.states)")
        switch read {
        case .noReportAnswersWhileHeld:
            #expect(sent == [id("61")], "\(errors)")
            let from = await source()
            #expect(from?.hasPrefix("Read ") == true && from?.contains(", after holding the take ") == true, "\(String(describing: from))")
        case .noReportAnswersInAnotherWindowWhileHeld:
            #expect(sent.isEmpty, "\(errors)")
            #expect(!errors.isEmpty)
            #expect(await source()?.hasPrefix("Held the take ") == true)
        case .noReportAnswersAfterTheCutoffWhileTranscribing:
            #expect(sent == [id("61")], "\(errors)")
            #expect(await source()?.hasPrefix("Read ") == true)
        case .noReportClickedAfterReleaseWhileHeld:
            #expect(sent.isEmpty, "\(errors)")
            #expect(errors.contains { $0.hasPrefix("Ultimate for app didn\u{2019}t answer in time. \(AgentOutput.nothingSent)") }, "\(errors)")
        case .noReportClickedWhileSpeakingThenAnswersWhileHeld, .noReportReadExpiresWhileHeldThenAnswers:
            #expect(sent == [id("61")], "\(errors)")
            #expect(await source()?.contains(", after holding the take ") == true)
            #expect(await source()?.contains("again after your click or key") == (read == .noReportClickedWhileSpeakingThenAnswersWhileHeld))
        case .noReportReadExpiresWhileHeldInputUnseen:
            #expect(sent.isEmpty, "\(errors)")
            #expect(!errors.isEmpty)
        case .noReportPageReportsWhileHeld:
            #expect(sent.isEmpty, "\(errors)")
            #expect(errors.contains { $0.hasPrefix("Ultimate for app didn\u{2019}t answer in time. \(AgentOutput.nothingSent)") }, "\(errors)")
        case .noReportCancelledWhileHeld:
            #expect(sent.isEmpty, "\(errors)")
            #expect(errors.isEmpty, "\(errors)")
            #expect(rig.controller.lastResult == "Run the tests.")
        case .answersAnotherBoxAfterTheCutoff, .neverAnswers, .missesItsDeadline, .neverAnswersAfterAClickAfterRelease:
            #expect(sent == [id("62")], "\(errors)")
            let from = await source()
            #expect(from?.hasPrefix("Report from the page before the press") == true, "\(String(describing: from))")
        case .answersAnotherBoxWhileSpeaking, .clickedWhileSpeakingThenAnswersAnotherBox, .missesItsDeadlineThenAClickReadsAnotherBox,
             .clickedWhileTheFirstReadIsOutThenItMisses, .noReportClickedWhileTheFirstReadIsOutThenItMisses,
             .noReportReleasedWhileTheFirstReadIsOutThenItMisses, .noReportClickedWhileWaitingForAReport:
            #expect(sent == [id("61")], "\(errors)")
            let from = await source()
            #expect(from?.hasPrefix("Read ") == true, "\(String(describing: from))")
        case .answersAnUnlistedBoxInTheSameWindow:
            #expect(sent.isEmpty, "\(errors)")
        case .declinesWithNoReport:
            #expect(sent.isEmpty)
            #expect(errors.contains { $0.hasPrefix("Ultimate for app\u{2019}s page isn\u{2019}t reporting") }, "\(errors)")
        case .missesItsDeadlineWhileNotConnected:
            #expect(sent.isEmpty)
            #expect(errors.contains { $0.hasPrefix("Ultimate for app isn\u{2019}t connected.") }, "\(errors)")
            #expect(actions.contains { if case .openAgents = $0 { true } else { false } })
        case .missesItsDeadlineAfterAClickBeforePress, .neverAnswersAfterAClickBeforePress, .neverAnswersAfterAClickWhileSpeaking,
             .neverReportedAndNeverAnswers, .neverAnswersWhileNotConnected:
            #expect(sent.isEmpty)
            #expect(errors.contains { $0.hasPrefix("Ultimate for app didn\u{2019}t answer in time. \(AgentOutput.nothingSent)") && $0.hasSuffix(AgentOutput.keptHint) },
                    "\(errors)")
            if heldUntilItRunsOut.contains(read) {
                let from = await source()
                #expect(from?.hasPrefix("Held the take ") == true && from?.hasSuffix(" s for the page") == true, "\(String(describing: from))")
            }
        }
    }

    enum RestartStep: String, CaseIterable, Sendable { case listed, hello, reported }
    enum RestartWhen: String, CaseIterable, Sendable { case whileSpeaking, justAfterRelease }
    enum RestartLate: Sendable { case afterTheCutoff }

    private func takeDuringUltimateRestart(
        steps: [RestartStep], when: RestartWhen, pageShowsAfter: String = "61", pageFocusedAtStop: Bool = true,
        pageEverFocused: Bool = true, late: RestartLate? = nil, listedBeforePress: Bool = true, grace: Duration = waitForLimit,
        addressMissesOnceWhenListed: Bool = false, addressMissesOnceWhenReported: Bool = false
    ) async -> (submitted: [String], hud: [HUDState], projectReads: Int, frontReads: Int) {
        let home = "/u/.ultimate/projects/app-1234"
        let browser = AgentHostApp(bundle: "com.google.Chrome.app.x", pid: 40, name: "Ultimate", window: "cg:400")
        let project = UltimateHost.Running(home: home, project: .init(root: "/w/app", name: "app"), lock: .init(pid: 9, port: 4747))
        @MainActor final class Server { var up = true; var page = "61"; var reads = 0; var addressReads = 0; var missAddress = false }
        let server = Server()
        server.up = listedBeforePress
        let ultimate = UltimateHost(
            home: "/u", enrolled: { [UltimateNamingTests.setup] }, readProjects: { _ in await MainActor.run { server.reads += 1; return server.up ? [project] : [] } },
            readConversations: { _, _ in
                .connector([.init(id: "53", handle: "@ultimate", folder: "/w/app"), .init(id: "61", folder: "/w/61"), .init(id: "62", folder: "/w/62")])
            },
            readFront: { _, _ in .declined }, show: { _, _ in .unanswered }, retitle: { _, _, _ in false },
            frontApp: { browser },
            documentURL: { _ in
                await MainActor.run {
                    server.addressReads += 1
                    if server.missAddress {
                        server.missAddress = false
                        return nil
                    }
                    return URL(string: "http://ultimate.localhost:4747/?conversation=\(server.page)")
                }
            },
            activate: { _, _ in false })
        let snapshot = TargetSnapshot(bundleId: browser.bundle, pid: Int32(browser.pid), focusedWindowId: browser.window)
        let clock = FrontClock()
        let engine = BlockedEngine()
        let rig = await rig("Plan the release.", front: FrontWindow(snapshot), engine: engine, frontGrace: grace, clock: clock,
                            hosts: [AgentHostIntegration(kind: UltimateHost.kind, make: { ultimate })])
        defer { rig.cleanUp() }
        rig.controller.hostRereadInterval = .milliseconds(50)
        func id(_ native: String) -> String {
            AgentSessionID.make(agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: home, native: native).conversationKey)
        }
        func hello(_ native: String) -> AgentEvent.Hello {
            var hello = AgentHostTests.hello(id(native))
            hello.agent = "ultimate"
            hello.instance = "plugin/" + hello.session
            hello.features = ["shown", "readiness"]
            return hello
        }
        if listedBeforePress {
            for native in ["61", "62"] { rig.hub.handle(.hello(hello(native))) }
            if pageEverFocused { rig.hub.handle(.shown(session: id("61"), on: true, pageConversation: "61")) }
        }
        await rig.hub.refreshHostsForPress()
        if !pageFocusedAtStop { rig.hub.handle(.shown(session: id("61"), on: false, pageConversation: "61")) }
        server.up = false
        await rig.hub.hungUp(agents: [UltimateHost.kind.id])
        let readsBefore = server.reads
        let addressReadsBefore = server.addressReads

        var transcriptWaitingAt: ContinuousClock.Instant?
        func nextFrontWake() -> ContinuousClock.Instant? {
            var wakes = clock.wakes
            if let transcriptWaitingAt, let index = wakes.firstIndex(of: transcriptWaitingAt) { wakes.remove(at: index) }
            return wakes.first
        }
        func advanceFront(by duration: Duration) async {
            let end = clock.now + duration
            while clock.now < end {
                guard await waitFor({ nextFrontWake() != nil || !rig.controller.agentFrontReader.reading }) else {
                    Issue.record("Front read did not park or finish")
                    break
                }
                await rig.hub.scansSettled()
                guard rig.controller.agentFrontReader.reading else { break }
                guard let wake = nextFrontWake() else { continue }
                guard wake < end else { break }
                clock.advance(by: clock.now.duration(to: wake))
            }
            clock.advance(by: clock.now.duration(to: end))
        }

        func play() async {
            for step in steps {
                switch step {
                case .listed:
                    server.up = true
                    if addressMissesOnceWhenListed { server.missAddress = true }
                case .hello: for native in ["61", "62"] { rig.hub.handle(.hello(hello(native))) }
                case .reported:
                    if addressMissesOnceWhenReported { server.missAddress = true }
                    server.up = true
                    server.page = pageShowsAfter
                    rig.hub.handle(.shown(session: id(pageShowsAfter), on: true, pageConversation: pageShowsAfter))
                }
                if late == nil { await advanceFront(by: .milliseconds(when == .whileSpeaking ? 150 : 40)) }
            }
        }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        #expect(await waitFor { rig.hub.parkedOnHostReport })
        await advanceFront(by: .milliseconds(500))
        if when == .whileSpeaking { await play() }
        await advanceFront(by: .milliseconds(200))
        rig.controller.handleCommit()
        if late == nil { engine.release.fire() }
        if when == .justAfterRelease {
            if late == nil, let cutoff = rig.controller.agentFrontCutoff {
                #expect(await waitFor {
                    let wakes = clock.wakes
                    return wakes.contains(cutoff) && wakes.contains { $0 < cutoff }
                })
                transcriptWaitingAt = cutoff
            }
            if late == .afterTheCutoff {
                await advanceFront(by: grace + .milliseconds(1))
                await awaitTask(rig.controller.agentFrontTask, "front read after the cutoff")
            }
            await play()
        }
        if let cutoff = rig.controller.agentFrontCutoff, cutoff >= clock.now {
            await advanceFront(by: clock.now.duration(to: cutoff) + .milliseconds(1))
        }
        engine.release.fire()
        await awaitTask(rig.controller.dictationTask, "restart dictation")
        let submitted = rig.sent.compactMap { if case .submit(_, let session, _, _, _, _, _, _) = $0.0 { session } else { nil } }
        return (submitted, rig.hud.states, server.reads - readsBefore, server.addressReads - addressReadsBefore)
    }

    nonisolated private static let restartOrders: [[RestartStep]] = [
        [.listed, .hello, .reported], [.listed, .reported, .hello], [.hello, .listed, .reported],
        [.hello, .reported, .listed], [.reported, .listed, .hello], [.reported, .hello, .listed],
    ]

    @Test(arguments: restartOrders, RestartWhen.allCases)
    func aTakeStartedWhileUltimateRestartsGoesToItsPageWhenItComesBackInAnyOrder(steps: [RestartStep], when: RestartWhen) async {
        let (submitted, _, _, _) = await takeDuringUltimateRestart(steps: steps, when: when)
        let id61 = AgentSessionID.make(
            agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: "/u/.ultimate/projects/app-1234", native: "61").conversationKey)
        #expect(submitted == [id61])
    }

    @Test(arguments: restartOrders, RestartWhen.allCases)
    func aTakeStartedBeforeItsUltimateWasListedWaitsForIt(steps: [RestartStep], when: RestartWhen) async {
        let (submitted, hud, _, _) = await takeDuringUltimateRestart(
            steps: steps, when: when, listedBeforePress: false)
        let id61 = AgentSessionID.make(
            agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: "/u/.ultimate/projects/app-1234", native: "61").conversationKey)
        #expect(submitted == [id61], "\(hud.compactMap { if case .error(let message, _, _, _) = $0 { message } else { nil } })")
    }

    @Test func anAddressReadThatMissesOnceWhileTheProjectComesBackStillDelivers() async {
        let (submitted, hud, _, _) = await takeDuringUltimateRestart(
            steps: [.listed, .hello, .reported], when: .whileSpeaking, listedBeforePress: false, addressMissesOnceWhenListed: true)
        let id61 = AgentSessionID.make(
            agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: "/u/.ultimate/projects/app-1234", native: "61").conversationKey)
        #expect(submitted == [id61], "\(hud.compactMap { if case .error(let message, _, _, _) = $0 { message } else { nil } })")
    }

    @Test(arguments: RestartWhen.allCases)
    func anAddressReadThatMissesRightAfterThePageReportsStillDelivers(when: RestartWhen) async {
        let (submitted, hud, _, _) = await takeDuringUltimateRestart(
            steps: [.listed, .hello, .reported], when: when, listedBeforePress: false, addressMissesOnceWhenReported: true)
        let id61 = AgentSessionID.make(
            agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: "/u/.ultimate/projects/app-1234", native: "61").conversationKey)
        #expect(submitted == [id61], "\(hud.compactMap { if case .error(let message, _, _, _) = $0 { message } else { nil } })")
    }

    @Test func anUnlistedPageThatComesBackOnAnotherConversationDoesNotTakeTheTake() async {
        let (submitted, _, _, _) = await takeDuringUltimateRestart(
            steps: [.listed, .hello, .reported], when: .whileSpeaking, pageShowsAfter: "62", listedBeforePress: false)
        #expect(submitted.isEmpty)
    }

    @Test func aTakeWhoseUnlistedUltimateNeverComesBackNamesItAsNotAnswering() async {
        let (submitted, hud, _, _) = await takeDuringUltimateRestart(
            steps: [], when: .whileSpeaking, listedBeforePress: false, grace: .milliseconds(300))
        #expect(submitted.isEmpty)
        #expect(hud.contains {
            if case .error(let message, _, _, _) = $0 { message.contains("isn\u{2019}t answering. Nothing sent.") } else { false }
        })
    }

    @Test func aProjectBackOnlyAfterTheReleaseCutoffDoesNotTakeTheTake() async {
        let (submitted, hud, _, _) = await takeDuringUltimateRestart(
            steps: [.listed, .hello, .reported], when: .justAfterRelease, late: .afterTheCutoff, grace: .seconds(1))
        #expect(submitted.isEmpty)
        #expect(hud.contains {
            if case .error(let message, _, _, _) = $0 { message.hasPrefix("Ultimate for app isn\u{2019}t answering. Nothing sent.") } else { false }
        })
    }

    @Test func aTakeWhoseUltimateNeverComesBackSaysItIsNotAnsweringAndBacksOffItsRereads() async {
        let (submitted, hud, reads, _) = await takeDuringUltimateRestart(steps: [], when: .whileSpeaking, grace: .seconds(1))
        #expect(submitted.isEmpty)
        #expect(reads <= 12, "\(reads) project reads in about a second of waiting")
        #expect(hud.contains {
            if case .error(let message, _, _, _) = $0 { message.hasPrefix("Ultimate for app isn\u{2019}t answering. Nothing sent.") } else { false }
        })
    }

    @Test func aPageThatLostFocusBeforeItsServerStoppedStillGetsTheTakeWhenItComesBack() async {
        let (submitted, _, _, _) = await takeDuringUltimateRestart(steps: [.listed, .hello, .reported], when: .whileSpeaking, pageFocusedAtStop: false)
        let id61 = AgentSessionID.make(
            agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: "/u/.ultimate/projects/app-1234", native: "61").conversationKey)
        #expect(submitted == [id61])
    }

    @Test func aPageThatNeverReportedItsConversationWaitsWithBackedOffRereadsAndSaysItIsNotAnswering() async {
        let (submitted, hud, reads, frontReads) = await takeDuringUltimateRestart(
            steps: [], when: .whileSpeaking, pageEverFocused: false, grace: .seconds(1))
        #expect(submitted.isEmpty)
        #expect(reads <= 12, "\(reads) project reads in about a second of waiting")
        #expect(frontReads <= 30, "\(frontReads) reads of the page address")
        #expect(hud.contains {
            if case .error(let message, _, _, _) = $0 { message.hasPrefix("Ultimate for app isn\u{2019}t answering. Nothing sent.") } else { false }
        })
    }

    @Test func aPageThatNeverReportedItsConversationTakesTheTakeWhenItComesBackShowingOne() async {
        let (submitted, _, _, _) = await takeDuringUltimateRestart(steps: [.listed, .hello, .reported], when: .whileSpeaking, pageEverFocused: false)
        let id61 = AgentSessionID.make(
            agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: "/u/.ultimate/projects/app-1234", native: "61").conversationKey)
        #expect(submitted == [id61])
    }

    @Test func aRestartedPageShowingAnotherConversationDoesNotTakeTheTake() async {
        let (submitted, hud, _, _) = await takeDuringUltimateRestart(steps: [.listed, .hello, .reported], when: .whileSpeaking, pageShowsAfter: "62")
        #expect(submitted.isEmpty)
        #expect(hud.contains {
            if case .error(let message, _, _, _) = $0 {
                message.hasPrefix("Ultimate for app restarted while you spoke, and \(Branding.appName) couldn\u{2019}t confirm the conversation in front.")
            } else { false }
        })
    }

    @Test func aDelayedFirstUltimatePageReportArrivingAfterRefreshStillDelivers() async {
        let home = "/u/.ultimate/projects/app-1234"
        let browser = AgentHostApp(bundle: "com.google.Chrome.app.x", pid: 40, name: "Ultimate", window: "cg:400")
        let project = UltimateHost.Running(home: home, project: .init(root: "/w/app", name: "app"), lock: .init(pid: 9, port: 4747))
        let ultimate = UltimateHost(
            home: "/u", enrolled: { [UltimateNamingTests.setup] }, readProjects: { _ in [project] },
            readConversations: { _, _ in .connector([.init(id: "53", handle: "@ultimate", folder: "/w/app"), .init(id: "61", folder: "/w/61")]) },
            readFront: { _, _ in .declined }, show: { _, _ in .unanswered }, retitle: { _, _, _ in false },
            frontApp: { browser },
            documentURL: { _ in URL(string: "http://ultimate.localhost:4747/?conversation=61") },
            activate: { _, _ in false })
        let snapshot = TargetSnapshot(bundleId: browser.bundle, pid: Int32(browser.pid), focusedWindowId: browser.window)
        let rig = await rig("Plan the release.", front: FrontWindow(snapshot), frontGrace: waitForLimit,
                            hosts: [AgentHostIntegration(kind: UltimateHost.kind, make: { ultimate })])
        defer { rig.cleanUp() }
        let id61 = AgentSessionID.make(agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: home, native: "61").conversationKey)
        var hello = AgentHostTests.hello(id61)
        hello.agent = "ultimate"
        hello.instance = "plugin/" + hello.session
        hello.features = ["shown", "readiness"]
        rig.hub.handle(.hello(hello))
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        await waitFor(within: .milliseconds(150)) { false }
        rig.hub.handle(.shown(session: id61, on: true))
        await rig.controller.agentFrontTask?.value
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        let submitted = rig.sent.compactMap { if case .submit(_, let session, let text, _, _, _, _, _) = $0.0 { (session, text) } else { nil } }
        #expect(submitted.map(\.0) == [id61])
        #expect(submitted.map(\.1) == ["Plan the release."])
    }

    private func starts(_ rig: Rig) -> [String] {
        rig.sent.compactMap { if case .start(_, _, let text, _) = $0.0 { text } else { nil } }
    }

    @Test func dictationOnAHostsNewConversationPageStartsAConversationThereWithNoKeyPress() async {
        let (rig, host) = await newConversationRig()
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        #expect(starts(rig) == ["Plan the release."])
        #expect(rig.returns.pressed.isEmpty)
        #expect(host.delivered.isEmpty)
        #expect(rosters(rig).last??.targetName == "a new Example conversation")
        #expect(rig.hud.states.contains(.commandDone(summary: "a new Example conversation", detail: "Sent")))
    }

    @Test(arguments: [
        (false, "Example Work doesn\u{2019}t have the \(Branding.appName) plugin. Nothing sent. Agent settings shows how to install it."),
        (true, "Example Work isn\u{2019}t connected. Nothing sent. Agent settings shows its status."),
    ])
    func dictationWithACopyOfAHostInFrontThatCannotBeHeardNamesItAndWhatIsMissing(enrolled: Bool, line: String) async {
        let host = AgentHostTests.FakeHost()
        host.copy = AgentHostCopy(name: "Example Work", instance: "/Users/a/.work", enrolled: enrolled)
        let rig = await rig("Plan the release.", front: FrontWindow(Self.hostApp), hosts: [AgentHostIntegration(kind: AgentHostTests.kind, make: { host })])
        defer { rig.cleanUp() }
        rig.transport.unreachable.insert(AgentSessionID.make(
            agent: "example", native: AgentHostLocation(host: "example", instance: "/Users/a/.work", native: "new conversation").conversationKey))
        await take(rig, readingTheFront: true)
        #expect(starts(rig).isEmpty)
        #expect(rig.hud.states.contains { if case .error(let message, .openAgents?, _, _) = $0 { message.hasPrefix(line) } else { false } })
    }

    @Test(arguments: [
        (AgentHub.HostCopyNotReady.windowUnknown("Example Work"),
         "\(Branding.appName) can\u{2019}t read which Example Work window is in front. Nothing sent. Click in Example Work\u{2019}s window, then try again.",
         false),
        (.nothingShown("Example Work"),
         "Example Work hasn\u{2019}t shown \(Branding.appName) a conversation. Nothing sent. Open or click in one in Example Work, then try again.",
         false),
        (.pageSilent("Example Work"),
         "Example Work\u{2019}s page isn\u{2019}t reporting to \(Branding.appName). Nothing sent. Reload the page; if that doesn\u{2019}t help, Example Work\u{2019}s status line names the extension problem.",
         false),
        (.notListed("Example Work"),
         "Example Work\u{2019}s conversation in front isn\u{2019}t in its list yet. Nothing sent. Try again in a moment.", false),
        (.notAnswering("Ultimate for app"), "Ultimate for app isn\u{2019}t answering. Nothing sent.", false),
        (.cannotStart("Example Work"),
         "Example Work\u{2019}s plugin can\u{2019}t start conversations. Nothing sent. Agent settings can update it.", true),
    ])
    func eachReadinessGapOfACopyInFrontSaysWhatToDo(notReady: AgentHub.HostCopyNotReady, line: String, opensSettings: Bool) async {
        #expect(AgentOutput.notReadyLine(notReady) == line)
        #expect(AgentTake.action(for: notReady, mode: "agent") == (opensSettings ? .openAgents("agent") : nil))
    }

    @Test func aCopyWhoseWindowCannotBeReadWithoutAccessibilityOffersAccessibilitySettings() {
        let notReady = AgentHub.HostCopyNotReady.needsAccessibility("Example Work")
        #expect(AgentOutput.notReadyLine(notReady)
            == "Accessibility is off \u{2014} \(Branding.appName) can\u{2019}t read which Example Work window is in front. Nothing sent.")
        #expect(AgentTake.action(for: notReady, mode: "agent") == .openAccessibilitySettings)
    }

    @Test func dictationWithAConnectedCopyThatReportsNothingInFrontSaysSoInsteadOfNoConversationFocused() async {
        let host = AgentHostTests.FakeHost()
        host.copy = AgentHostCopy(name: "Example Work", instance: "/Users/a/.work", enrolled: true)
        host.window = AgentHostApp(bundle: "dev.example.app", pid: 50, name: "Example", window: "cg:7", instance: "/Users/a/.work")
        let rig = await rig("Plan the release.", front: FrontWindow(Self.hostApp), hosts: [AgentHostIntegration(kind: AgentHostTests.kind, make: { host })])
        defer { rig.cleanUp() }
        var hello = AgentHostTests.hello(AgentSessionID.make(
            agent: "example", native: AgentHostLocation(host: "example", instance: "/Users/a/.work", native: "new conversation").conversationKey))
        hello.agent = "example"
        hello.instance = "plugin/" + hello.session
        rig.hub.handle(.hello(hello))
        await take(rig, readingTheFront: true)
        #expect(starts(rig).isEmpty)
        let line = "Example Work hasn\u{2019}t shown \(Branding.appName) a conversation. Nothing sent."
        #expect(rig.hud.states.contains { if case .error(let message, nil, _, _) = $0 { message.hasPrefix(line) } else { false } })
    }

    @Test func dictationWithACopyInFrontWhoseDataFolderIsNotSetUpNamesItWithoutSendingTheUserToSettings() async {
        let host = AgentHostTests.FakeHost()
        host.copy = AgentHostCopy(name: "Example Work", instance: "/Users/a/.work", enrolled: false, setUp: false)
        let rig = await rig("Plan the release.", front: FrontWindow(Self.hostApp), hosts: [AgentHostIntegration(kind: AgentHostTests.kind, make: { host })])
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        #expect(starts(rig).isEmpty)
        let line = "Example Work\u{2019}s data folder isn\u{2019}t set up yet. Nothing sent. Reopen Example Work to set it up."
        #expect(rig.hud.states.contains { if case .error(let message, nil, _, _) = $0 { message.hasPrefix(line) } else { false } })
    }

    @Test func aNewConversationPageThatLeftTheFrontBeforeSendingIsNeverSentTo() async {
        let (rig, host) = await newConversationRig()
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        await rig.controller.agentFrontTask?.value
        host.window = AgentHostApp(bundle: "dev.example.app", pid: 50, name: "Example", window: "cg:8", instance: AgentHostTests.instance)
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(starts(rig).isEmpty)
        #expect(rig.hud.states.contains { if case .error(let message, _, _, _) = $0 { message.hasPrefix("Example\u{2019}s page for a new conversation is no longer in front. Nothing sent.") } else { false } })
    }

    @Test func aKeyPressBeforeTheReadLandedKeepsTheNewConversationPageFromCounting() async {
        let (rig, _) = await newConversationRig()
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        let switchedAt = (rig.controller.takePressedAt ?? .now()).uptimeNanoseconds + 1
        await rig.controller.agentFrontTask?.value
        #expect(rosters(rig).compactMap { $0 }.last?.targetName == "a new Example conversation")
        rig.inputs.note(at: switchedAt)
        #expect(rosters(rig).compactMap { $0 }.last?.targetName == nil)
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(starts(rig).isEmpty)
        #expect(rig.hud.states.contains { if case .error(let message, _, _, _) = $0 { message.hasPrefix(AgentRecipient.nothingFocused) } else { false } })
    }

    @Test func aNamedConversationStillGoesToThatConversationFromTheNewConversationPage() async {
        let (rig, _) = await newConversationRig("Tell keyscribe, run the tests.")
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        #expect(starts(rig).isEmpty)
        #expect(rig.texts == ["run the tests."])
    }

    @Test(arguments: [AgentFocusResult.exact, .app("Ghostty"), .unsupported("kitty")])
    func openingAConversationThatMovedFocusRecordsWhereTheUserWasForGoBack(result: AgentFocusResult) async {
        let runner = BackRunner()
        let front = FrontWindow(Self.textEdit)
        let focus = Focus(result)
        focus.whileFocusing = { front.snapshot = Self.terminal }
        let rig = await rig("Switch to keyscribe blue.", focused: "claude:s1", voiceCommands: runner, focus: focus, front: front)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(focus.sessions == ["claude:s2"])
        #expect(runner.recorded == [VoiceCommandOrigin(bundleId: "com.apple.TextEdit", pid: 42, windowId: "cg:7")])
        #expect(runner.ran.isEmpty)
    }

    @Test func openingFromAnotherSessionInTheSameWindowRecordsThatSessionAsTheReturn() async {
        let runner = BackRunner()
        let rig = await rig("Switch to keyscribe blue.", focused: "claude:s1", voiceCommands: runner, focus: Focus(),
                      front: FrontWindow(Self.terminal), sessionInFront: Front("claude:s1"))
        defer { rig.cleanUp() }
        await take(rig)
        #expect(runner.recorded == [VoiceCommandOrigin(bundleId: "com.mitchellh.ghostty", pid: 9, windowId: "cg:3", session: "claude:s1")])
    }

    @Test func aSessionShownInAnotherWindowOfThePressedTerminalIsNotAttachedToThatWindow() async {
        let runner = BackRunner()
        let rig = await rig("Switch to keyscribe blue.", focused: "claude:s1", voiceCommands: runner, focus: Focus(),
                      front: FrontWindow(Self.terminal), sessionInFront: Front("claude:s1", window: "cg:5"))
        defer { rig.cleanUp() }
        await take(rig)
        #expect(runner.recorded.isEmpty)
    }

    @Test func openingTheConversationAlreadyShownRecordsNoReturnDestination() async {
        let runner = BackRunner()
        let rig = await rig("Switch to keyscribe blue.", focused: "claude:s1", voiceCommands: runner, focus: Focus(),
                      front: FrontWindow(Self.terminal), sessionInFront: Front("claude:s2"))
        defer { rig.cleanUp() }
        await take(rig)
        #expect(runner.recorded.isEmpty)
    }

    @Test func theRunnerCanReturnToSessionsThroughTheHubWithoutChangingTheRecipient() async {
        let runner = BackRunner()
        let focus = Focus()
        let rig = await rig("", focused: "claude:s1", voiceCommands: runner, focus: focus, sessionInFront: Front("claude:s2"))
        defer { rig.cleanUp() }
        let sessions = try? #require(runner.sessions)
        #expect(await sessions?.inFront() == FrontSession(id: "claude:s2", app: FrontApp(bundle: "com.mitchellh.ghostty", pid: 9, name: "Ghostty", window: "cg:3")))
        #expect(sessions?.handle("claude:s2") == "keyscribe blue")
        #expect(await sessions?.open("claude:s2", { true }) == .exact)
        #expect(focus.sessions == ["claude:s2"])
    }

    @Test func openingAConversationAlreadyInFrontKeepsTheEarlierReturnDestination() async {
        let runner = BackRunner()
        let rig = await rig("Switch to keyscribe blue.", focused: "claude:s1", voiceCommands: runner, focus: Focus(), front: FrontWindow(Self.terminal))
        defer { rig.cleanUp() }
        await take(rig)
        #expect(runner.recorded.isEmpty)
    }

    @Test func anOpenThatBroughtNothingForwardRecordsNoReturnDestination() async {
        let runner = BackRunner()
        let front = FrontWindow(Self.textEdit)
        let focus = Focus(.none)
        focus.whileFocusing = { front.snapshot = Self.terminal }
        let rig = await rig("Switch to keyscribe blue.", focused: "claude:s1", voiceCommands: runner, focus: focus, front: front)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(runner.recorded.isEmpty)
    }

    @Test func goBackOnTheAgentTriggerReturnsLocallyAndSendsNothing() async {
        let runner = BackRunner()
        let focus = Focus()
        let rig = await rig("Go back.", focused: "claude:s1", voiceCommands: runner, focus: focus, front: FrontWindow(Self.terminal))
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        let entry = await lastHistoryEntry(rig)
        #expect(runner.ran.map(\.transcript) == ["go back"])
        #expect(runner.ran.first?.origin == VoiceCommandOrigin(bundleId: "com.mitchellh.ghostty", pid: 9, windowId: "cg:3"))
        #expect(rig.sent.isEmpty)
        #expect(focus.sessions.isEmpty)
        #expect(rig.hud.states.contains(.commandDone(summary: "TextEdit")))
        #expect(entry?.summary == "Returns to TextEdit.")
        #expect(entry?.outcome == .inserted)
        #expect(fact(entry, "Command") == "Go back")
        #expect(fact(entry, "Conversation in front") == "keyscribe")
    }

    @Test(arguments: ["Go back.", "Repeat that."])
    func aTakeThatNamesNoConversationDoesNotWaitForAPlaceRead(text: String) async {
        let runner = BackRunner()
        runner.outcome = .done(summary: "docs", command: "Replays the last spoken reply.")
        let reader = SlowReader()
        let rig = await rig(text, focused: "claude:s1", voiceCommands: runner, places: reader)
        defer { rig.cleanUp() }
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
        rig.controller.placeNamesGrace = .seconds(60)
        reader.blocking = true
        await take(rig)
        #expect(rig.hub.placeTracker?.reading != nil)
        #expect(runner.ran.count == 1)
        reader.blocking = false
        reader.release.signal()
        while let reading = rig.hub.placeTracker?.reading { await reading.value }
    }

    @Test(arguments: ["Repeat that.", "say that again"])
    func repeatThatOnTheAgentTriggerReplaysLocallyAndSendsNothing(text: String) async {
        let runner = BackRunner()
        runner.outcome = .done(summary: "docs", command: "Replays the last spoken reply.")
        let rig = await rig(text, focused: "claude:s1", voiceCommands: runner)
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        let entry = await lastHistoryEntry(rig)
        #expect(runner.ran.map(\.transcript) == ["repeat that"])
        #expect(rig.sent.isEmpty)
        #expect(entry?.outcome == .inserted)
        #expect(fact(entry, "Command") == "Repeat that")
        #expect(fact(entry, "Conversation in front") == "keyscribe")
    }

    @Test func renamingThisSessionRenamesTheFocusedConversationAndSendsNothing() async {
        let rig = await rig("Rename this session to Auth Refactor 2.", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        let entry = await lastHistoryEntry(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hub.handle(of: "claude:s1") == "auth refactor two")
        #expect(rig.hub.handle(of: "claude:s2") == "keyscribe blue")
        #expect(rig.hud.states.contains(.commandDone(summary: "Renamed keyscribe to auth refactor two", detail: "Agent")))
        #expect(entry?.outcome == .inserted)
        #expect(fact(entry, "Command") == "Rename")
        #expect(fact(entry, "New name") == "auth refactor two")
        #expect(fact(entry, "Chosen by") == "The conversation in front")
    }

    @Test func renamingThisSessionRenamesTheConversationInFront() async {
        let rig = await inFront("Rename this session to docs")
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        #expect(rig.sent.isEmpty)
        #expect(rig.hub.handle(of: "claude:s2") == "docs")
        #expect(rig.hub.handle(of: "claude:s1") == "keyscribe")
        #expect(fact(await lastHistoryEntry(rig), "Chosen by") == "The conversation in front")
    }

    @Test func aRenameIsSavedForTheNextLaunch() async {
        let rig = await rig("Rename this session to docs", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        let saved = try? String(contentsOf: rig.supportDir.appendingPathComponent("agents").appendingPathComponent(AgentNameStore.fileName), encoding: .utf8)
        #expect(saved?.contains("docs") == true)
    }

    @Test(arguments: [
        ("Rename this session to keyscribe blue", "Another conversation is already called \u{201C}keyscribe blue\u{201D}"),
        ("Rename this session to session 3", "\u{201C}Conversation\u{201D} or \u{201C}session\u{201D} followed by a number is how you say a row, so it cannot be a name"),
        ("Rename this session to \(Array(repeating: "abcdefghijklmnopq", count: 4).joined(separator: " "))",
         "A name can be up to \(AgentHandles.nameLimit) characters"),
    ])
    func aRenameThatCannotTakeTheNameKeepsTheOldOne(text: String, message: String) async {
        let rig = await rig(text, focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        let entry = await lastHistoryEntry(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hub.handle(of: "claude:s1") == "keyscribe")
        #expect(rig.hud.states.contains { if case .error(let shown, _, _, _) = $0 { shown == message } else { false } })
        #expect(entry?.outcome == .failed)
        #expect(fact(entry, "Command") == "Rename")
    }

    @Test func aRenameWithNoCurrentConversationSaysSoAndRenamesNothing() async {
        let rig = await rig("Rename this session to docs")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hub.handle(of: "claude:s1") == "keyscribe")
        #expect(rig.hub.handle(of: "claude:s2") == "keyscribe blue")
        #expect(rig.hud.states.contains(.error(
            message: "Switch to a conversation, then say the rename command again", action: .openAgents(Mode.agentModeId),
            heard: HeardExcerpt(heard: "Rename this session to docs"))))
    }

    @Test func aDisconnectedConversationInFrontIsRenamedWithoutReconnectingIt() async {
        let rig = await inFront("Rename this session to docs", glance: Front("claude:s1"))
        defer { rig.cleanUp() }
        rig.hub.disconnect("claude:s1")
        await take(rig, readingTheFront: true)
        let entry = await lastHistoryEntry(rig)
        #expect(rig.sent.allSatisfy { if case .quiet = $0.0 { true } else { false } })
        #expect(rig.hub.directory.conversation(id: "claude:s1")?.handle == "docs")
        #expect(rig.hub.isExcluded("claude:s1"))
        #expect(rig.hud.states.contains(.commandDone(
            summary: "Renamed keyscribe to docs", detail: "keyscribe is disconnected, so only \(Branding.appName)\u{2019}s name changed")))
        #expect(entry?.outcome == .inserted)
        #expect(fact(entry, "New name") == "docs")
        #expect(fact(entry, "Conversation")?.hasPrefix("keyscribe") == true)
        #expect(fact(entry, "App title") == "keyscribe is disconnected, so only \(Branding.appName)\u{2019}s name changed")
    }

    @MainActor final class Retitles { var made: [String] = [] }

    enum DisconnectedPage: String, CaseIterable, Sendable { case reported, read, sideChatReported, sideChatRead }

    private func ultimatePageShowingADisconnectedConversation(
        _ said: String, _ page: DisconnectedPage = .reported, grace: Duration = waitForLimit
    ) async -> (Rig, id: String, other: String, old: String, retitles: Retitles) {
        let home = "/u/.ultimate/projects/app-1234"
        let browser = AgentHostApp(bundle: "com.google.Chrome.app.x", pid: 40, name: "Ultimate", window: "cg:400")
        let project = UltimateHost.Running(home: home, project: .init(root: "/w/app", name: "app"), lock: .init(pid: 9, port: 4747))
        let id53 = AgentSessionID.make(agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: home, native: "53").conversationKey)
        let id61 = AgentSessionID.make(agent: "ultimate", native: AgentHostLocation(host: "ultimate", instance: home, native: "61").conversationKey)
        let sideChat = page == .sideChatReported || page == .sideChatRead
        let pageConversation = sideChat ? "61" : "53"
        let problem = "@ultimate is disconnected from \(Branding.appName). Reconnect it in \(Branding.appName)\u{2019}s Agent settings."
        let reads = page == .read || page == .sideChatRead
        let retitles = Retitles()
        let ultimate = UltimateHost(
            home: "/u", enrolled: { [UltimateNamingTests.setup] }, readProjects: { _ in [project] },
            readConversations: { _, _ in .connector([.init(id: "53", handle: "@ultimate", folder: "/w/app"), .init(id: "61", folder: "/w/61")]) },
            readFront: { _, _ in
                reads ? .answered(.init(conversation: nil, pageConversation: pageConversation, on: false, newConversation: false,
                                        problem: problem, disconnected: "53")) : .declined
            },
            show: { _, _ in .unanswered },
            retitle: { _, _, name in await MainActor.run { retitles.made.append(name) }; return true },
            frontApp: { browser },
            documentURL: { _ in URL(string: "http://ultimate.localhost:4747/?conversation=\(pageConversation)") },
            activate: { _, _ in false })
        let snapshot = TargetSnapshot(bundleId: browser.bundle, pid: Int32(browser.pid), focusedWindowId: browser.window)
        let rig = await rig(said, front: FrontWindow(snapshot), frontGrace: grace,
                            hosts: [AgentHostIntegration(kind: UltimateHost.kind, make: { ultimate })])
        for id in [id53, id61] {
            var hello = AgentHostTests.hello(id)
            hello.agent = "ultimate"
            hello.instance = "plugin/" + hello.session
            hello.features = ["shown", "readiness"]
            rig.hub.handle(.hello(hello))
        }
        await waitFor { rig.hub.directory.conversation(id: id53) != nil }
        let old = rig.hub.directory.conversation(id: id53)?.handle ?? ""
        rig.hub.disconnect(id53)
        rig.hub.handle(.shown(session: id61, on: false, problem: problem, pageConversation: pageConversation, disconnected: id53))
        return (rig, id53, id61, old, retitles)
    }

    @Test(arguments: DisconnectedPage.allCases)
    func aDisconnectedConversationAnUltimatePageShowsIsRenamedAndItsTitleIsLeftAlone(page: DisconnectedPage) async {
        let (rig, id, other, old, retitles) = await ultimatePageShowingADisconnectedConversation("Rename this conversation to reviewer", page)
        defer { rig.cleanUp() }
        let otherName = rig.hub.directory.conversation(id: other)?.handle
        await take(rig, readingTheFront: true)
        let entry = await lastHistoryEntry(rig)
        #expect(rig.sent.allSatisfy { if case .quiet = $0.0 { true } else { false } })
        #expect(rig.hub.directory.conversation(id: id)?.handle == "reviewer")
        #expect(rig.hub.directory.conversation(id: other)?.handle == otherName)
        #expect(retitles.made.isEmpty)
        #expect(rig.hud.states.contains(.commandDone(
            summary: "Renamed \(old) to reviewer", detail: "\(old) is disconnected, so only \(Branding.appName)\u{2019}s name changed")))
        #expect(fact(entry, "Conversation")?.hasPrefix(old) == true)
    }

    @Test func anUltimateReportOfADisconnectedConversationLapsesOnceNoConnectedConversationCanCorrectIt() async {
        let (rig, id, other, old, _) = await ultimatePageShowingADisconnectedConversation(
            "Rename this conversation to reviewer", .sideChatReported, grace: .seconds(5))
        defer { rig.cleanUp() }
        let otherName = rig.hub.directory.conversation(id: other)?.handle
        rig.hub.disconnect(other)
        await take(rig, readingTheFront: true)
        #expect(rig.hub.directory.conversation(id: id)?.handle == old)
        #expect(rig.hub.directory.conversation(id: other)?.handle == otherName)
        #expect(!rig.hud.states.contains { if case .commandDone = $0 { true } else { false } })
    }

    @Test func dictationToADisconnectedConversationAnUltimatePageShowsSaysItIsDisconnected() async {
        let (rig, id, _, _, _) = await ultimatePageShowingADisconnectedConversation("Plan the release.")
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        #expect(rig.sent.allSatisfy { if case .quiet = $0.0 { true } else { false } })
        #expect(rig.hud.states.contains { if case .error(let shown, .openAgents(_, let reveal)?, _, _) = $0 { shown.hasPrefix("The conversation in front is disconnected.") && reveal == [id] } else { false } })
    }

    enum DisconnectedFrontOrdering: String, CaseIterable, Sendable {
        case reportedThenAsked, reportedBeforeTheDisconnectLands, reporterDisconnectedSince, reporterPluginLostSince,
             reporterSaidHelloAgainSince, conversationReconnectedSince, frontMovedToAConnectedThreadSince, frontMovedToAPageWithNoThreadSince
    }

    @Test(arguments: DisconnectedFrontOrdering.allCases)
    func aDisconnectedThreadAHostShowsIsTheFrontOnlyWhileAConnectedThreadStillReportsIt(ordering: DisconnectedFrontOrdering) async {
        let host = AgentHostTests.FakeHost()
        host.frontNeedsReport = true
        let app = AgentHostApp(bundle: "dev.example.app", pid: 50, name: "Example", window: "cg:7", instance: AgentHostTests.instance)
        host.window = app
        host.copy = AgentHostCopy(name: "Example", instance: AgentHostTests.instance, enrolled: true)
        host.conversations = [AgentHostTests.thread("t1"), AgentHostTests.thread("t2")]
        let rig = await rig("Rename this conversation to reviewer", front: FrontWindow(Self.hostApp),
                            hosts: [AgentHostIntegration(kind: AgentHostTests.kind, make: { host })])
        defer { rig.cleanUp() }
        let (t1, t2) = (AgentHostTests.id("t1"), AgentHostTests.id("t2"))
        for thread in [t1, t2] {
            rig.hub.handle(.hello(.init(protocolVersion: 3, agent: "example", agentVersion: "", instance: "i9", session: thread, pid: 0, features: ["shown"])))
        }
        await waitFor { rig.hub.directory.conversation(id: t1) != nil && rig.hub.directory.conversation(id: t2) != nil }
        let (one, two) = (rig.hub.directory.conversation(id: t1)?.handle ?? "", rig.hub.directory.conversation(id: t2)?.handle ?? "")
        host.front = .shown(AgentHostTests.location("t1"), in: app)
        let report = AgentEvent.shown(session: t2, on: false, disconnected: t1)
        if ordering == .reportedBeforeTheDisconnectLands {
            rig.hub.handle(report)
            rig.hub.disconnect(t1)
        } else {
            rig.hub.disconnect(t1)
            rig.hub.handle(report)
        }
        switch ordering {
        case .reporterDisconnectedSince: rig.hub.disconnect(t2)
        case .reporterPluginLostSince: rig.transport.live = false
        case .conversationReconnectedSince: rig.hub.reconnect(t1)
        case .reporterSaidHelloAgainSince:
            host.front = .shown(AgentHostTests.location("t2"), in: app)
            rig.hub.handle(.hello(.init(protocolVersion: 3, agent: "example", agentVersion: "", instance: "i10", session: t2, pid: 0, features: ["shown"])))
        case .frontMovedToAConnectedThreadSince:
            host.front = .shown(AgentHostTests.location("t2"), in: app)
            rig.hub.handle(.shown(session: t2, on: true))
        case .frontMovedToAPageWithNoThreadSince:
            host.front = .unknown
            rig.hub.handle(.shown(session: t2, on: false))
        case .reportedThenAsked, .reportedBeforeTheDisconnectLands: break
        }
        await take(rig, readingTheFront: true)
        let names = (rig.hub.directory.conversation(id: t1)?.handle, rig.hub.directory.conversation(id: t2)?.handle)
        #expect(host.delivered.isEmpty)
        #expect(host.retitled.isEmpty || ordering == .frontMovedToAConnectedThreadSince)
        switch ordering {
        case .reportedThenAsked, .reportedBeforeTheDisconnectLands:
            #expect(names == ("reviewer", two))
            #expect(rig.hud.states.contains(.commandDone(
                summary: "Renamed \(one) to reviewer", detail: "\(one) is disconnected, so only \(Branding.appName)\u{2019}s name changed")))
        case .frontMovedToAConnectedThreadSince:
            #expect(names == (one, "reviewer"))
        case .reporterDisconnectedSince, .reporterPluginLostSince, .reporterSaidHelloAgainSince, .conversationReconnectedSince,
             .frontMovedToAPageWithNoThreadSince:
            #expect(names == (one, two))
            #expect(rig.hud.states.contains { if case .error = $0 { true } else { false } })
        }
    }

    @Test func dictationToADisconnectedThreadAHostShowsSaysItIsDisconnected() async {
        let host = AgentHostTests.FakeHost()
        host.frontNeedsReport = true
        let app = AgentHostApp(bundle: "dev.example.app", pid: 50, name: "Example", window: "cg:7", instance: AgentHostTests.instance)
        host.window = app
        host.copy = AgentHostCopy(name: "Example", instance: AgentHostTests.instance, enrolled: true)
        host.conversations = [AgentHostTests.thread("t1"), AgentHostTests.thread("t2")]
        let rig = await rig("Plan the release.", front: FrontWindow(Self.hostApp), hosts: [AgentHostIntegration(kind: AgentHostTests.kind, make: { host })])
        defer { rig.cleanUp() }
        for thread in ["t1", "t2"] {
            rig.hub.handle(.hello(.init(protocolVersion: 3, agent: "example", agentVersion: "", instance: "i9",
                                       session: AgentHostTests.id(thread), pid: 0, features: ["shown"])))
        }
        await waitFor { rig.hub.directory.conversation(id: AgentHostTests.id("t1")) != nil }
        rig.hub.disconnect(AgentHostTests.id("t1"))
        host.front = .shown(AgentHostTests.location("t1"), in: app)
        rig.hub.handle(.shown(session: AgentHostTests.id("t2"), on: false, disconnected: AgentHostTests.id("t1")))
        await take(rig, readingTheFront: true)
        #expect(host.delivered.isEmpty)
        #expect(rig.hud.states.contains { if case .error(let shown, .openAgents(_, let reveal)?, _, _) = $0 { shown.hasPrefix("The conversation in front is disconnected.") && reveal == [AgentHostTests.id("t1")] } else { false } })
    }

    @Test func aRenameWithACopyInFrontThatCannotBeHeardNamesItAndRenamesNothing() async {
        let host = AgentHostTests.FakeHost()
        host.copy = AgentHostCopy(name: "Example Work", instance: "/Users/a/.work", enrolled: true)
        let rig = await rig("Rename this session to docs", front: FrontWindow(Self.hostApp), hosts: [AgentHostIntegration(kind: AgentHostTests.kind, make: { host })])
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        let entry = await lastHistoryEntry(rig)
        let line = "Example Work isn\u{2019}t connected. Nothing was renamed. Agent settings shows its status."
        #expect(rig.sent.isEmpty)
        #expect(rig.hub.handle(of: "claude:s1") == "keyscribe")
        #expect(rig.hud.states.contains(.error(message: line, action: .openAgents(Mode.agentModeId), heard: HeardExcerpt(heard: "Rename this session to docs"))))
        #expect(entry?.outcome == .failed)
        #expect(fact(entry, "Conversation in front") == line)
    }

    @Test(arguments: [
        ("Rename this session to", "No new name was heard. Nothing sent. Say \u{201C}rename this conversation to\u{201D} and the new name."),
        ("Rename this session to the one we used for the parser yesterday", "A name can be up to 4 words. Nothing sent."),
        ("Rename this session to docs. Run the tests.", "More words followed the name. Nothing sent. Say only the new name after \u{201C}rename this conversation to\u{201D}."),
    ])
    func aRenameWithoutAUsableNameIsHeldAndSendsNothing(text: String, message: String) async {
        let rig = await rig(text, focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        let entry = await lastHistoryEntry(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hub.handle(of: "claude:s1") == "keyscribe")
        #expect(rig.hud.states.contains { if case .error(let shown, _, _, _) = $0 { shown == message } else { false } })
        #expect(entry?.outcome == .failed)
        #expect(fact(entry, "Command") == "Rename")
    }


    @Test(arguments: [
        "Rename this session to docs, scratch that, notes.",
        "Rename this session to docs, scratch that. Rename this session to notes.",
    ])
    func scratchThatInsideARenameCorrectsTheName(text: String) async {
        let rig = await rig(text, focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hub.handle(of: "claude:s1") == "notes")
    }

    @Test func replacementsApplyToTheNameButNeverToTheRenameCommand() async {
        var mode = agentMode()
        mode.replacements = .init(includeGlobal: false, rules: [
            .init(heard: "this session", replace: "the session", regex: false),
            .init(heard: "Keys Crab", replace: "keyscribe", regex: false),
        ])
        let rig = await rig("Rename this session to Keys Crab docs", modes: [mode], focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hub.handle(of: "claude:s1") == "keyscribe docs")
    }

    @Test(arguments: ["Rename this session to docs", "Check on this conversation."])
    func losingTheMicrophoneDuringTheFrontReadNeitherRenamesNorAnswers(_ transcript: String) async throws {
        let slow = SlowFront()
        let clock = FrontClock()
        let rig = await rig(transcript, glance: slow, frontGrace: .seconds(30), clock: clock)
        defer { slow.release.fire(); rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        let cutoff = try #require(rig.controller.agentFrontCutoff)
        let waitingForFront = await waitFor { clock.wakes.contains(cutoff) }
        try #require(waitingForFront)
        rig.audio.loseCapture()
        slow.release.fire()
        await awaitTask(rig.controller.dictationTask, "take after losing capture")
        #expect(rig.hub.handle(of: "claude:s1") == "keyscribe")
        #expect(rig.hub.handle(of: "claude:s2") == "keyscribe blue")
        #expect(!rig.hud.states.contains { if case .advisory = $0 { true } else { false } })
        #expect(rig.hud.states.last == .hidden)
        #expect(!rig.controller.isBusy)
    }

    @Test(arguments: [
        ("Tell keyscribe rename this session to docs", "rename this session to docs"),
        ("Rename this to parseConfig", "Rename this to parseConfig"),
    ])
    func renameWordsInsideAMessageAreStillAMessage(text: String, sent: String) async {
        let rig = await rig(text, focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.texts == [sent])
        #expect(rig.hub.handle(of: "claude:s1") == "keyscribe")
    }

    @Test func goBackWithNothingToReturnToSaysSoAndSendsNothing() async {
        let runner = BackRunner()
        runner.outcome = .failed(message: "Nothing to go back to.")
        let rig = await rig("go back", focused: "claude:s1", voiceCommands: runner)
        defer { rig.cleanUp() }
        await take(rig)
        let entry = await lastHistoryEntry(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains { if case .error(let message, _, _, _) = $0 { message == "Nothing to go back to." } else { false } })
        #expect(entry?.outcome == .failed)
        #expect(entry?.failureReason == "Nothing to go back to.")
    }

    @Test(arguments: [
        ("Tell keyscribe go back", "go back"), ("Go back to the parser", "Go back to the parser"),
        ("Tell keyscribe repeat that", "repeat that"), ("Repeat that test run", "Repeat that test run"),
        ("Tell keyscribe that sounded wrong", "that sounded wrong"), ("That sounded wrong", "That sounded wrong"),
    ])
    func goBackInsideAMessageIsStillAMessage(text: String, sent: String) async {
        let runner = BackRunner()
        let rig = await rig(text, focused: "claude:s1", voiceCommands: runner)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.texts == [sent])
        #expect(runner.ran.isEmpty)
    }

    @Test func thatSoundedWrongAloneKeepsTheReplyOnlyWhileReplyUpdatesHaveOneToKeep() async {
        let runner = BackRunner()
        runner.outcome = .done(summary: "Kept the reply from keyscribe", command: "Keeps the reply.")
        let rig = await rig("That sounded wrong.", focused: "claude:s1", voiceCommands: runner)
        defer { rig.cleanUp() }
        let (output, _) = speaking(rig)
        rig.controller.recordSpokenReply(heard("keyscribe: Done.", origin: nil))
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return rig.controller.lastHeardReply != nil
        }
        #expect(rig.controller.lastHeardReply?.conversation == "keyscribe")
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(runner.ran.map(\.transcript) == ["that sounded wrong"])
        withExtendedLifetime(output) {}
    }

    @Test func thatSoundedWrongReachesTheAgentOnceReplyUpdatesAreTurnedOff() async {
        let runner = BackRunner()
        let rig = await rig("That sounded wrong.", focused: "claude:s1", voiceCommands: runner)
        defer { rig.cleanUp() }
        var updatesOn = true
        let (output, _) = speaking(rig, enabled: { updatesOn })
        rig.controller.recordSpokenReply(heard("keyscribe: Done.", origin: nil))
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return rig.controller.lastHeardReply != nil
        }
        #expect(rig.controller.lastHeardReply != nil)
        updatesOn = false
        await take(rig)
        #expect(rig.texts == ["That sounded wrong."])
        #expect(runner.ran.isEmpty)
        withExtendedLifetime(output) {}
    }

    @Test func aHeldMessageSaysItsWordsAreKeptAndKeepsThem() async {
        let rig = await rig("Tell frontend to run the tests", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains { state in
            if case .error(let message, _, _, _) = state { return message.hasSuffix(AgentOutput.keptHint) }
            return false
        })
        #expect(rig.controller.lastResult == "to run the tests")
        #expect(await lastHistoryEntry(rig)?.failureReason?.contains(AgentOutput.keptHint) == false)
    }

    @Test(arguments: ["Run the tests. Cancel.", "Run the tests. Never mind.", "Run the tests! Please cancel"])
    func cancelAsTheLastSentenceSendsNothingAndKeepsTheWords(text: String) async {
        let rig = await rig(text, focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        let entry = await lastHistoryEntry(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.captured.insertedText == nil)
        #expect(rig.hud.states.contains(.advisory(message: "Cancelled. Nothing sent.")))
        #expect(entry?.outcome == .cancelled)
        #expect(entry?.heard == text)
        #expect(entry?.summary == "Cancelled. Nothing sent.")
        #expect(fact(entry, "Command") == "Cancel")
        #expect(fact(entry, "Conversation in front") == "keyscribe")
        #expect(rig.controller.lastResult == text)
    }

    @Test(arguments: ["Cancel.", "never mind"])
    func cancelAloneIsSentLikeAnyMessage(text: String) async {
        let rig = await rig(text, focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.count == 1)
        #expect(await lastHistoryEntry(rig)?.outcome != .cancelled)
    }

    @Test func cancelAfterACommaIsStillAMessage() async {
        let rig = await rig("If the build fails, cancel.", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.count == 1)
    }

    @Test func cancelInsideAMessageIsStillAMessage() async {
        let rig = await rig("Tell keyscribe cancel the deployment", focused: "claude:s2")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.texts == ["cancel the deployment"])
    }

    @Test(arguments: ["Keyscribe blue.", "Tell keyscribe blue", "Keyscribe blue, please."])
    func aConversationNameAloneHoldsAndAsksForTheInstruction(text: String) async {
        let rig = await rig(text, focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.captured.insertedText == nil)
        #expect(rig.hud.states.contains { state in
            if case .error(let message, _, _, _) = state {
                return message == "Only a name was heard: \u{201C}keyscribe blue\u{201D}. Nothing sent. Say your instruction after \u{201C}keyscribe blue\u{201D}, or \u{201C}open keyscribe blue\u{201D} to bring it forward."
            }
            return false
        })
    }

    @Test func openingAConversationBringsItForwardAndSendsNothing() async {
        let focus = Focus()
        let rig = await rig("Switch to keyscribe blue.", focused: "claude:s1", focus: focus)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(focus.sessions == ["claude:s2"])
        #expect(rig.sent.isEmpty)
        #expect(rig.captured.insertedText == nil)
        #expect(rig.hud.states.contains(.commandDone(summary: "Opened keyscribe blue", detail: "Agent")))
    }

    @Test(arguments: [AgentFocusResult.app("Ghostty"), .unsupported("kitty"), .notAllowed("Ghostty"), .none])
    func aConversationWhoseTerminalWasNotSelectedSaysSo(result: AgentFocusResult) async {
        let rig = await rig("Open keyscribe blue.", focused: "claude:s1", focus: Focus(result))
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains(result.hudState(handle: "keyscribe blue", detail: "Agent")))
        #expect(!rig.hud.states.contains { if case .commandDone = $0 { true } else { false } })
    }

    final class HeldFocus: AgentTerminalFocusing, @unchecked Sendable {
        var started = false
        var released = false
        var asked = false
        func focus(
            session: String, pid: Int, environment: [String: String], stillWanted: @escaping @MainActor @Sendable () -> Bool,
            asking: @escaping @MainActor @Sendable (String) -> Void
        ) async -> AgentFocusResult {
            started = true
            while !released { try? await Task.sleep(for: .milliseconds(5)) }
            await asking("Ghostty")
            asked = true
            return .exact
        }
    }

    @Test func aCancelledOpenNeverShowsThePermissionHintAfterwards() async {
        let focus = HeldFocus()
        let rig = await rig("Open keyscribe blue.", focused: "claude:s1", focus: focus)
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await waitFor { focus.started }
        #expect(focus.started)
        rig.controller.cancel()
        focus.released = true
        await rig.controller.dictationTask?.value
        await waitFor { focus.asked }
        #expect(focus.asked)
        #expect(!rig.hud.states.contains { if case .transcribing(_, let status?, _) = $0 { status.hasPrefix("Allow access") } else { false } })
    }

    @Test func whileATerminalIsBeingFoundTheHUDSaysWhichConversationIsOpening() async {
        let rig = await rig("Open keyscribe blue.", focused: "claude:s1", focus: Focus())
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.hud.states.contains(.transcribing(mode: "keyscribe blue", status: "Opening\u{2026}")))
    }

    @Test func whileATerminalAsksForPermissionTheHUDSaysWhatItIsFor() async {
        let focus = Focus(.exact, asking: "Ghostty")
        let rig = await rig("Open keyscribe blue.", focused: "claude:s1", focus: focus)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.hud.states.contains(.transcribing(mode: "keyscribe blue", status: "Allow access to Ghostty to open its tab")))
    }

    @Test func anOpenVerbFollowedByAnInstructionIsSentAsSaid() async {
        let focus = Focus()
        let rig = await rig("Open the readme and fix the typo.", focused: "claude:s1", focus: focus)
        defer { rig.cleanUp() }
        await take(rig)
        #expect(focus.sessions.isEmpty)
        #expect(rig.sent.map(\.1) == ["claude:s1"])
        #expect(rig.texts == ["Open the readme and fix the typo."])
    }

    @Test func anAgentTakeWithoutABridgeReportsTheFailureAndSendsAndInsertsNothing() async {
        let rig = await rig("Run the tests.")
        defer { rig.cleanUp() }
        let sink = UsageWiringTests.Collected()
        let usage = UsageChannel(sink: sink)
        rig.controller.attach(usage: usage)
        rig.controller.agents = nil
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.captured.insertedText == nil)
        #expect(rig.hud.states.contains(.error(message: "Agent connection is unavailable", action: nil)))
        #expect(rig.controller.lastRecord?.outcome == .failed)
        _ = await sink.drained(through: usage)
        #expect(sink.takes.map(\.outcome) == [.failed(.agent)])
    }

    @Test func losingTheBridgeDuringARewriteEndsTheTakeAndKeepsTheText() async {
        var mode = agentMode()
        mode.aiRewrite = .init(connection: "c", prompt: "Tidy it.")
        let llm = HangingLLM()
        let rig = await rig(
            "Tell keyscribe blue to run the tests.", modes: [mode],
            connection: Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k"), llm: llm)
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await llm.started.wait()

        rig.controller.agents = nil
        llm.release.fire()
        await rig.controller.dictationTask?.value

        #expect(!rig.controller.isBusy)
        #expect(rig.sent.isEmpty)
        #expect(rig.captured.insertedText == nil)
        #expect(rig.controller.lastResult == "rewritten")
        #expect(rig.hud.states.contains { if case .error = $0 { true } else { false } })
    }

    @Test func aBackgroundReceiptWaitsForAPendingChoiceThenShows() async {
        let runner = ChoiceRunner()
        runner.pendingChoice = VoiceCommandPendingChoice(
            id: 1, choice: VoiceCommandChoice(family: .navigation, target: "x", matches: []), request: "", origin: nil,
            rows: [], places: [], scripts: [])
        let rig = await rig("", voiceCommands: runner)
        defer { rig.cleanUp() }
        let notice = HUDState.error(message: "keyscribe isn\u{2019}t connected to \(Branding.appName). Nothing sent.", action: nil, heard: nil)

        rig.controller.showAgentNotice(.notSent("keyscribe", reason: .connectorNotRunning()))
        await waitFor(within: .milliseconds(100)) { false }
        #expect(!rig.hud.states.contains(notice))

        runner.pendingChoice = nil
        await waitFor { rig.hud.states.contains(notice) }
        #expect(rig.hud.states.contains(notice))
    }

    @Test func noticesThatNeedAttentionAreNotHiddenBehindALaterSuccess() async {
        let runner = ChoiceRunner()
        runner.pendingChoice = VoiceCommandPendingChoice(
            id: 1, choice: VoiceCommandChoice(family: .navigation, target: "x", matches: []), request: "", origin: nil,
            rows: [], places: [], scripts: [])
        let rig = await rig("", voiceCommands: runner)
        defer { rig.cleanUp() }
        let uncertainA = HUDState.advisory(message: "May not have reached keyscribe: check its terminal")
        let notSentB = AgentDeliveryWiringTests.notSentNotice("keyscribe blue")
        let sentC = HUDState.commandDone(summary: "backend", detail: "Sent")

        rig.controller.showAgentNotice(.uncertain("keyscribe"))
        rig.controller.showAgentNotice(.notSent("keyscribe blue", reason: .connectorNotRunning()))
        rig.controller.showAgentNotice(.sent("backend"))
        runner.pendingChoice = nil

        await waitFor { rig.hud.states.contains(notSentB) }
        let shown = rig.hud.states.filter { [uncertainA, notSentB, sentC].contains($0) }
        #expect(shown == [uncertainA, notSentB])
    }

    @Test func aConversationWhoseConnectorIsNotConnectedSaysHowToReconnectIt() async {
        let rig = await rig("")
        defer { rig.cleanUp() }
        rig.controller.showAgentNotice(.notSent("pi task", reason: .connectorNotRunning(fix: AgentHub.reconnectStep(.pi))))
        let notice = HUDState.error(
            message: "pi task isn\u{2019}t connected to \(Branding.appName). Nothing sent. Run /reload in it, then try again.", action: nil, heard: nil)
        await waitFor { rig.hud.states.contains(notice) }
        #expect(rig.hud.states.contains(notice))
    }

    private static func notSentNotice(_ handle: String) -> HUDState {
        .error(message: "\(handle) isn\u{2019}t connected to \(Branding.appName). Nothing sent.", action: nil, heard: nil)
    }

    private func lastHistoryEntry(_ rig: Rig) async -> HistoryEntry? {
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return !rig.history.entries().isEmpty
        }
        return rig.history.entries().first
    }

    @Test func historyRecordsWhyATakeWasNotSent() async {
        let rig = await rig("Tell frontend to run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        let entry = await lastHistoryEntry(rig)
        #expect(entry?.failureReason == "No conversation named \u{201C}frontend\u{201D}. Nothing sent.")
    }

    @Test func aConversationDisconnectedWhileItsRewriteRunsOffersItsRowInAgentSettings() async {
        var mode = agentMode()
        mode.aiRewrite = .init(connection: "c", prompt: "Tidy it.")
        let llm = HangingLLM()
        let rig = await rig(
            "Tell keyscribe blue to run the tests.", modes: [mode],
            connection: Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k"), llm: llm)
        defer { rig.cleanUp() }
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await llm.started.wait()
        rig.hub.disconnect("claude:s2")
        llm.release.fire()
        await waitFor { !rig.controller.isBusy }
        #expect(rig.texts.isEmpty)
        #expect(rig.hud.states.contains {
            if case .error(let shown, .openAgents(_, ["claude:s2"])?, _, _) = $0 { shown.hasPrefix("keyscribe blue is disconnected.") } else { false }
        })
    }

    @Test func aConversationWithoutItsConnectorSaysSoRatherThanSuggestingAReload() async {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.transport.live = false
        rig.hub.refresh()
        await take(rig)
        let expected = "keyscribe isn\u{2019}t connected to \(Branding.appName). Nothing sent."
        #expect(rig.hud.states.contains {
            if case .error(expected, .openAgents(_, ["claude:s1"])?, HeardExcerpt(heard: "Run the tests."), _) = $0 { true } else { false }
        })
        #expect(await lastHistoryEntry(rig)?.failureReason == expected)
    }

    private func fact(_ entry: HistoryEntry?, _ label: String) -> String? {
        entry?.facts?.first { $0.label == label }?.value
    }

    @Test func historyRecordsAMessageWithWhereItWentAndHowThatWasChosen() async {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        let entry = await lastHistoryEntry(rig)
        #expect(entry?.summary == "Sent to keyscribe")
        #expect(entry?.result == "Run the tests.")
        #expect(fact(entry, "Command") == "Send message")
        #expect(fact(entry, "Conversation") == "keyscribe \u{00B7} claude \u{00B7} s1")
        #expect(fact(entry, "Chosen by") == "The conversation in front")
        #expect(fact(entry, "Delivery")?.hasPrefix("Handed off at ") == true)
        #expect(fact(entry, "Delivery")?.contains("; confirmed +") == true)
        #expect(entry?.steps == nil)
    }

    @Test func historyRecordsTheSpokenEditsInAMessageBesideWhereItWent() async {
        var mode = agentMode()
        mode.commands.liveEdits = true
        let rig = await rig("Run the tests insert new line then lint.", modes: [mode], focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        let entry = await lastHistoryEntry(rig)
        #expect(fact(entry, "Conversation") == "keyscribe \u{00B7} claude \u{00B7} s1")
        #expect(fact(entry, "Spoken edits") == "new line")
    }

    @Test func historyRecordsAnOpenAsAnOpenWithNothingSent() async {
        let rig = await rig("Open keyscribe blue.", focused: "claude:s1", focus: Focus(.pane(app: "Ghostty", multiplexer: "herdr", uncertain: false)))
        defer { rig.cleanUp() }
        await take(rig, readingTheFront: true)
        let entry = await lastHistoryEntry(rig)
        #expect(entry?.summary == "Brought Ghostty forward; keyscribe blue\u{2019}s herdr pane not selected")
        #expect(entry?.result == "")
        #expect(fact(entry, "Command") == "Open")
        #expect(fact(entry, "Conversation") == "keyscribe blue \u{00B7} claude \u{00B7} s2")
        #expect(fact(entry, "Conversation in front") == "keyscribe")
    }

    @Test func anOpenThatFindsNoConversationIsRecordedAsAnOpen() async {
        let focus = Focus()
        let rig = await rig("Open two.", focused: "claude:s1", focus: focus)
        defer { rig.cleanUp() }
        await take(rig)
        let entry = await lastHistoryEntry(rig)
        #expect(focus.sessions.isEmpty)
        #expect(entry?.summary == "No conversation named \u{201C}two\u{201D}")
        #expect(fact(entry, "Command") == "Open")
        #expect(fact(entry, "Spoken address") == "two")
        #expect(fact(entry, "Conversation") == "None resolved")
    }

    @Test(arguments: [
        ("Open frontend.", "No conversation named \u{201C}frontend\u{201D}", "No conversation named \u{201C}frontend\u{201D}"),
        ("Go to key scrub", "\u{201C}key scrub\u{201D} sounded like \u{201C}keyscribe\u{201D}", "\u{201C}key scrub\u{201D} sounded like \u{201C}keyscribe\u{201D}"),
        ("Go to session keyscribe review", "No conversation named \u{201C}keyscribe review\u{201D}. Try \u{201C}open keyscribe\u{201D}", "No conversation named \u{201C}keyscribe review\u{201D}"),
    ])
    func anOpenVerbWithAFewWordsNamingNothingIsHeldAndNeverSent(text: String, line: String, recorded: String) async {
        let focus = Focus()
        let rig = await rig(text, focused: "claude:s1", focus: focus)
        defer { rig.cleanUp() }
        await take(rig)
        let entry = await lastHistoryEntry(rig)
        #expect(rig.sent.isEmpty)
        #expect(focus.sessions.isEmpty)
        #expect(rig.hud.states.contains { if case .error(let message, _, _, _) = $0 { message == line } else { false } })
        #expect(entry?.summary == recorded)
    }

    @Test func anUnknownNameOffersOneRetryWithTheConversationItResemblesAndOpensItsSettings() async {
        let rig = await rig("Tell keyscribe green to run the tests.", focused: "claude:s2")
        defer { rig.cleanUp() }
        await take(rig)
        let entry = await lastHistoryEntry(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains {
            if case .error(let message, .openAgents?, _, _) = $0 {
                message == "No conversation named \u{201C}keyscribe green\u{201D}. Nothing sent. Try \u{201C}tell keyscribe, \u{2026}\u{201D}. Your words are kept for Paste last dictation."
            } else { false }
        })
        #expect(entry?.failureReason == "No conversation named \u{201C}keyscribe green\u{201D}. Nothing sent.")
    }

    @Test func aQueuedMessageUpdatesItsOwnEntryWhenItIsSentLater() async {
        let rig = await rig("Run the tests.", focused: "claude:s1", firstStatus: "busy")
        defer { rig.cleanUp() }
        await take(rig)
        let queued = await lastHistoryEntry(rig)
        #expect(queued?.summary == "Queued for keyscribe")
        #expect(rig.sent.isEmpty)

        rig.registry.firstStatus = "idle"
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: ""))
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return rig.history.entries().first?.summary == "Sent to keyscribe"
        }
        let entries = rig.history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.id == queued?.id)
        #expect(entries.first?.summary == "Sent to keyscribe")
        #expect(entries.first?.steps?.map(\.text) == ["Queued for keyscribe", "Sent to keyscribe"])
        #expect(entries.first?.facts?.filter { $0.label != "Delivery" } == queued?.facts)
        #expect(fact(entries.first, "Delivery")?.contains("; confirmed +") == true)
    }

    @Test func aQueuedMessageSentLaterReachesTheUsageChannelTheControllerWasGiven() async throws {
        let rig = await rig("Run the tests.", focused: "claude:s1", firstStatus: "busy")
        defer { rig.cleanUp() }
        let sink = UsageWiringTests.Collected()
        let usage = UsageChannel(sink: sink)
        rig.controller.attach(usage: usage)
        await take(rig)
        rig.registry.firstStatus = "idle"
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: ""))
        await waitFor { sink.events.withLock { $0.count } >= 2 }
        let take = try #require(sink.takes.first)
        #expect(take.agentDelivery == .queued)
        #expect(await sink.drained(through: usage) == [.take(take), .agentDelivery(take: take.id, .sent)])
    }

    @Test func aDeliveryLeftWaitingThatLaterSettlesKeepsTheEarlierStep() async {
        let rig = await rig("Run the tests.", focused: "claude:s1", receiptTimeout: .milliseconds(20))
        defer { rig.cleanUp() }
        rig.transport.confirms = false
        await take(rig)
        let waiting = await lastHistoryEntry(rig)
        #expect(waiting?.summary == "keyscribe hasn\u{2019}t confirmed it yet; still waiting")

        guard case .submit(let request, _, _, _, _, _, _, _) = rig.sent.first?.0 else { Issue.record("nothing handed off"); return }
        rig.hub.handle(.submitted(request: request, turn: ""))
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return rig.history.entries().first?.summary == "Sent to keyscribe"
        }
        let settled = rig.history.entries().first
        #expect(settled?.summary == "Sent to keyscribe")
        #expect(settled?.outcome == .inserted)
        #expect(settled?.failureReason == nil)
        #expect(settled?.steps?.map(\.text) == ["keyscribe hasn\u{2019}t confirmed it yet; still waiting", "Sent to keyscribe"])
    }

    private func gatedTake(_ rig: Rig) async -> AgentHubTests.Sleeps {
        let sleeps = AgentHubTests.Sleeps()
        rig.hub.handOffSleep = { await sleeps.sleep($0) }
        rig.transport.confirms = false
        let taking = Task { await take(rig) }
        await release(sleeps, .seconds(8))
        await taking.value
        return sleeps
    }

    private func release(_ sleeps: AgentHubTests.Sleeps, _ length: Duration) async {
        #expect(await waitFor { sleeps.pending.contains(length) })
        sleeps.release { $0 == length }
    }

    private func eventually(_ done: @MainActor () -> Bool) async {
        await waitFor { done() }
    }

    @Test func aHostThatNeverCollectsATakeShowsWaitingThenNothingSentWithItsWordsReadyToPasteWhenShown() async {
        let rig = await rig("Run the tests.", focused: "claude:s1", receiptTimeout: .seconds(8), handOffLimit: .seconds(60))
        defer { rig.cleanUp() }
        rig.transport.withdrawable = true
        let sleeps = await gatedTake(rig)
        #expect(rig.hud.states.contains(AgentOutput.receiptState(.waiting("keyscribe"), mode: "Agent", heard: "")))
        rig.controller.rememberResult("a dictation made since")
        await release(sleeps, .seconds(60))
        let notSent = AgentOutput.receiptState(.notSent("keyscribe", reason: .expired), mode: "Agent", heard: "", pastesLast: true)
        await eventually { rig.hud.states.contains(notSent) }
        #expect(rig.hud.states.last == notSent)
        #expect(notSent.offersPasteLast)
        #expect(rig.controller.lastResult == "Run the tests.")
        #expect(rig.sent.filter { if case .submit = $0.0 { true } else { false } }.count == 1)
    }

    @Test func theUnsentWordsAreReadyToPasteWithHistoryOff() async {
        let rig = await rig("Run the tests.", focused: "claude:s1", historyEnabled: false, receiptTimeout: .seconds(8), handOffLimit: .seconds(60))
        defer { rig.cleanUp() }
        rig.transport.withdrawable = true
        let sleeps = await gatedTake(rig)
        rig.controller.rememberResult("a dictation made since")
        await release(sleeps, .seconds(60))
        let notSent = AgentOutput.receiptState(.notSent("keyscribe", reason: .expired), mode: "Agent", heard: "", pastesLast: true)
        await eventually { rig.hud.states.contains(notSent) }
        #expect(rig.hud.states.last == notSent)
        #expect(rig.controller.lastResult == "Run the tests.")
    }

    @Test func aTakeConfirmedSentHoldsNoWordsAfterwards() async {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        guard case .submit(let request, _, _, _, _, _, _, _) = rig.sent.first?.0 else { Issue.record("nothing handed off"); return }
        rig.controller.rememberResult("a dictation made since")
        rig.controller.showAgentNotice(.notSent("keyscribe", reason: .expired), request: request)
        let unsent = AgentOutput.receiptState(.notSent("keyscribe", reason: .expired), mode: "Agent", heard: "", pastesLast: false)
        await eventually { rig.hud.states.contains(unsent) }
        #expect(rig.hud.states.last == unsent)
        #expect(rig.controller.lastResult == "a dictation made since")
    }

    @Test func aHostThatCollectedATakeAndNeverAnsweredEndsInDoubtNotNothingSent() async {
        let rig = await rig("Run the tests.", focused: "claude:s1", receiptTimeout: .seconds(8), handOffLimit: .seconds(60))
        defer { rig.cleanUp() }
        let sleeps = await gatedTake(rig)
        await release(sleeps, .seconds(60))
        let inDoubt = AgentOutput.receiptState(.uncertain("keyscribe"), mode: "Agent", heard: "")
        await eventually { rig.hud.states.contains(inDoubt) }
        #expect(rig.hud.states.last == inDoubt)
        #expect(!rig.hud.states.contains { if case .error = $0 { true } else { false } })
        await eventually {
            rig.controller.waitForHistoryWrites()
            return rig.history.entries().first?.summary == "May not have reached keyscribe: check its terminal"
        }
        #expect(rig.history.entries().first?.steps?.map(\.text) == [
            "keyscribe hasn\u{2019}t confirmed it yet; still waiting", "May not have reached keyscribe: check its terminal",
        ])
    }

    @Test func aReceiptForADeliveryTheHubForgotNoLongerChangesItsEntry() async {
        let rig = await rig("Run the tests.", focused: "claude:s1", receiptTimeout: .milliseconds(20))
        defer { rig.cleanUp() }
        rig.transport.confirms = false
        await take(rig)
        guard case .submit(let request, _, _, _, _, _, _, _) = rig.sent.first?.0 else { Issue.record("nothing handed off"); return }
        rig.controller.forgetAgentReceipt(request: request)
        rig.controller.showAgentNotice(.sent("keyscribe"), request: request)
        await waitFor(within: .milliseconds(50)) { false }
        rig.controller.waitForHistoryWrites()
        let entry = rig.history.entries().first
        #expect(entry?.summary == "keyscribe hasn\u{2019}t confirmed it yet; still waiting")
        #expect(entry?.steps == nil)
    }

    private func steeredTake(
        inFront: String? = "claude:s1", features: [String] = ["readiness", "steer"]
    ) async -> (rig: Rig, request: String)? {
        let said = inFront == "claude:s1" ? "Run the tests." : "Tell keyscribe, run the tests."
        let rig = await rig(said, focused: "claude:s1", firstStatus: "busy", glance: Front(inFront))
        rig.hub.handle(.hello(.init(protocolVersion: 1, agent: "claude", agentVersion: "", instance: "i1", session: "claude:s1", pid: 10,
                                    features: features, idle: false, gap: false)))
        await take(rig)
        let sent = await lastHistoryEntry(rig)
        #expect(sent?.summary == "Sent to keyscribe")
        guard case .submit(let request, _, _, _, _, _, _, _) = rig.sent.first?.0 else {
            Issue.record("nothing handed off")
            rig.cleanUp()
            return nil
        }
        return (rig, request)
    }

    @Test func aSteeredTakeTheConversationLaterTurnsAwayNoLongerReadsAsSentInHistory() async {
        guard let (rig, request) = await steeredTake() else { return }
        defer { rig.cleanUp() }
        let kept = "Not sent to keyscribe: its prompt box already has text. Send or clear that text there, then say this again"

        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "aborted", answer: ""))
        rig.hub.handle(.refused(request: request, reason: "draft"))
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return rig.history.entries().first?.summary != "Sent to keyscribe"
        }
        let entry = rig.history.entries().first
        #expect(entry?.summary == kept)
        #expect(entry?.steps?.map(\.text) == ["Sent to keyscribe", kept])
    }

    private func leftInBoxAfterEsc(inFront: String?) async -> Rig? {
        guard let (rig, request) = await steeredTake(inFront: inFront, features: ["readiness", "steer", "fill"]) else { return nil }
        rig.returns.typedBy = "claude:s1"
        rig.controller.promptBoxConfirmation = .milliseconds(200)
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "aborted", answer: ""))
        rig.hub.handle(.refused(request: request, reason: "filled"))
        return rig
    }

    private func settled(_ rig: Rig, until done: (HistoryEntry?) -> Bool) async -> HistoryEntry? {
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return done(rig.history.entries().first)
        }
        return rig.history.entries().first
    }

    @Test func aSteeredTakeLeftInThePromptBoxAfterEscIsSentWithReturnWhenItsConversationIsInFront() async {
        guard let rig = await leftInBoxAfterEsc(inFront: "claude:s1") else { return }
        defer { rig.cleanUp() }
        await waitFor { !rig.returns.pressed.isEmpty }
        await waitFor(within: .milliseconds(50)) { false }
        rig.controller.waitForHistoryWrites()
        #expect(rig.returns.pressed == [.return])
        #expect(rig.history.entries().first?.summary == "Sent to keyscribe")
        #expect(rig.history.entries().first?.steps == nil)
    }

    @Test func twoSteeredTakesLeftInOnePromptBoxAfterEscAreSentWithOneReturnAndBothStaySent() async {
        guard let (rig, first) = await steeredTake(features: ["readiness", "steer", "fill"]) else { return }
        defer { rig.cleanUp() }
        await take(rig)
        guard case .submit(let second, _, _, _, _, _, _, _) = rig.sent.last?.0, second != first else {
            Issue.record("the second take was not handed off")
            return
        }
        rig.returns.typedBy = "claude:s1"
        rig.controller.promptBoxConfirmation = .milliseconds(200)
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "aborted", answer: ""))
        rig.hub.handle(.refused(request: first, reason: "filled"))
        rig.hub.handle(.refused(request: second, reason: "filled"))
        await waitFor { !rig.returns.pressed.isEmpty }
        await waitFor(within: .milliseconds(100)) { false }
        rig.controller.waitForHistoryWrites()
        #expect(rig.returns.pressed == [.return])
        #expect(rig.history.entries().prefix(2).map(\.summary) == ["Sent to keyscribe", "Sent to keyscribe"])
    }

    @Test func aSteeredTakeLeftInThePromptBoxAfterEscWaitsThereWhenItsConversationIsNotInFront() async {
        guard let rig = await leftInBoxAfterEsc(inFront: "claude:s2") else { return }
        defer { rig.cleanUp() }
        let entry = await settled(rig) { $0?.summary != "Sent to keyscribe" }
        #expect(rig.returns.pressed.isEmpty)
        #expect(entry?.summary?.contains("Press Return there to send it") == true)
    }

    @Test func aSteerInThePromptBoxWaitsForAScriptedTakeDryRunToEnd() async throws {
        let (rig, request) = try #require(await steeredTake(features: ["readiness", "steer", "fill"]))
        defer { rig.cleanUp() }
        rig.controller.clearPassiveHUD()
        try #require(rig.controller.isQuiescentForScriptedDryRun)
        let dryRun = try #require(rig.controller.pressForScriptedTake(modeId: Mode.agentModeId, dryRun: true))
        try #require(await waitFor { rig.controller.scriptedTakeState(dryRun) == .recording })
        rig.returns.typedBy = "claude:s1"
        var dispatch: Task<Void, Never>?
        rig.hub.onLeftInPromptBox = { request, conversation, handle in
            dispatch = Task { await rig.controller.sendLeftInPromptBox(request: request, conversation: conversation, handle: handle) }
        }
        defer { rig.hub.onLeftInPromptBox = nil }
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "aborted", answer: ""))
        rig.hub.handle(.refused(request: request, reason: "filled"))
        let callback = try #require(dispatch)
        await callback.value
        #expect(rig.hub.isLeftInPromptBox(request, in: "claude:s1"))
        #expect(rig.returns.pressed.isEmpty)

        rig.controller.releaseForScriptedTake(dryRun)
        await rig.controller.finishScriptedTake(dryRun)
        #expect(await waitFor { !rig.hub.isLeftInPromptBox(request, in: "claude:s1") })
        #expect(rig.returns.pressed == [.return])
        rig.controller.waitForHistoryWrites()
        #expect(rig.history.entries().first?.summary == "Sent to keyscribe")
        #expect(rig.history.entries().first?.steps == nil)
    }

    @Test func aSteeredTakeLeftInThePromptBoxAfterEscIsNeverSentWithReturnWhileARecordingIsOpen() async {
        guard let (rig, request) = await steeredTake(features: ["readiness", "steer", "fill"]) else { return }
        defer { rig.cleanUp() }
        rig.returns.typedBy = "claude:s1"
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "aborted", answer: ""))
        rig.hub.handle(.refused(request: request, reason: "filled"))
        let entry = await settled(rig) { $0?.summary != "Sent to keyscribe" }
        rig.controller.cancel()
        #expect(rig.returns.pressed.isEmpty)
        #expect(entry?.summary?.contains("Press Return there to send it") == true)
    }

    @Test func aSteeredTakeWhoseReplyIsFollowedAfterItsEntryWasWrittenSaysSoInHistory() async {
        guard let (rig, _) = await steeredTake() else { return }
        defer { rig.cleanUp() }

        rig.hub.handle(.absorbed(session: "claude:s1", turn: "t1", prompt: AgentPromptDigest.of("Run the tests.")))
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return fact(rig.history.entries().first, "Delivery")?.contains("its reply is followed") == true
        }
        #expect(fact(rig.history.entries().first, "Delivery")?.contains("its reply is followed") == true)
    }

    @Test func aSteeredTakeTheTurnReadIsNoLongerTrackedForALateOutcome() async {
        guard let (rig, request) = await steeredTake() else { return }
        defer { rig.cleanUp() }

        rig.hub.handle(.absorbed(session: "claude:s1", turn: "t1", prompt: AgentPromptDigest.of("Run the tests.")))
        rig.hub.handle(.refused(request: request, reason: "draft"))
        rig.controller.showAgentNotice(.kept("keyscribe", reason: .composing), request: request)
        await waitFor(within: .milliseconds(50)) { false }
        rig.controller.waitForHistoryWrites()
        let entry = rig.history.entries().first
        #expect(entry?.summary == "Sent to keyscribe")
        #expect(entry?.steps == nil)
    }

    @Test func withHistoryOffALateReceiptStillShowsAndWritesNothing() async {
        let rig = await rig("Run the tests.", focused: "claude:s1", firstStatus: "busy", historyEnabled: false)
        defer { rig.cleanUp() }
        await take(rig)
        rig.registry.firstStatus = "idle"
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: ""))
        let sent = HUDState.commandDone(summary: "keyscribe", detail: "Sent")
        await waitFor { rig.hud.states.contains(sent) }
        #expect(rig.hud.states.contains(sent))
        rig.controller.waitForHistoryWrites()
        #expect(rig.history.entries().isEmpty)
    }

    @Test func aConfirmationRightBehindAnUncertainReceiptStillReachesHistory() async {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.transport.uncertainThenConfirmed = true
        await take(rig)
        rig.controller.waitForHistoryWrites()
        let entry = await lastHistoryEntry(rig)
        #expect(entry?.summary == "Sent to keyscribe")
        #expect(entry?.outcome == .inserted)
        #expect(entry?.steps?.map(\.text) == ["May not have reached keyscribe: check its terminal", "Sent to keyscribe"])
        #expect(fact(entry, "Delivery")?.contains("; confirmed +") == true)
        #expect(fact(entry, "Delivery")?.contains("not confirmed by +") == true)
    }

    @Test func aMessageWhoseServiceHasNoRewriteModelIsSentToTheAgentAsSaid() async {
        var mode = agentMode()
        mode.aiRewrite = .init(connection: "c", prompt: "Tidy it.")
        let llm = HangingLLM()
        let rig = await rig(
            "Run the tests.", modes: [mode], focused: "claude:s1",
            connection: Connection(id: "c", name: "C", provider: .openai, model: "", keyRef: "k"), llm: llm)
        defer { rig.cleanUp() }
        llm.release.fire()
        await take(rig)
        let entry = await lastHistoryEntry(rig)
        #expect(!llm.started.hasFired)
        #expect(rig.texts == ["Run the tests."])
        #expect(entry?.outcome == .localFallback)
        #expect(entry?.cloudInvolved == false)
        #expect(entry?.fallbackReason == "This AI service has no rewrite model, so your local version was kept.")
    }

    @Test func aQueuedMessageWhoseRewriteFellBackKeepsTheFallbackOnceSent() async {
        var mode = agentMode()
        mode.aiRewrite = .init(connection: "c", prompt: "Tidy it.")
        let rig = await rig(
            "Run the tests.", modes: [mode], focused: "claude:s1",
            connection: Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k"), llm: FailingLLM(),
            firstStatus: "busy")
        defer { rig.cleanUp() }
        let sink = UsageWiringTests.Collected()
        let usage = UsageChannel(sink: sink)
        rig.controller.attach(usage: usage)
        await take(rig)
        let queued = await lastHistoryEntry(rig)
        #expect(queued?.summary == "Queued for keyscribe")
        #expect(queued?.outcome == .localFallback)
        #expect(rig.controller.lastRecord?.outcome == .localFallback)
        #expect(rig.controller.lastRecord?.fallbackReason == queued?.fallbackReason)
        #expect(queued?.cloudInvolved == true)
        #expect(rig.controller.hud.lastPresented == .commandDone(summary: "keyscribe", detail: "Queued. Sends when it finishes"))
        _ = await sink.drained(through: usage)
        #expect(sink.takes.map(\.outcome) == [.localFallback])
        #expect(sink.takes.first?.rewrite?.result == .fellBack)
        #expect(queued?.rewriteSkippedMs == nil)
        let reason = try? #require(queued?.fallbackReason)
        #expect(queued.map(offersRewriteComparison) == true)

        rig.registry.firstStatus = "idle"
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: ""))
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return rig.history.entries().first?.summary == "Sent to keyscribe"
        }
        let sent = rig.history.entries().first
        #expect(sent?.summary == "Sent to keyscribe")
        #expect(sent?.outcome == .localFallback)
        #expect(sent?.fallbackReason == reason)
    }

    @Test func everyPendingMessageUpdatesItsEntryWhenItIsSent() async {
        let rig = await rig("Run the tests.", focused: "claude:s1", firstStatus: "busy")
        defer { rig.cleanUp() }
        let count = 25
        for _ in 0..<count { await take(rig) }
        rig.registry.firstStatus = "idle"
        for _ in 0..<count {
            let delivered = rig.texts.count
            rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: ""))
            await waitFor { rig.texts.count > delivered || rig.texts.count == count }
        }
        let sentCount = { rig.history.entries().filter { $0.summary == "Sent to keyscribe" }.count }
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return sentCount() >= count
        }
        #expect(rig.texts.count == count)
        #expect(sentCount() == count)
    }

    @Test func turningTheBridgeOffStopsUpdatingPendingEntries() async {
        let rig = await rig("Run the tests.", focused: "claude:s1", receiptTimeout: .milliseconds(20))
        defer { rig.cleanUp() }
        rig.transport.confirms = false
        await take(rig)
        let uncertain = await lastHistoryEntry(rig)
        guard case .submit(let request, _, _, _, _, _, _, _) = rig.sent.first?.0 else { Issue.record("nothing handed off"); return }

        rig.controller.agents = nil
        rig.controller.showAgentNotice(.sent("keyscribe"), request: request)
        await waitFor(within: .milliseconds(50)) { false }
        rig.controller.waitForHistoryWrites()
        #expect(rig.history.entries().first == uncertain)
    }

    @Test func aSkippedRewriteStaysSkippedAfterAQueuedMessageIsSent() async {
        var mode = agentMode()
        mode.aiRewrite = .init(connection: "c", prompt: "Tidy it.")
        let llm = HangingLLM()
        let rig = await rig(
            "Run the tests.", modes: [mode], focused: "claude:s1",
            connection: Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k"), llm: llm,
            firstStatus: "busy")
        defer { rig.cleanUp() }
        let sink = UsageWiringTests.Collected()
        let usage = UsageChannel(sink: sink)
        rig.controller.attach(usage: usage)
        rig.controller.setNextModeOverride(id: Mode.agentModeId)
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await llm.started.wait()
        rig.controller.insertLocalTranscriptNow()
        llm.release.fire()
        await waitFor { !rig.controller.isBusy }
        let queued = await lastHistoryEntry(rig)
        #expect(queued?.summary == "Queued for keyscribe")
        #expect(queued?.outcome == .localFallback)
        #expect(rig.controller.lastRecord?.outcome == .localFallback)
        #expect(rig.controller.lastRecord?.fallbackReason == "skipped by the user")
        #expect(queued?.cloudInvolved == true)
        #expect(rig.controller.hud.lastPresented == .commandDone(summary: "keyscribe", detail: "Queued. Sends when it finishes"))
        _ = await sink.drained(through: usage)
        #expect(sink.takes.map(\.outcome) == [.localFallback])
        #expect(sink.takes.first?.rewrite?.result == .skipped)
        #expect(queued?.rewriteSkippedMs != nil)
        #expect(queued?.fallbackReason == nil)

        rig.registry.firstStatus = "idle"
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: ""))
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return rig.history.entries().first?.summary == "Sent to keyscribe"
        }
        let sent = rig.history.entries().first
        #expect(sent?.summary == "Sent to keyscribe")
        #expect(sent?.outcome == .localFallback)
        #expect(sent?.rewriteSkippedMs == queued?.rewriteSkippedMs)
    }

    @Test func aRefusalAfterAFallenBackRewriteKeepsBothExplanations() async {
        var mode = agentMode()
        mode.aiRewrite = .init(connection: "c", prompt: "Tidy it.")
        let rig = await rig(
            "Run the tests.", modes: [mode], focused: "claude:s1",
            connection: Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k"), llm: FailingLLM(),
            firstStatus: "busy")
        defer { rig.cleanUp() }
        rig.transport.confirms = false
        await take(rig)
        let queued = await lastHistoryEntry(rig)
        let reason = try? #require(queued?.fallbackReason)

        rig.registry.firstStatus = "idle"
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: ""))
        await rig.hub.rescan()
        guard case .submit(let request, _, _, _, _, _, _, _) = rig.sent.first?.0 else { Issue.record("nothing handed off"); return }
        rig.hub.handle(.refused(request: request, reason: "busy elsewhere"))
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return rig.history.entries().first?.outcome == .failed
        }
        let refused = rig.history.entries().first
        #expect(refused?.outcome == .failed)
        #expect(refused?.failureReason == "keyscribe refused the message. Nothing sent.")
        #expect(refused.flatMap(whyLocalWasKept) == reason)
    }

    @Test func anUnknownNameSaysNothingAboutARunningAgentItDoesNotMatch() async {
        let pi = AgentCandidate(agent: "pi", pid: 40, startedAt: 1, cwd: "/src/reviews", setup: "/Users/me/.pi/agent")
        let rig = await rig("Tell zebra, what is next?", focused: "claude:s1", unconnected: [pi])
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        guard case .error(let message, _, _, _) = rig.hud.states.last else { Issue.record("no error"); return }
        #expect(message.hasPrefix("No conversation named \u{201C}zebra\u{201D}. Nothing sent."))
        #expect(!message.contains("not connected"))
        #expect(!message.contains("reviews"))
        let entry = await lastHistoryEntry(rig)
        #expect(entry?.failureReason?.contains("not connected") == false)
    }

    @Test func aNameMatchingTheFolderOfASessionThatIsNotConnectedNamesOnlyIt() async {
        let pi = AgentCandidate(agent: "pi", pid: 40, startedAt: 1, cwd: "/src/reviews", setup: "/Users/me/.pi/agent")
        let other = AgentCandidate(agent: "pi", pid: 41, startedAt: 1, cwd: "/src/api", setup: "/Users/me/.pi/agent")
        let rig = await rig("Tell review, what is next?", focused: "claude:s1", unconnected: [pi, other])
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        guard case .error(let message, let action, _, _) = rig.hud.states.last else { Issue.record("no error"); return }
        #expect(message == "Pi in reviews isn\u{2019}t connected yet. Nothing sent. Your words are kept for Paste last dictation.")
        #expect(action == .openAgents(Mode.agentModeId, reveal: [pi.rowId]))
    }

    @Test func aNameMatchingTheFolderOfSeveralSessionsThatAreNotConnectedNamesEachOfThem() async {
        let pi = AgentCandidate(agent: "pi", pid: 40, startedAt: 1, cwd: "/src/reviews", setup: "/Users/me/.pi/agent")
        let other = AgentCandidate(agent: "pi", pid: 41, startedAt: 2, cwd: "/work/reviews", setup: "/Users/me/.pi/agent")
        let unrelated = AgentCandidate(agent: "pi", pid: 42, startedAt: 3, cwd: "/src/api", setup: "/Users/me/.pi/agent")
        let rig = await rig("Tell reviews, what is next?", focused: "claude:s1", unconnected: [pi, other, unrelated])
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        guard case .error(let message, let action, _, _) = rig.hud.states.last else { Issue.record("no error"); return }
        #expect(message == "2 Pi conversations in reviews aren\u{2019}t connected yet. Nothing sent. Your words are kept for Paste last dictation.")
        #expect(action == .openAgents(Mode.agentModeId, reveal: [pi.rowId, other.rowId]))
    }

    @Test(arguments: [
        (["Pi"], "Pi in reviews isn\u{2019}t connected yet. Nothing sent."),
        (["Pi", "Claude Code"], "Claude Code in reviews and Pi in reviews aren\u{2019}t connected yet. Nothing sent."),
        (["Pi", "Pi", "Claude Code"], "Claude Code in reviews and 2 Pi conversations in reviews aren\u{2019}t connected yet. Nothing sent."),
    ])
    func theUnconnectedLineNamesEachMatchOnce(agents: [String], line: String) {
        let meant = agents.enumerated().map { index, agent in
            AgentHub.Unconnected(agent: agent, folder: "reviews", row: "\(index)")
        }.sorted { $0.name < $1.name }
        #expect(DictationController.unconnectedLine(meant) == line)
    }

    @Test func aMissingSessionNumberSaysNothingAboutSessionsThatAreNotConnected() async {
        let pi = AgentCandidate(agent: "pi", pid: 40, startedAt: 1, cwd: "/src/reviews", setup: "/Users/me/.pi/agent")
        let rig = await rig("Tell session 7, run the tests.", focused: "claude:s1", unconnected: [pi])
        defer { rig.cleanUp() }
        await take(rig)
        guard case .error(let message, _, _, _) = rig.hud.states.last else { Issue.record("no error"); return }
        #expect(!message.contains("not connected"))
    }

    @Test func aNameThatIsFoundSaysNothingAboutSessionsThatAreNotConnected() async {
        let pi = AgentCandidate(agent: "pi", pid: 40, startedAt: 1, cwd: "/src/reviews", setup: "/Users/me/.pi/agent")
        let rig = await rig("Tell keyscribe blue, run the tests.", focused: "claude:s1", unconnected: [pi])
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.map(\.1) == ["claude:s2"])
    }

    @Test func aRefusalAfterQueuingIsSpokenOnceAndKeepsTheMessageInHistory() async {
        let rig = await rig("Run the tests.", focused: "claude:s1", firstStatus: "busy")
        defer { rig.cleanUp() }
        let (output, speaker) = speaking(rig)
        rig.transport.confirms = false
        await take(rig)
        #expect(speaker.spoken.isEmpty)
        rig.registry.firstStatus = "idle"
        rig.hub.handle(.turnComplete(session: "claude:s1", reason: "answer", answer: ""))
        await rig.hub.rescan()
        guard case .submit(let request, _, _, _, _, _, _, _) = rig.sent.first?.0 else { Issue.record("nothing handed off"); return }
        rig.hub.handle(.refused(request: request, reason: "draft"))
        let line = "Not sent to keyscribe: its prompt box already has text. Send or clear that text there, then say this again"
        await waitFor {
            rig.controller.waitForHistoryWrites()
            return rig.history.entries().first?.steps?.last?.text == line
        }
        #expect(speaker.spoken == ["keyscribe didn\u{2019}t take that: its prompt box has text"])
        let entry = rig.history.entries().first
        #expect(entry?.steps?.map(\.text) == ["Queued for keyscribe", line])
        #expect(entry?.result == "Run the tests.")
        withExtendedLifetime(output) {}
    }

    @Test(arguments: [
        (AgentReceipt.kept("docs", reason: .composing), "docs didn\u{2019}t take that: its prompt box has text" as String?),
        (.kept("docs", reason: .typedSince), "docs didn\u{2019}t take that: you sent it a message since"),
        (.kept("docs", reason: .interrupted), "docs didn\u{2019}t take that: its last turn was stopped"),
        (.kept("docs", reason: .dialog), "docs didn\u{2019}t take that: it has a dialog open"),
        (.kept("docs", reason: .connectionGap), "docs didn\u{2019}t take that: it lost its connection"),
        (.kept("docs", reason: .inPromptBox(.afterStop)), "docs has your message in its prompt box. Press Return there to send it."),
        (.kept("docs", reason: .inPromptBox(.awaitingReturn)), "docs has your message in its prompt box. Press Return there to send it."),
        (.kept("docs", reason: .inPromptBox(.besideText)), "docs has your message in its prompt box. Press Return there to send it."),
        (.notSent("docs", reason: .conversationEnded), "docs didn\u{2019}t take that: it has ended"),
        (.notSent("docs", reason: .connectorNotRunning()), "docs didn\u{2019}t take that: it isn\u{2019}t connected"),
        (.notSent("docs", reason: .conversationChanged), "docs didn\u{2019}t take that: it switched conversations"),
        (.notSent("docs", reason: .stopped), "docs didn\u{2019}t take that: after a stopped turn it takes only typed messages"),
        (.notSent("docs", reason: .expired), "docs didn\u{2019}t take that: it timed out"),
        (.notSent("docs", reason: .refused("x")), "docs didn\u{2019}t take that: it wouldn\u{2019}t accept it"),
        (.notSent("docs", reason: .disconnected), "docs didn\u{2019}t take that: it\u{2019}s disconnected"),
        (.notSent(nil, reason: .conversationEnded), "Your message wasn\u{2019}t sent: the conversation has ended"),
        (.notSent(nil, reason: .refused("x")), "Your message wasn\u{2019}t sent: the conversation wouldn\u{2019}t accept it"),
        (.sent("docs"), nil),
        (.queued("docs"), nil),
        (.uncertain("docs"), nil),
    ])
    func eachReceiptHasItsSpokenLine(receipt: AgentReceipt, line: String?) {
        #expect(AgentOutput.spokenRefusal(receipt) == line)
    }

    @Test func aDeliveredMessageIsNotSpoken() async {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        let (output, speaker) = speaking(rig)
        await take(rig)
        #expect(rig.hud.states.contains(.commandDone(summary: "keyscribe", detail: "Sent")))
        #expect(speaker.spoken.isEmpty)
        withExtendedLifetime(output) {}
    }

    @Test func aRefusalAtOnceIsSpokenExactlyOnce() async {
        let rig = await rig("Run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        let (output, speaker) = speaking(rig)
        rig.transport.refusal = "draft"
        await take(rig)
        await waitFor { !speaker.spoken.isEmpty }
        await waitFor(within: .milliseconds(100)) { false }
        rig.controller.waitForHistoryWrites()
        #expect(speaker.spoken == ["keyscribe didn\u{2019}t take that: its prompt box has text"])
        withExtendedLifetime(output) {}
    }

    @Test(arguments: [
        (AgentReceipt.KeptReason.composing, "Not sent to docs: its prompt box already has text. Send or clear that text there, then say this again"),
        (.typedSince, "Not sent to docs: you sent it a message since"),
        (.connectionGap, "Not sent to docs: it lost its connection to \(Branding.appName) while this waited"),
    ])
    func aKeptTakeSaysWhyWithoutPromisingToSendLater(reason: AgentReceipt.KeptReason, message: String) {
        #expect(AgentOutput.receiptState(.kept("docs", reason: reason), mode: "Agent", heard: "") == .advisory(message: message))
    }

    @Test func aSentOrQueuedTakeSaysWhatTheClipboardAdded() {
        let image = AgentOutput.ClipboardNote(images: 1, files: 0, attached: true)
        #expect(AgentOutput.receiptState(.sent("docs"), mode: "Agent", heard: "", clipboard: image)
            == .commandDone(summary: "docs", detail: "Sent with 1 image"))
        #expect(AgentOutput.receiptState(.queued("docs", waitingOn: .working), mode: "Agent", heard: "", clipboard: image)
            == .commandDone(summary: "docs", detail: "Queued with 1 image. Sends when it finishes"))
        let paths = AgentOutput.ClipboardNote(images: 2, files: 1, attached: false)
        #expect(AgentOutput.receiptState(.sent("docs"), mode: "Agent", heard: "", clipboard: paths)
            == .commandDone(summary: "docs", detail: "Sent with the paths to 2 images and 1 file"))
        let pdf = AgentOutput.ClipboardNote(images: 0, files: 1, attached: true)
        #expect(AgentOutput.receiptState(.sent("docs"), mode: "Agent", heard: "", clipboard: pdf)
            == .commandDone(summary: "docs", detail: "Sent with the path to 1 file"))
        #expect(AgentOutput.receiptState(.queued("docs", waitingOn: .working), mode: "Agent", heard: "", clipboard: .init(missed: true))
            == .commandDone(summary: "docs", detail: "Queued. Sends when it finishes. The clipboard had nothing to insert, so \u{201C}insert clipboard contents\u{201D} went as words"))
    }

    @Test(arguments: [
        (AgentDeliveryDecision.QueueReason.working, "Sends when it finishes"),
        (.approval, "Waiting for approval. Say \u{201C}open docs\u{201D} to respond; this message stays queued"),
        (.question, "Waiting for an answer. Say \u{201C}open docs\u{201D} to respond; this message stays queued"),
        (.userDialog, "Dialog open. Say \u{201C}open docs\u{201D} to respond; this message stays queued"),
    ])
    func aQueuedTakeSaysWhatTheConversationIsWaitingOn(reason: AgentDeliveryDecision.QueueReason, detail: String) {
        #expect(AgentOutput.receiptState(.queued("docs", waitingOn: reason), mode: "Agent", heard: "")
            == .commandDone(summary: "docs", detail: "Queued. " + detail))
    }

    @Test func aQueuedTakeForAConversationThatCannotBeOpenedNeverOffersOpen() {
        #expect(AgentOutput.receiptState(.queued("docs", waitingOn: .question), mode: "Agent", heard: "", opens: false)
            == .commandDone(summary: "docs", detail: "Queued. Waiting for an answer. Respond there; this message stays queued"))
    }

    @Test func aMessageToAConversationWaitingForApprovalQueuesAndSaysWhy() async {
        let rig = await rig("Run the tests.", focused: "claude:s1", firstStatus: "waiting", firstWaitingFor: "permission prompt")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.texts.isEmpty)
        #expect(rig.hud.states.contains(AgentOutput.receiptState(.queued("keyscribe", waitingOn: .approval), mode: "Agent", heard: "")))
    }

    private final class Speaker: SpeechSynthesizing {
        var onStarted: (() -> Void)?
        var onFinished: (() -> Void)?
        var isSpeaking = false
        var spoken: [String] = []
        func speak(_ line: SpokenLine, voice: String?) { spoken.append(line.text) }
        func stop() {}
    }

    private final class DescribingLLM: LLMClient, @unchecked Sendable {
        var during: @Sendable () async -> Void = {}
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            await during()
            return "Asks whether to allow pushing to main."
        }
    }

    private static let service = Connection(id: "omlx", name: "Local", provider: .openaiCompatible, model: "qwen", keyRef: "k")

    private func speaking(
        _ rig: Rig, llm: any LLMClient = HTTPLLMClient(), connection: String = "", enabled: @escaping () -> Bool = { true }
    ) -> (SpokenResultOutput, Speaker) {
        let speaker = Speaker()
        let output = SpokenResultOutput(
            client: llm, permits: { _ in true }, speech: speaker, silencer: SpeechSilencer(),
            settings: { SpokenResultSettings(enabled: enabled(), connection: connection) },
            connection: { $0 == Self.service.id ? Self.service : nil })
        rig.controller.spokenUpdates = output
        return (output, speaker)
    }

    private func showsAnswer(_ rig: Rig, _ line: String) -> Bool {
        rig.hud.states.contains(.advisory(message: line))
    }

    @Test func checkingOnANamedConversationAnswersAndSendsNothing() async {
        let rig = await rig("Okay, check on keyscribe blue.", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        let entry = await lastHistoryEntry(rig)
        #expect(rig.sent.isEmpty)
        #expect(showsAnswer(rig, "Status for keyscribe blue: idle. No pending input request is reported."))
        #expect(entry?.outcome == .inserted)
        #expect(entry?.summary == "Checked keyscribe blue")
        #expect(fact(entry, "Command") == "Check status")
        #expect(fact(entry, "Conversation")?.hasPrefix("keyscribe blue") == true)
        #expect(!(entry?.facts ?? []).contains { $0.value.contains("idle") })
    }

    @Test func checkingOnTheNamedConversationReportsTheApproval() async {
        let rig = await rig(
            "Please check on keyscribe", focused: "claude:s2", firstStatus: "waiting", firstWaitingFor: "permission prompt")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(showsAnswer(rig, "Status for keyscribe: waiting for approval. Say \u{201C}open keyscribe\u{201D} to see it."))
    }

    @Test func thePendingQuestionIsReadAsAsked() async {
        let rig = await rig("Check on keyscribe.", focused: "claude:s1", firstStatus: "waiting", firstWaitingFor: "custom")
        defer { rig.cleanUp() }
        rig.hub.handle(.waiting(session: "claude:s1", prompt: AgentPrompt(kind: "select", title: "Keep the schema or add a migration?")))
        let (output, speaker) = speaking(rig)
        await take(rig)
        #expect(showsAnswer(rig, "Status for keyscribe: waiting for your answer to \u{201C}Keep the schema or add a migration?\u{201D} Say \u{201C}open keyscribe\u{201D} to see it."))
        #expect(speaker.spoken == ["Status for keyscribe: waiting for your answer to \u{201C}Keep the schema or add a migration?\u{201D}"])
        withExtendedLifetime(output) {}
    }

    @Test func aPromptWithoutAQuestionIsDescribedThroughTheChosenService() async {
        let rig = await rig("Check on keyscribe.", focused: "claude:s1", firstStatus: "waiting", firstWaitingFor: "custom")
        defer { rig.cleanUp() }
        rig.hub.handle(.waiting(session: "claude:s1", prompt: AgentPrompt(kind: "confirm", tool: "bash", detail: "git push origin main")))
        let (output, _) = speaking(rig, llm: DescribingLLM(), connection: Self.service.id)
        await take(rig)
        #expect(showsAnswer(rig, "Status for keyscribe: Asks whether to allow pushing to main. Say \u{201C}open keyscribe\u{201D} to see it."))
        withExtendedLifetime(output) {}
    }

    @Test func aDescriptionOfAPromptThatWasReplacedMeanwhileIsNeverShown() async {
        let rig = await rig("Check on keyscribe.", focused: "claude:s1", firstStatus: "waiting", firstWaitingFor: "custom")
        defer { rig.cleanUp() }
        rig.hub.handle(.waiting(session: "claude:s1", prompt: AgentPrompt(kind: "confirm", tool: "bash", detail: "git push origin main")))
        let llm = DescribingLLM()
        let hub = rig.hub
        llm.during = { await MainActor.run { hub.handle(.waiting(session: "claude:s1", prompt: AgentPrompt(kind: "confirm", tool: "bash", detail: "rm -rf build"))) } }
        let (output, _) = speaking(rig, llm: llm, connection: Self.service.id)
        await take(rig)
        #expect(showsAnswer(rig, "Status for keyscribe: waiting for approval. Say \u{201C}open keyscribe\u{201D} to see it."))
        #expect(!rig.hud.states.contains { $0.primaryText?.contains("pushing") == true })
        withExtendedLifetime(output) {}
    }

    @Test func checkingOnThisConversationChecksTheConversationInFront() async {
        let rig = await rig("Check on this conversation.", focused: "claude:s1", firstStatus: "busy")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(showsAnswer(rig, "Status for keyscribe: working. No pending input request is reported."))
        #expect(fact(await lastHistoryEntry(rig), "Chosen by") == "The conversation in front")
    }

    @Test func checkingOnThisConversationWithNoConversationInFrontAsksForAName() async {
        let rig = await rig("Check on this conversation.")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains {
            if case .error("No conversation focused. Nothing sent. Say \u{201C}check on\u{201D} and a conversation\u{2019}s name.", _, _, _) = $0 { true } else { false }
        })
    }

    @Test func checkingOnThisConversationWithoutAWayToSeeInputSaysWhy() async {
        let rig = await rig("Check on this conversation.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.controller.inputAfter = { _ in nil }
        await take(rig, readingTheFront: true)
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains {
            if case .error(AgentTake.unconfirmedCheckLine, .openAccessibilitySettings?, _, _) = $0 { true } else { false }
        })
    }

    @Test func renamingWithoutAWayToSeeInputSaysWhyAndKeepsTheName() async {
        let rig = await rig("Rename this conversation to builder.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.controller.inputAfter = { _ in nil }
        await take(rig, readingTheFront: true)
        #expect(rig.hub.handle(of: "claude:s1") == "keyscribe")
        #expect(rig.hud.states.contains {
            if case .error(AgentTake.unconfirmedRenameLine, .openAccessibilitySettings?, _, _) = $0 { true } else { false }
        })
    }

    @Test func aMessageRetryNeverNamesAConversationWithoutItsConnector() async {
        let rig = await rig("Tell keyscribe green to run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.transport.unreachable = ["claude:s1"]
        rig.hub.refresh()
        await take(rig)
        #expect(rig.hud.states.contains {
            if case .error(let message, .openAgents?, _, _) = $0 {
                message == "No conversation named \u{201C}keyscribe green\u{201D}. Nothing sent. Your words are kept for Paste last dictation."
            } else { false }
        })
    }

    @Test func noConversationThatCanReceiveAMessageLeavesOnlyTheProblemAndTheSettingsButton() async {
        let rig = await rig("Tell frontend to run the tests.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.transport.live = false
        rig.hub.refresh()
        await take(rig)
        #expect(rig.hud.states.contains {
            if case .error("No conversation named \u{201C}frontend\u{201D}. Nothing sent. Your words are kept for Paste last dictation.", .openAgents?, _, _) = $0 { true } else { false }
        })
    }

    @Test func anOpenRetryStillNamesAConversationWithoutItsConnector() async {
        let rig = await rig("Go to session keyscribe review", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.transport.live = false
        rig.hub.refresh()
        await take(rig)
        #expect(rig.hud.states.contains {
            if case .error("No conversation named \u{201C}keyscribe review\u{201D}. Try \u{201C}open keyscribe\u{201D}", .openAgents?, _, _) = $0 { true } else { false }
        })
    }

    @Test func aDisconnectedConversationIsNeverOfferedAsTheRetry() async {
        let rig = await rig("Tell keyscribe green to run the tests.")
        defer { rig.cleanUp() }
        rig.hub.disconnect("claude:s1")
        await take(rig)
        #expect(rig.hud.states.contains {
            if case .error(let message, _, _, _) = $0 {
                message == "No conversation named \u{201C}keyscribe green\u{201D}. Nothing sent. Your words are kept for Paste last dictation."
            } else { false }
        })
    }

    @Test func checkingOnADisconnectedConversationInFrontOffersItsRowInAgentSettings() async {
        let rig = await inFront("Check on this conversation.", glance: Front("claude:s1"))
        defer { rig.cleanUp() }
        rig.hub.disconnect("claude:s1")
        await take(rig, readingTheFront: true)
        #expect(rig.texts.isEmpty)
        #expect(rig.hud.states.contains {
            if case .error(let shown, .openAgents(_, ["claude:s1"])?, _, _) = $0 { shown.contains("is disconnected.") } else { false }
        })
    }

    @Test func aDisconnectedConversationIsReportedAsDisconnectedNotEnded() async {
        let rig = await rig("Check on keyscribe blue.", focused: "claude:s1")
        defer { rig.cleanUp() }
        rig.hub.disconnect("claude:s2")
        await take(rig)
        #expect(rig.texts.isEmpty)
        #expect(rig.hud.states.contains {
            if case .error("keyscribe blue is disconnected. Nothing sent.", .openAgents(_, ["claude:s2"])?, _, _) = $0 { true } else { false }
        })
    }

    @Test(arguments: [
        ("Check on frontend.", "No conversation named \u{201C}frontend\u{201D}. Nothing sent."),
        ("Check on conversation nine.", "There is no conversation 9. Nothing sent."),
    ])
    func checkingOnAConversationThatIsNotThereHoldsKeepsTheWordsAndLeavesTheRecipient(text: String, problem: String) async {
        let rig = await rig(text, focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains {
            if case .error(let message, _, _, _) = $0 { message.hasPrefix(problem) && message.hasSuffix(AgentOutput.keptHint) } else { false }
        })
        #expect(rig.controller.lastResult == text)
        #expect(await lastHistoryEntry(rig)?.outcome == .failed)
    }

    @Test func checkingOnANameWhileNamesCannotBeLoadedHoldsAndKeepsTheWords() async {
        let rig = await rig("Check on keyscribe blue.", focused: "claude:s1", namesFile: "not json")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains {
            if case .error(let message, _, _, _) = $0 {
                message.hasPrefix("Couldn\u{2019}t check conversation names yet. Nothing sent.") && message.hasSuffix(AgentOutput.keptHint)
            } else { false }
        })
        #expect(rig.controller.lastResult == "Check on keyscribe blue.")
    }

    @Test func theBeforeANameWithoutABreakIsHeldRatherThanSentToTheCurrentConversation() async {
        let rig = await rig("Tell the keyscribe blue run the tests", focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(rig.hud.states.contains {
            if case .error(let message, _, _, _) = $0 { message.hasPrefix("Did you mean \u{201C}keyscribe blue\u{201D}?") } else { false }
        })
        let row = await self.rig("Tell the session two run the tests", focused: "claude:s1")
        defer { try? FileManager.default.removeItem(at: row.supportDir) }
        await take(row)
        #expect(row.sent.isEmpty)
        let sameRecipient = await self.rig("Tell the keyscribe blue run the tests", focused: "claude:s2")
        defer { try? FileManager.default.removeItem(at: sameRecipient.supportDir) }
        await take(sameRecipient)
        #expect(sameRecipient.texts == ["Tell the keyscribe blue run the tests"])
    }

    @Test func aSpokenAnswerIsDroppedWhenTheConnectorGoesAwayBeforeItPlays() async {
        let rig = await rig("Check on keyscribe.", focused: "claude:s1")
        defer { rig.cleanUp() }
        let silencer = SpeechSilencer()
        let speaker = Speaker()
        let output = SpokenResultOutput(
            client: HTTPLLMClient(), permits: { _ in true }, speech: speaker, silencer: silencer,
            settings: { SpokenResultSettings(enabled: true) }, connection: { _ in nil })
        rig.controller.spokenUpdates = output
        silencer.recordingStarted()
        await take(rig)
        #expect(showsAnswer(rig, "Status for keyscribe: idle. No pending input request is reported."))
        rig.transport.live = false
        rig.hub.refresh()
        silencer.recordingEnded()
        await waitFor(within: .milliseconds(200)) { false }
        #expect(speaker.spoken.isEmpty)
        withExtendedLifetime(output) {}
    }

    @Test func aStateCarriedFromAnEarlierCheckIsReportedAsLastSeen() async {
        let running = Int(ProcessInfo.processInfo.processIdentifier)
        let rig = await rig(
            "Check on keyscribe.", focused: "claude:s2", firstStatus: "waiting", firstWaitingFor: "permission prompt", firstPid: running)
        defer { rig.cleanUp() }
        rig.registry.unreadable = true
        await rig.hub.rescan()
        await take(rig)
        #expect(showsAnswer(rig, "Status for keyscribe: last seen waiting for approval. Its current status is unavailable."))
        let who = await self.rig("Who needs me?", focused: "claude:s2", firstStatus: "waiting", firstWaitingFor: "permission prompt", firstPid: running)
        defer { try? FileManager.default.removeItem(at: who.supportDir) }
        who.registry.unreadable = true
        await who.hub.rescan()
        await take(who)
        #expect(showsAnswer(who, "Status for all conversations: no pending input requests are reported, but some conversations couldn\u{2019}t be checked."))
    }

    @Test func whoNeedsMeIsNotSpokenOnceItCouldNoLongerCheckEveryConversation() async {
        let rig = await rig("Who needs me?", focused: "claude:s1")
        defer { rig.cleanUp() }
        let silencer = SpeechSilencer()
        let speaker = Speaker()
        let output = SpokenResultOutput(
            client: HTTPLLMClient(), permits: { _ in true }, speech: speaker, silencer: silencer,
            settings: { SpokenResultSettings(enabled: true) }, connection: { _ in nil })
        rig.controller.spokenUpdates = output
        silencer.recordingStarted()
        await take(rig)
        #expect(showsAnswer(rig, "Status for all conversations: no pending input requests are reported."))
        rig.registry.unreadable = true
        await rig.hub.rescan()
        silencer.recordingEnded()
        await waitFor(within: .milliseconds(200)) { false }
        #expect(speaker.spoken.isEmpty)
        withExtendedLifetime(output) {}
    }

    @Test func whoNeedsMeCountsAWaitingConversationWithoutItsConnector() async {
        let rig = await rig("Who needs me?", focused: "claude:s2", firstStatus: "waiting", firstWaitingFor: "permission prompt")
        defer { rig.cleanUp() }
        rig.transport.live = false
        rig.hub.refresh()
        await take(rig)
        #expect(showsAnswer(rig, "Status for all conversations: one needs you: keyscribe. Some conversations couldn\u{2019}t be checked."))
    }

    @Test func whoNeedsMeNamesTheConversationsWaitingForInput() async {
        let rig = await rig("Check on all conversations.", focused: "claude:s2", firstStatus: "waiting", firstWaitingFor: "permission prompt")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.sent.isEmpty)
        #expect(showsAnswer(rig, "Status for all conversations: one needs you: keyscribe."))
        let entry = await lastHistoryEntry(rig)
        #expect(fact(entry, "Command") == "Check status")
        #expect(fact(entry, "Conversation") == "All conversations")
    }

    @Test(arguments: [
        ("Tell keyscribe what it is waiting for", "what it is waiting for"),
        ("What is the build waiting for?", "What is the build waiting for?"),
        ("What is frontend waiting for?", "What is frontend waiting for?"),
        ("Ask keyscribe what it needs, then review the changes.", "what it needs, then review the changes."),
        ("Do you need anything from me?", "Do you need anything from me?"),
        ("What are you waiting for?", "What are you waiting for?"),
        ("What does keyscribe blue need from me?", "What does keyscribe blue need from me?"),
        ("What does keyscribe blue need from me to continue?", "What does keyscribe blue need from me to continue?"),
        ("Who's stuck?", "Who's stuck?"),
        ("Tell keyscribe check on keyscribe blue", "check on keyscribe blue"),
        ("Before you change anything, check on keyscribe blue and say what it needs.", "Before you change anything, check on keyscribe blue and say what it needs."),
    ])
    func aQuestionThatIsNotAStatusCheckIsSentAsAMessage(text: String, sent: String) async {
        let rig = await rig(text, focused: "claude:s1")
        defer { rig.cleanUp() }
        await take(rig)
        #expect(rig.texts == [sent])
    }
}
