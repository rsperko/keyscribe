import AppKit
import AVFoundation
import Foundation
import KeyScribeKit
import Synchronization
import Testing
@testable import KeyScribeApp

private final class InFlightUploadStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var attempts = (started: 0, stopped: 0)
    static var counts: (started: Int, stopped: Int) { lock.withLock { attempts } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.httpMethod == "HEAD", let url = request.url {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        Self.lock.withLock { Self.attempts.started += 1 }
    }
    override func stopLoading() {
        if request.httpMethod != "HEAD" { Self.lock.withLock { Self.attempts.stopped += 1 } }
    }
}

private final class DroppedSpeechUpload: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if request.httpMethod == "HEAD", let url = request.url {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var firstByte: UInt8 = 0
        let stream = request.httpBodyStream
        stream?.open()
        let bytesRead = stream?.read(&firstByte, maxLength: 1)
        stream?.close()
        #expect(bytesRead == 1)
        client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
    }

    override func stopLoading() {}
}

@MainActor
struct CloudTranscriptTests {
    @MainActor
    private final class Gate {
        private var blocked: CheckedContinuation<Void, Never>?
        var waiting: Bool { blocked != nil }

        func pause() async {
            await withCheckedContinuation { blocked = $0 }
        }

        func resume() {
            let continuation = blocked
            blocked = nil
            continuation?.resume()
        }
    }

    private actor CloudSpy: CloudSpeechTranscribing {
        private nonisolated let online: Mutex<Bool>
        nonisolated var isOnline: Bool { online.withLock { $0 } }

        nonisolated func goOnline() { online.withLock { $0 = true } }
        nonisolated func goOffline() { online.withLock { $0 = false } }
        let key: String?
        let credentialGate: Gate?
        let uploadGate: Gate?
        let reply: String?
        let failure: CloudSpeechFailure.Kind
        let observeHUD: @MainActor @Sendable () -> Bool
        private(set) var requests = 0
        private(set) var preconnected: [String] = []
        private(set) var lateReplies = 0
        private var bodySent: (@Sendable () -> Void)?
        private(set) var credentialLookups = 0
        private(set) var drewBeforeRequest = false

        init(online: Bool, key: String?, credentialGate: Gate?, uploadGate: Gate?, reply: String?, failure: CloudSpeechFailure.Kind, observeHUD: @escaping @MainActor @Sendable () -> Bool) {
            self.online = Mutex(online)
            self.key = key
            self.credentialGate = credentialGate
            self.uploadGate = uploadGate
            self.reply = reply
            self.failure = failure
            self.observeHUD = observeHUD
        }

        nonisolated let monitorStarts = Mutex(0)

        nonisolated func startNetworkMonitor() { monitorStarts.withLock { $0 += 1 } }

        func credential(for connection: Connection) async throws -> String? {
            credentialLookups += 1
            await credentialGate?.pause()
            return key
        }

        func preconnect(connection: Connection) async { preconnected.append(connection.id) }

        func finishBody() { bodySent?() }

        func transcribe(
            wav: Data, connection: Connection, model: String, credential: String?, deadline: Duration,
            onBodySent: @escaping @Sendable () -> Void
        ) async throws -> String {
            requests += 1
            drewBeforeRequest = await observeHUD()
            bodySent = onBodySent
            await uploadGate?.pause()
            if Task.isCancelled { lateReplies += 1 }
            guard let reply else { throw CloudSpeechFailure(kind: failure) }
            return reply
        }
    }

    private actor BackupEngine: SpeechEngine {
        let id = "local"
        let displayName = "Local"
        let supportsRecognitionBias = false
        let supportsSampleInput = true
        let reply: String?
        private(set) var transcriptions = 0

        init(reply: String?) { self.reply = reply }

        func loadIfNeeded() async throws {}
        func evict() async {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String {
            transcriptions += 1
            guard let reply else { throw CloudSpeechFailure(kind: .badResponse) }
            return reply
        }
        func transcribe(samples: [Float], sampleRate: Int, biasTerms: [String]) async throws -> String {
            transcriptions += 1
            guard let reply else { throw CloudSpeechFailure(kind: .badResponse) }
            return reply
        }
    }

    @MainActor
    final class AbandoningCommand: VoiceCommandRunning {
        var onProgress: (@MainActor (VoiceCommandProgress) -> Void)?
        var onRun: () -> Void = {}
        var outcome: VoiceCommandOutcome = .abandoned
        private(set) var calls = 0

        func run(
            transcript: String, places: [VoiceCommandPlace], scripts: [VoiceCommandScript], origin: VoiceCommandOrigin?,
            stillWanted: @escaping @MainActor () -> Bool, onLateResult: @escaping @MainActor (VoiceCommandOutcome) -> Void
        ) async -> VoiceCommandOutcome {
            calls += 1
            onRun()
            return stillWanted() ? .done(summary: "Ran", command: "go back") : outcome
        }
    }

    private final class Capture: AudioCapturing, @unchecked Sendable {
        let url: URL
        let frameCount: Int?
        private let lock = NSLock()
        private var loss: (@Sendable () -> Void)?
        private var pendingURL: URL?
        private let drainGate: Gate?
        private let handoffGate: Gate?

        init(url: URL, frameCount: Int?, drainGate: Gate?, handoffGate: Gate?) {
            self.url = url
            self.frameCount = frameCount
            self.pendingURL = url
            self.drainGate = drainGate
            self.handoffGate = handoffGate
        }
        func start(sampleRate: Int) async throws -> URL { url }
        func stop() -> URL? {
            lock.withLock {
                let claimed = pendingURL
                pendingURL = nil
                return claimed
            }
        }
        func finishDraining() async -> URL? {
            await drainGate?.pause()
            let claimed = stop()
            await handoffGate?.pause()
            return claimed
        }
        func takeDrainedSamples() -> [Float]? { frameCount.map { [Float](repeating: 0.1, count: $0) } }
        func setCaptureLostHandler(_ handler: @escaping @Sendable () -> Void) { lock.withLock { loss = handler } }
        func lose() { lock.withLock { loss }?() }
    }

    private struct Detector: SpeechPresenceDetecting {
        let modelUsed: Bool
        let presence: SpeechPresence
        let gate: Gate?
        let completed: @MainActor @Sendable () -> Void
        func read(samples: [Float]?, url: URL, sampleRate: Int) async -> SpeechPresenceReading {
            await gate?.pause()
            await completed()
            return .init(presence: presence, peak: 0.5, latencyMs: 0, modelUsed: modelUsed)
        }
    }

    enum RefusalCase: CaseIterable {
        case flagOff, noSeam, missingConnection, unnamedConnection, notPermitted, anthropic, badConnection, modelNotOffered
        case securePress, secureRelease, lateSecurePress, vadDidNotRun, tooLong, offline, dryRun, scripted, missingCredential
    }

    enum Interruption: CaseIterable {
        case cancel, microphoneLoss
    }

    enum TakeStage: CaseIterable {
        case drain, drainHandoff, vad, settle, release, credential, sendingHUD, uploading, afterReply

        var hasStartedRequest: Bool { self == .uploading || self == .afterReply }
    }

    @MainActor
    private final class Observations {
        var drawsSending = false
        var inserted: String?
        var insertions = 0
        var sounds: [String] = []
        var states: [HUDState] = []
        var snapshotCalls = 0
        var vadCompleted = false
        var interrupt: (() -> Void)?

        func interruptOnce() {
            let event = interrupt
            interrupt = nil
            event?()
        }
    }

    private final class WAVRemovals: Sendable {
        private let recorded = Mutex<[URL]>([])
        var urls: [URL] { recorded.withLock { $0 } }

        func remove(_ url: URL) {
            recorded.withLock { $0.append(url) }
            TakeAudio.unlink(url)
        }
    }

    enum RewriteEnding: CaseIterable {
        case cancelDuringRequest, cancelAfterSkip, cancelBuildingRequest, selectionFailure, microphoneLoss, usedWithBackup
    }

    private struct HeldRewrite: LLMClient {
        let gate: Gate
        let ending: RewriteEnding

        func complete(system: String, user: String, connection: Connection) async throws -> String {
            if ending == .cancelDuringRequest || ending == .cancelAfterSkip { await gate.pause() }
            if ending == .selectionFailure { throw URLError(.notConnectedToInternet) }
            return "rewrite words"
        }

        func reasoningOutcome(for connection: Connection) async -> ReasoningOutcome? {
            if ending == .microphoneLoss { await gate.pause() }
            return nil
        }
    }

    @MainActor
    private final class Fixture {
        let directory: URL
        let capture: Capture
        let observations: Observations
        let controller: DictationController
        let history: HistoryStore
        let modeId: String
        let cloud: CloudSpy
        let backup: BackupEngine
        let gate = Gate()
        let removedWAVs = WAVRemovals()
        let refusal: RefusalCase?

        init(refusal: RefusalCase? = nil, stall: TakeStage? = nil, reply: String? = "cloud words [END]",
             wavOnly: Bool = false, noSpeech: Bool = false, uploadOverride: (any CloudSpeechTranscribing)? = nil,
             failure: CloudSpeechFailure.Kind = .http(500), historyEnabled: Bool = true, excludesHistory: Bool = false,
             sounds: Bool = false, output: Mode.Output = .cursor, backupReply: String? = "backup words",
             voiceCommands: (any VoiceCommandRunning)? = nil, onlineAtPress: Bool = true,
             emptiesText: Bool = false, selectionAtLimit: Bool = false, backupUsable: Bool = true,
             rewrite: Connection? = nil, llm: any LLMClient = HTTPLLMClient(),
             rewriteContext: Mode.ContextOptIn? = nil, editSelection: Bool = false, precedingTextGate: Gate? = nil) throws {
            self.refusal = refusal
            backup = BackupEngine(reply: backupReply)
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let modesDir = directory.appendingPathComponent("modes")
            try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
            var mode: Mode = switch output {
            case .voiceCommand: .voiceCommands
            case .agent: .agentMode
            default: Mode(id: "plain", name: "Plain")
            }
            modeId = mode.id
            mode.trailing = .none
            mode.excludeFromHistory = excludesHistory
            if selectionAtLimit || editSelection { mode.source = .selection }
            if emptiesText {
                mode.replacements = .init(includeGlobal: false, rules: [.init(heard: "words", replace: "", regex: true)])
            }
            if let rewrite {
                mode.aiRewrite = .init(connection: rewrite.id, prompt: "Tidy this.", context: rewriteContext ?? .init())
                mode.commands.privacy = rewriteContext == nil
            }
            try ModeStore.write(mode, to: modesDir)
            if precedingTextGate != nil {
                var routed = mode
                routed.id = "routed"
                routed.triggerPhrases = ["as a note"]
                try ModeStore.write(routed, to: modesDir)
                mode.aiRewrite = nil
                try ModeStore.write(mode, to: modesDir)
            }
            let url = directory.appendingPathComponent("take.wav")
            let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false))
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000))
            buffer.frameLength = 16000
            buffer.floatChannelData?[0].initialize(repeating: 0.1, count: 16000)
            try file.write(from: buffer)
            capture = Capture(url: url, frameCount: wavOnly ? nil : refusal == .tooLong ? 8_000_000 : 16000,
                              drainGate: stall == .drain ? gate : nil, handoffGate: stall == .drainHandoff ? gate : nil)
            var connection = Connection(id: "speech", name: "Speech", provider: .openaiCompatible,
                                        model: "", keyRef: "key", baseUrl: "https://speech.test/v1")
            var chosenModel = "speech-model"
            switch refusal {
            case .unnamedConnection: connection.id = ""
            case .anthropic: connection.provider = .anthropic
            case .badConnection: connection.baseUrl = nil
            case .tooLong: connection.provider = .gemini; chosenModel = "gemini-transcribe-1"
            case .modelNotOffered: connection.provider = .openai
            case .missingCredential: connection.provider = .openai; chosenModel = "gpt-transcribe"
            default: break
            }
            try ConnectionStore.write(ConnectionSet(connections: [connection] + [rewrite].compactMap { $0 }), to: directory)

            var settings = Settings.defaults
            settings.stt = .init(engine: backup.id, eviction: .frugal)
            settings.stt.cloud = .init(connection: refusal == .missingConnection ? "missing" : connection.id, model: chosenModel)
            settings.features.setEnabled(refusal != .flagOff, for: .cloudTranscription)
            settings.history.enabled = historyEnabled
            settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: sounds)
            history = HistoryStore(supportDir: directory)
            let observations = Observations()
            self.observations = observations
            cloud = CloudSpy(online: onlineAtPress && refusal != .offline, key: refusal == .missingCredential ? nil : "test-key",
                             credentialGate: stall == .credential ? gate : nil, uploadGate: stall == .uploading ? gate : nil, reply: reply,
                             failure: failure, observeHUD: { observations.drawsSending })
            let pid: Int32? = precedingTextGate == nil ? nil : 42
            let target = TargetSnapshot(bundleId: "test.bundle", pid: pid, isSecureField: refusal == .securePress)
            let latePress = refusal == .lateSecurePress || stall == .settle
            let gate = self.gate
            let provider = try SpeechEngineProvider(engines: [backup], activeId: backup.id)
            let pressSnapshot: (@MainActor () -> TargetSnapshot)?
            if latePress { pressSnapshot = { target } } else { pressSnapshot = nil }
            let snapshotAsync: @MainActor () async -> TargetSnapshot = {
                observations.snapshotCalls += 1
                if latePress, observations.snapshotCalls == 1 {
                    await gate.pause()
                    return TargetSnapshot(bundleId: "test.bundle", isSecureField: refusal == .lateSecurePress)
                }
                if stall == .release { await gate.pause() }
                return TargetSnapshot(bundleId: "test.bundle", pid: pid, isSecureField: refusal == .secureRelease)
            }
            let uploader: (any CloudSpeechTranscribing)? = refusal == .noSeam ? nil : uploadOverride ?? cloud
            let config = ConfigCache(supportDir: directory)
            try #require(config.modes.first { $0.id == mode.id }?.output == output)
            let detector = Detector(modelUsed: refusal != .vadDidNotRun, presence: noSpeech ? .noSpeech : .speech,
                                    gate: stall == .vad ? gate : nil, completed: { observations.vadCompleted = true })
            controller = DictationController(
                settings: settings, provider: provider, config: config,
                history: history, hud: nil, permits: { _ in refusal != .notPermitted },
                audio: capture, removeCapture: removedWAVs.remove, presenceDetector: detector,
                effects: DuringDictationEffects(loadStartCueSound: { nil }, playSound: { sound, _ in
                    observations.sounds.append(sound.name ?? "")
                }),
                insert: { _, _, _, text, _ in
                    observations.inserted = text
                    observations.insertions += 1
                    return true
                },
                captureSelection: { _ in editSelection ? "selection words" : nil },
                pressSnapshot: pressSnapshot, snapshot: { target }, snapshotAsync: snapshotAsync,
                micStatus: { .granted }, accessibilityGranted: { true },
                prefetchClipboard: { if stall == .afterReply { observations.interruptOnce() } },
                precedingTextProbe: { _, _ in
                    await precedingTextGate?.pause()
                    return "preceding words"
                },
                activeEngineUsable: { _ in backupUsable },
                llmClient: llm,
                cloudSpeech: uploader, voiceCommands: voiceCommands,
                maxRecordingSeconds: selectionAtLimit ? 0.05 : RecordingLimit.backstopSeconds, warmupClip: nil)
            if output == .agent {
                controller.agents = AgentHub(transport: AgentHubTests.FakeTransport(), discovery: [], accessibilityTrusted: { true })
                controller.frontApp = { nil }
            }
            controller.hud.onDraw = { state in
                observations.states.append(state)
                guard case .cloudTranscribing(_, let status, false) = state,
                      status == DataBoundary.speechSendingLabel(host: "speech.test") else { return }
                observations.drawsSending = true
                if stall == .sendingHUD { observations.interruptOnce() }
            }
        }

        func start() async throws {
            if refusal == .scripted || refusal == .dryRun {
                try #require(controller.pressForScriptedTake(modeId: modeId, dryRun: refusal == .dryRun) != nil)
            } else {
                controller.setNextModeOverride(id: modeId)
                controller.handleStart()
            }
            let bringUp = try #require(controller.captureBringUpTask)
            await bringUp.value
        }

        func release() throws -> Task<Void, Never> {
            controller.handleCommit(scripted: refusal == .scripted || refusal == .dryRun)
            return try #require(controller.dictationTask)
        }

        func writtenHistory() -> [HistoryEntry] {
            controller.waitForHistoryWrites()
            return history.entries()
        }

        func clean() {
            gate.resume()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test(arguments: RewriteEnding.allCases)
    func cloudAudioReceiptsKeepRewriteMetadataWithoutKeepingWords(_ ending: RewriteEnding) async throws {
        let gate = Gate()
        let connection = Connection(id: "rewrite", name: "Rewrite", provider: .gemini, model: "m", keyRef: "k")
        let building = ending == .cancelBuildingRequest
        let selection = ending == .selectionFailure
        let backup = ending == .usedWithBackup
        let context: Mode.ContextOptIn? = building ? .init(precedingText: true) : selection ? .init(app: true) : nil
        let fixture = try Fixture(
            refusal: backup ? .offline : nil, reply: building ? "cloud words as a note" : "cloud words",
            rewrite: connection, llm: HeldRewrite(gate: gate, ending: ending), rewriteContext: context,
            editSelection: selection, precedingTextGate: building ? gate : nil)
        defer { gate.resume(); fixture.clean() }
        let sink = UsageWiringTests.Collected()
        let usage = UsageChannel(sink: sink)
        fixture.controller.attach(usage: usage)
        try await fixture.start()
        let take = try fixture.release()
        if !selection, !backup {
            try #require(await waitFor { gate.waiting })
            if ending == .microphoneLoss {
                fixture.capture.lose()
            } else {
                if ending == .cancelAfterSkip { fixture.controller.insertLocalTranscriptNow() }
                fixture.controller.cancel()
            }
            gate.resume()
        }
        await take.value
        _ = await sink.drained(through: usage)

        let entry = try #require(fixture.writtenHistory().first)
        let skipped = ending == .cancelAfterSkip
        let cancelled = ending == .cancelDuringRequest || skipped || building
        #expect(entry.outcome == (cancelled ? .cancelled : backup ? .inserted : .failed))
        #expect(entry.cloudInvolved == !building)
        #expect(entry.connection == (building ? nil : connection.name))
        #expect(entry.model == (building ? nil : connection.model))
        #expect(entry.redaction == (context == nil))
        #expect(entry.contextCategories == (selection ? ["app"] : []))
        #expect(entry.heard == (backup ? "backup words" : ""))
        #expect(entry.result == (backup ? "rewrite words" : ""))
        #expect((entry.prompt != nil) == backup && (entry.received != nil) == backup)
        #expect(entry.fallbackReason == nil && entry.rewriteSkippedMs == nil && entry.reasoning == nil)
        #expect(!offersRewriteComparison(entry))
        let usageOutcome: UsageTake.Outcome = cancelled ? .cancelled(afterRelease: true)
            : backup ? .inserted : .failed(selection ? .rewrite : .captureLost)
        #expect(sink.takes.map(\.outcome) == [usageOutcome])
        #expect(sink.takes.first?.rewrite?.result == (skipped ? .skipped : cancelled ? .unfinished : selection ? .fellBack : .used))
        #expect(fixture.controller.lastRecord?.outcome == (cancelled ? .cancelled : backup ? .inserted : .failed))
        #expect(fixture.controller.lastRecord?.cloudInvolved == !building)
        #expect(fixture.controller.lastRecord?.fallbackReason == (skipped ? "skipped by the user"
            : selection ? URLError(.notConnectedToInternet).localizedDescription : nil))
        if cancelled {
            let receipt = try #require(entry.speechAudio.flatMap(DataBoundary.speechCancelReceipt))
            #expect(fixture.controller.hud.lastPresented == .advisory(message: receipt))
        } else if selection {
            #expect(fixture.controller.hud.lastPresented == .error(message: "Rewrite failed — selection unchanged", action: nil))
        } else if backup {
            #expect(fixture.controller.hud.lastPresented?.secondaryText == DataBoundary.speechFallbackNote(try #require(entry.speechAudio)))
        } else {
            #expect(fixture.controller.hud.lastPresented?.primaryText?.hasPrefix("The microphone stopped, so this dictation is incomplete.") == true)
        }
    }

    @Test func theControllerStartsTheNetworkMonitorOfTheUploaderItIsGiven() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        #expect(fixture.cloud.monitorStarts.withLock { $0 } == 1)
    }

    @Test(arguments: RefusalCase.allCases)
    func refusedTakesSendNothingAndUseBackup(_ refusal: RefusalCase) async throws {
        let fixture = try Fixture(refusal: refusal)
        defer { fixture.clean() }
        try await fixture.start()
        if refusal == .lateSecurePress { try #require(await waitFor { fixture.gate.waiting }) }
        let take = try fixture.release()
        if refusal == .lateSecurePress {
            try #require(await waitFor { fixture.observations.snapshotCalls == 2 })
            #expect(await fixture.cloud.requests == 0)
            #expect(await fixture.backup.transcriptions == 0)
            fixture.gate.resume()
        }
        await take.value
        #expect(await fixture.cloud.requests == 0)
        #expect(await fixture.cloud.credentialLookups == (refusal == .missingCredential ? 1 : 0))
        #expect(await fixture.backup.transcriptions == 1)
        #expect(!fixture.observations.drawsSending)
        if [.flagOff, .noSeam].contains(refusal) {
            #expect(fixture.controller.lastRecord?.speechAudio == nil)
            #expect(fixture.writtenHistory().allSatisfy { $0.speechAudio == nil })
            #expect(!fixture.observations.states.contains { $0.secondaryText?.contains("speech model") == true })
            #expect(fixture.observations.inserted == "backup words")
            return
        }
        let record = try #require(fixture.controller.lastRecord?.speechAudio)
        #expect(record.fate == .notSent)
        #expect(record.reason != nil)
        if [.securePress, .secureRelease, .lateSecurePress].contains(refusal) {
            #expect(record.reason == DataBoundary.speechRefusalReason(.passwordField, service: "Speech"))
            let kept = fixture.observations.states.first { $0.secondaryText == DataBoundary.speechPasswordFieldLabel }
            #expect(kept?.escapeAction == "Cancel")
            #expect(fixture.writtenHistory().isEmpty)
            #expect(fixture.controller.hud.lastPresented == .complete(outcome: .copied(.secureField), mode: "Plain"))
        } else if refusal == .offline {
            #expect(record.reason == DataBoundary.speechRefusalReason(.offline, service: "Speech"))
            #expect(fixture.controller.hud.lastPresented?.secondaryText == DataBoundary.speechFallbackNote(record))
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.capture.url.path))
        if refusal == .dryRun {
            #expect(fixture.observations.inserted == nil)
            #expect(fixture.controller.scriptedTakeMarks.dryRunOutput?.text == "backup words")
        } else {
            #expect(fixture.observations.inserted == "backup words")
        }
    }

    @Test(arguments: Interruption.allCases, TakeStage.allCases)
    func interruptionsFollowTheTakeStage(_ event: Interruption, _ stage: TakeStage) async throws {
        let fixture = try Fixture(stall: stage)
        defer { fixture.clean() }
        fixture.observations.interrupt = { [weak controller = fixture.controller, capture = fixture.capture] in
            switch event {
            case .cancel: controller?.cancel()
            case .microphoneLoss: capture.lose()
            }
        }
        try await fixture.start()
        if stage == .settle { try #require(await waitFor { fixture.gate.waiting }) }
        let take = try fixture.release()
        switch stage {
        case .sendingHUD, .afterReply:
            break
        case .drain, .drainHandoff, .vad, .settle, .release, .credential, .uploading:
            try #require(await waitFor {
                guard fixture.gate.waiting else { return false }
                if stage == .settle || stage == .release {
                    return fixture.observations.vadCompleted && fixture.observations.snapshotCalls >= (stage == .settle ? 2 : 1)
                }
                return true
            })
            fixture.observations.interruptOnce()
            fixture.gate.resume()
        }
        await take.value

        #expect(fixture.observations.interrupt == nil)
        #expect(await fixture.cloud.requests == (stage.hasStartedRequest ? 1 : 0))
        let expectsBackup = event == .microphoneLoss && !stage.hasStartedRequest
        #expect(await fixture.backup.transcriptions == (expectsBackup ? 1 : 0))
        #expect(fixture.observations.inserted == nil)
        let removed = fixture.removedWAVs.urls
        #expect(removed == [fixture.capture.url])
        #expect(!FileManager.default.fileExists(atPath: fixture.capture.url.path))
        if event == .microphoneLoss {
            #expect(fixture.controller.lastResult == (expectsBackup ? "backup words" : "cloud words"))
            guard case .error(let message, _, _, _)? = fixture.controller.hud.lastPresented else {
                Issue.record("Expected a truncated capture message")
                return
            }
            #expect(message.contains("Paste last dictation"))
        } else {
            #expect(fixture.controller.lastResult == nil)
            if stage.hasStartedRequest {
                let record = try #require(fixture.controller.lastRecord?.speechAudio)
                #expect(record.fate == (stage == .afterReply ? .sent : .mayHaveBeenReceived))
                #expect(fixture.controller.hud.lastPresented?.primaryText == DataBoundary.speechCancelReceipt(record))
                let entry = try #require(fixture.writtenHistory().first)
                #expect(entry.outcome == .cancelled)
                #expect(entry.heard == "")
                #expect(entry.result == "")
                #expect(entry.speechAudio == record)
            } else {
                #expect(fixture.controller.hud.lastPresented == .hidden)
                #expect(fixture.writtenHistory().isEmpty)
            }
        }
        #expect(fixture.controller.isIdleForScriptedTake)
    }

    enum ReceiptEnding: CaseIterable {
        case insert, insertionNoSpeech, heardButNoText, truncated, error, help, commandAbandoned, commandCancelled
        case agentAbandoned, cancel, selectionAtLimit

        var cancelled: Bool {
            [.commandAbandoned, .commandCancelled, .agentAbandoned, .cancel].contains(self)
        }

        var output: Mode.Output {
            switch self {
            case .commandAbandoned, .commandCancelled: .voiceCommand
            case .agentAbandoned: .agent
            default: .cursor
            }
        }

        var words: String {
            switch self {
            case .help: "what can I say"
            case .commandAbandoned, .commandCancelled, .agentAbandoned: "go back"
            case .heardButNoText, .error: ""
            default: "words"
            }
        }

        var outcome: HistoryEntry.Outcome {
            switch self {
            case .insert: .inserted
            case .help: .command
            case .commandAbandoned, .commandCancelled: .commandCancelled
            case .agentAbandoned, .cancel: .cancelled
            default: .failed
            }
        }

        var writesHistory: Bool { [.insert, .commandCancelled, .selectionAtLimit].contains(self) }
    }

    @Test(arguments: ReceiptEnding.allCases, [SpeechAudio.Fate.notSent, .mayHaveBeenReceived, .sent])
    func historyReceiptsFollowTheEndingAndAudioFate(_ ending: ReceiptEnding, fate: SpeechAudio.Fate) async throws {
        let command = ending.output == .cursor ? nil : AbandoningCommand()
        let cancelsDuringUpload = ending == .cancel && fate == .mayHaveBeenReceived
        let fixture = try Fixture(
            refusal: fate == .notSent ? .offline : nil,
            stall: cancelsDuringUpload ? .uploading : [.cancel, .truncated].contains(ending) ? .afterReply : nil,
            reply: fate == .sent ? ending.words : nil, output: ending.output,
            backupReply: ending == .error ? nil : ending.words, voiceCommands: command,
            emptiesText: ending == .insertionNoSpeech, selectionAtLimit: ending == .selectionAtLimit)
        defer { fixture.clean() }
        command?.outcome = ending == .commandCancelled ? .cancelled : .abandoned
        command?.onRun = { [weak controller = fixture.controller] in controller?.handleSystemSleep() }
        fixture.observations.interrupt = { [weak controller = fixture.controller, capture = fixture.capture] in
            if ending == .cancel { controller?.cancel() }
            if ending == .truncated { capture.lose() }
        }
        try await fixture.start()
        if ending == .selectionAtLimit {
            try #require(await waitFor { !fixture.controller.isBusy && fixture.controller.lastRecord != nil })
        } else {
            let take = try fixture.release()
            if cancelsDuringUpload {
                try #require(await waitFor { fixture.gate.waiting })
                fixture.observations.interruptOnce()
                fixture.gate.resume()
            }
            await take.value
        }

        if let command { #expect(command.calls == 1) }
        #expect(fixture.observations.inserted == (ending == .insert ? ending.words : nil))
        let entries = fixture.writtenHistory()
        let keepsEntry = ending.writesHistory || fate != .notSent
        #expect(entries.count == (keepsEntry ? 1 : 0))
        let state = fixture.controller.hud.lastPresented
        if fate == .notSent, ending.cancelled, !ending.writesHistory {
            #expect(await fixture.cloud.requests == 0)
            #expect(fixture.controller.lastRecord == nil)
            #expect(state == .hidden)
            return
        }
        let record = try #require(fixture.controller.lastRecord)
        let audio = try #require(record.speechAudio)
        #expect(audio.fate == fate)
        let source: SpeechAudio.TextSource = ending.words.isEmpty || (ending == .cancel && fate == .mayHaveBeenReceived)
            ? .none : fate == .sent ? .cloud : .backup
        #expect(audio.textSource == source)
        if ending.cancelled {
            if fate == .notSent {
                #expect(fixture.observations.states.allSatisfy { $0.primaryText?.hasPrefix("Cancelled — audio") != true })
            } else {
                let receipt = try #require(DataBoundary.speechCancelReceipt(audio))
                #expect(state == .advisory(message: receipt))
            }
        }
        if ending == .help { #expect(state?.spokenHelp != nil) }
        if ending == .insertionNoSpeech { #expect(record.stageMillis[.targetCheck] != nil) }
        if ending == .selectionAtLimit { #expect(record.stoppedAtLimit) }

        guard keepsEntry else { return }
        let entry = try #require(entries.first)
        #expect(entry.outcome == ending.outcome)
        if ending == .help {
            #expect(entry.summary == "Help shown")
            #expect(statusLabel(entry) == "Help shown")
        }
        #expect(entry.speechAudio == audio)
        #expect(entry.heard == (ending.writesHistory ? ending.words : ""))
        #expect(entry.result == (ending == .insert ? ending.words : ""))
        if ending == .truncated {
            #expect(entry.failureReason == "The microphone stopped before dictation finished.")
            #expect(record.error == "capture lost mid-recording")
        } else if !ending.writesHistory {
            #expect(entry.failureReason == record.error)
        }
        let boundary = DataBoundary(history: entry)
        let delivery: String = switch fate {
        case .notSent: "Not sent — no network connection"
        case .mayHaveBeenReceived: "May have been received by speech.test · 1 s"
        case .sent: "Sent to speech.test · 1 s"
        }
        #expect(boundary.audioLabel.hasPrefix(delivery))
        let textFrom: String = switch source {
        case .cloud: "speech-model"
        case .backup: "Local (on this Mac)"
        case .none: "No text"
        }
        #expect(boundary.textFromLabel == textFrom)
    }

    @Test(arguments: [RefusalCase.tooLong, .offline])
    func microphoneLossAfterARefusalKeepsItsReason(_ refusal: RefusalCase) async throws {
        let fixture = try Fixture(refusal: refusal == .offline ? nil : refusal, stall: .afterReply)
        defer { fixture.clean() }
        fixture.observations.interrupt = { [capture = fixture.capture] in capture.lose() }
        try await fixture.start()
        if refusal == .offline { fixture.cloud.goOffline() }
        try await fixture.release().value
        let record = try #require(fixture.controller.lastRecord)
        let audio = try #require(record.speechAudio)
        #expect(record.outcome == .failed)
        #expect(audio.fate == .notSent)
        #expect(audio.reason == DataBoundary.speechRefusalReason(refusal == .tooLong ? .tooLong : .offline, service: "Speech"))
    }

    @Test func microphoneLossBeforeACloudDecisionReplacesThePressPlaceholder() async throws {
        let fixture = try Fixture(noSpeech: true)
        defer { fixture.clean() }
        try await fixture.start()
        fixture.capture.lose()
        try await fixture.release().value
        let audio = try #require(fixture.controller.lastRecord?.speechAudio)
        #expect(audio.fate == .notSent)
        #expect(audio.reason == DataBoundary.speechMicrophoneStoppedReason)
    }

    @Test func microphoneLossBeforeReleaseRetainsBackupWordsWithoutUploading() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        try await fixture.start()
        fixture.capture.lose()
        try await fixture.release().value
        #expect(await fixture.cloud.requests == 0)
        #expect(await fixture.backup.transcriptions == 1)
        #expect(fixture.controller.lastResult == "backup words")
        #expect(fixture.observations.inserted == nil)
    }

    @Test func replacingTheSendingHUDWithAChoiceUsesBackup() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        try await fixture.start()
        let prompt = VoiceCommandChoicePrompt(id: 1, title: "Pick a window", rows: [], note: nil, shortcut: nil)
        fixture.controller.hud.choices = { .init(answering: prompt, pending: prompt) }
        var showedChoice = false
        fixture.controller.hud.onDraw = { state in
            if case .choice(prompt, .working, _) = state { showedChoice = true }
        }
        try await fixture.release().value
        #expect(showedChoice)
        #expect(await fixture.cloud.credentialLookups == 1)
        #expect(await fixture.cloud.requests == 0)
        #expect(await fixture.backup.transcriptions == 1)
        #expect(fixture.observations.inserted == "backup words")
    }

    @Test func disablingCloudAfterThePressUsesBackupWithoutLookingUpCredentials() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        try await fixture.start()
        var settings = fixture.controller.settings
        settings.features.setEnabled(false, for: .cloudTranscription)
        fixture.controller.updateSettings(settings)
        try await fixture.release().value
        #expect(await fixture.cloud.credentialLookups == 0)
        #expect(await fixture.cloud.requests == 0)
        #expect(await fixture.backup.transcriptions == 1)
        #expect(fixture.observations.inserted == "backup words")
    }

    @Test func cancellingAnInFlightUploadStopsItsURLSessionTaskAndInsertsNothing() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InFlightUploadStub.self]
        let uploader = CloudSpeechUploader(
            session: URLSession(configuration: config), keyProvider: { _ in .found("test-key") },
            tokenCommandRunner: { _ in "test-token" }, tokenCache: TokenCommandCache(), isOnline: { true })
        let fixture = try Fixture(uploadOverride: uploader)
        defer { fixture.clean() }
        try await fixture.start()
        let take = try fixture.release()
        try #require(await waitFor { InFlightUploadStub.counts.started == 1 })
        fixture.controller.cancel()
        await take.value
        #expect(await waitFor { InFlightUploadStub.counts.stopped == 1 })
        #expect(InFlightUploadStub.counts.started == 1)
        #expect(await fixture.backup.transcriptions == 0)
        #expect(fixture.observations.inserted == nil)
        #expect(fixture.controller.lastResult == nil)
        #expect(fixture.controller.isIdleForScriptedTake)
        #expect(!FileManager.default.fileExists(atPath: fixture.capture.url.path))
    }

    @Test(arguments: [false, true])
    func aSuccessfulTakeDrawsTheHostBeforeSendingAndInsertsCloudText(wavOnly: Bool) async throws {
        let fixture = try Fixture(wavOnly: wavOnly)
        defer { fixture.clean() }
        try await fixture.start()
        try await fixture.release().value
        #expect(await fixture.cloud.requests == 1)
        #expect(await fixture.cloud.drewBeforeRequest)
        #expect(await fixture.backup.transcriptions == 0)
        #expect(fixture.observations.inserted == "cloud words")
        let record = try #require(fixture.controller.lastRecord?.speechAudio)
        #expect(record == SpeechAudio(fate: .sent, host: "speech.test", seconds: 1,
                                     service: "Speech", model: "speech-model", textSource: .cloud))
        let entry = try #require(fixture.writtenHistory().first)
        #expect(entry.speechAudio == record)
        #expect(entry.engine == "speech-model")
        #expect(!fixture.observations.states.contains { state in
            ([state.primaryText, state.secondaryText].compactMap { $0 } + state.dataBoundaryBadges)
                .contains { $0.contains(DataBoundary.onThisMacLabel) }
        })
        #expect(!FileManager.default.fileExists(atPath: fixture.capture.url.path))
    }

    enum BackupAfterRequest: CaseIterable { case http, timeout, empty }

    @Test(arguments: BackupAfterRequest.allCases)
    func failedOrEmptyUploadsUseBackupWithoutAnotherRequest(_ path: BackupAfterRequest) async throws {
        let fixture = try Fixture(reply: path == .empty ? "  \n" : nil, failure: path == .timeout ? .timedOut : .http(500))
        defer { fixture.clean() }
        try await fixture.start()
        try await fixture.release().value
        #expect(await fixture.cloud.requests == 1)
        #expect(await fixture.backup.transcriptions == 1)
        #expect(fixture.observations.inserted == "backup words")
        let record = try #require(fixture.controller.lastRecord?.speechAudio)
        #expect(record.fate == (path == .empty ? .sent : .mayHaveBeenReceived))
        #expect(record.textSource == .backup)
        let expectedReason = switch path {
        case .http: DataBoundary.speechHTTPFailureReason(500)
        case .timeout: DataBoundary.speechTimedOutReason
        case .empty: DataBoundary.speechEmptyReplyReason(service: "Speech")
        }
        #expect(record.reason == expectedReason)
        #expect(fixture.controller.hud.lastPresented?.secondaryText == DataBoundary.speechFallbackNote(record))
        let entry = try #require(fixture.writtenHistory().first)
        #expect(entry.speechAudio == record)
        #expect(entry.engine == "Local")
        #expect(!FileManager.default.fileExists(atPath: fixture.capture.url.path))
    }

    @Test func aCloudChoiceWithoutAUsableBackupRecordsAndSendsNothing() async throws {
        let fixture = try Fixture(backupUsable: false)
        defer { fixture.clean() }
        fixture.controller.setNextModeOverride(id: fixture.modeId)
        fixture.controller.handleStart()
        await fixture.controller.captureBringUpTask?.value
        #expect(fixture.controller.hud.lastPresented == .error(
            message: "Cloud speech needs a backup model on this Mac", action: .openSpeechModels))
        #expect(await fixture.cloud.preconnected.isEmpty)
        #expect(await fixture.cloud.credentialLookups == 0)
        #expect(await fixture.cloud.requests == 0)
        #expect(await fixture.backup.transcriptions == 0)
    }

    @Test(arguments: [nil, .securePress, .offline, .flagOff, .notPermitted] as [RefusalCase?])
    func recordingBadgeAndPreconnectRequireStaticAdmission(_ refusal: RefusalCase?) async throws {
        let fixture = try Fixture(refusal: refusal)
        defer { fixture.clean() }
        try await fixture.start()
        let badges = refusal == nil ? [DataBoundary.speechRecordingLabel(host: "speech.test")] : []
        #expect(fixture.controller.hud.lastPresented?.dataBoundaryBadges == badges)
        if refusal == nil {
            #expect(await waitFor { await fixture.cloud.preconnected == ["speech"] })
        }
        try await fixture.release().value
        #expect(await fixture.cloud.preconnected == (refusal == nil ? ["speech"] : []))
    }

    @Test(arguments: [false, true])
    func comingOnlineAfterPressDoesNotUploadAnUndisclosedTake(secureAtRelease: Bool) async throws {
        let fixture = try Fixture(refusal: secureAtRelease ? .secureRelease : nil, stall: .settle, onlineAtPress: false)
        defer { fixture.clean() }
        try await fixture.start()
        try #require(await waitFor { fixture.gate.waiting })
        #expect(fixture.controller.hud.lastPresented?.dataBoundaryBadges == [])
        fixture.cloud.goOnline()
        fixture.gate.resume()
        try await fixture.release().value
        #expect(!fixture.observations.drawsSending)
        #expect(await fixture.cloud.preconnected.isEmpty)
        #expect(await fixture.cloud.credentialLookups == 0)
        #expect(await fixture.cloud.requests == 0)
        #expect(await fixture.backup.transcriptions == 1)
        #expect(fixture.observations.inserted == "backup words")
        let audio = try #require(fixture.controller.lastRecord?.speechAudio)
        #expect(audio.fate == .notSent)
        #expect(audio.reason == DataBoundary.speechRefusalReason(secureAtRelease ? .passwordField : .offline, service: "Speech"))
        if secureAtRelease {
            #expect(fixture.observations.states.contains { $0.secondaryText == DataBoundary.speechPasswordFieldLabel })
            #expect(fixture.writtenHistory().isEmpty)
        }
    }

    @Test(arguments: [16_000, 24_000], [CloudSpeechShape.openAITranscriptions, .geminiInteractions])
    func theBackupWaitAccountsForEncodedRequestBytes(sampleRate: Int, shape: CloudSpeechShape) {
        let wav = WAVEncoding.pcm16([Float](repeating: 0.1, count: sampleRate), sampleRate: sampleRate)
        let body = CloudSpeechRequest.body(shape: shape, model: "model", wav: wav, boundary: UUID().uuidString).body
        let expected = Duration.seconds(3 + Double(body.count) / 425_000)
        #expect(CloudTranscript.escapeDelay(shape: shape, model: "model", wavByteCount: wav.count) == expected)
    }

    @Test(arguments: [false, true])
    func preconnectWaitsForAdoptionAndTheBadgeIsRemovedIfItFindsAPasswordField(secure: Bool) async throws {
        let fixture = try secure ? Fixture(refusal: .lateSecurePress) : Fixture(stall: .settle)
        defer { fixture.clean() }
        try await fixture.start()
        try #require(await waitFor { fixture.gate.waiting })
        #expect(fixture.controller.hud.lastPresented?.dataBoundaryBadges == [DataBoundary.speechRecordingLabel(host: "speech.test")])
        #expect(await fixture.cloud.preconnected.isEmpty)
        fixture.gate.resume()
        if secure {
            #expect(await waitFor { fixture.controller.hud.lastPresented?.dataBoundaryBadges.isEmpty == true })
        } else {
            #expect(await waitFor { await fixture.cloud.preconnected == ["speech"] })
        }
        try await fixture.release().value
        #expect(await fixture.cloud.preconnected == (secure ? [] : ["speech"]))
    }

    @Test func crossingTheCloudCapChangesTheBadgeWithoutStoppingRecording() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        fixture.controller.cloudRecordingCapOverride = 0.01
        try await fixture.start()
        #expect(await waitFor { fixture.controller.hud.lastPresented?.dataBoundaryBadges == [DataBoundary.speechTooLongLabel] })
        #expect(await fixture.cloud.requests == 0)
        fixture.controller.hud.presentLevel(0.5)
        #expect(fixture.controller.hud.lastPresented?.dataBoundaryBadges == [DataBoundary.speechTooLongLabel])
        try await fixture.release().value
        #expect(await fixture.cloud.requests == 0)
        #expect(await fixture.backup.transcriptions == 1)
        #expect(fixture.controller.lastRecord?.speechAudio?.reason == DataBoundary.speechRefusalReason(.tooLong, service: "Speech"))
    }

    @Test func completingTheBodyBeforeTheThresholdShowsTheTranscribingStatusWithoutTheAction() async throws {
        let fixture = try Fixture(stall: .uploading)
        defer { fixture.clean() }
        fixture.controller.speechEscapeDelayOverride = .seconds(300)
        try await fixture.start()
        let take = try fixture.release()
        try #require(await waitFor { fixture.gate.waiting })
        #expect(fixture.controller.hud.lastPresented?.secondaryText == DataBoundary.speechSendingLabel(host: "speech.test"))
        await fixture.cloud.finishBody()
        #expect(await waitFor {
            fixture.controller.hud.lastPresented?.secondaryText == DataBoundary.speechTranscribingLabel(service: "Speech")
        })
        #expect(fixture.controller.hud.lastPresented?.offersBackupTranscription == false)
        fixture.controller.transcribeOnThisMac()
        fixture.gate.resume()
        await take.value
        #expect(fixture.observations.inserted == "cloud words")
        #expect(await fixture.backup.transcriptions == 0)
    }

    @Test(arguments: [false, true])
    func cloudWaitOffersBackupInEitherProgressStateAndDiscardsALateReply(finishedSending: Bool) async throws {
        let fixture = try Fixture(stall: .uploading, sounds: true)
        defer { fixture.clean() }
        fixture.controller.speechEscapeDelayOverride = .zero
        try await fixture.start()
        let take = try fixture.release()
        try #require(await waitFor { fixture.gate.waiting })
        try #require(await waitFor { fixture.controller.hud.lastPresented?.offersBackupTranscription == true })
        let sending = DataBoundary.speechSendingLabel(host: "speech.test")
        #expect(fixture.controller.hud.lastPresented?.secondaryText == sending)
        if finishedSending {
            await fixture.cloud.finishBody()
            let transcribing = DataBoundary.speechTranscribingLabel(service: "Speech")
            try #require(await waitFor { fixture.controller.hud.lastPresented?.secondaryText == transcribing })
            #expect(fixture.controller.hud.lastPresented?.offersBackupTranscription == true)
            let firstTranscribing = try #require(fixture.observations.states.firstIndex { $0.secondaryText == transcribing })
            #expect(fixture.observations.states.dropFirst(firstTranscribing).allSatisfy { $0.secondaryText != sending })
        }

        fixture.controller.handleStart(pressStyle: finishedSending ? .holdOrTap : .startOnly)
        #expect(fixture.observations.sounds == [DuringDictationEffects.EndCue.error.soundName])
        #expect(await fixture.backup.transcriptions == 0)
        #expect(fixture.controller.hud.lastPresented?.offersBackupTranscription == true)
        fixture.controller.transcribeOnThisMac()
        fixture.controller.transcribeOnThisMac()
        await take.value
        #expect(fixture.observations.inserted == "backup words")
        fixture.gate.resume()
        #expect(await waitFor { await fixture.cloud.lateReplies == 1 })
        #expect(await fixture.backup.transcriptions == 1)
        #expect(fixture.observations.insertions == 1)
        let record = try #require(fixture.controller.lastRecord?.speechAudio)
        #expect(record.fate == .mayHaveBeenReceived)
        #expect(record.reason == DataBoundary.speechChoseLocalReason)
        #expect(fixture.controller.hud.lastPresented?.secondaryText == DataBoundary.speechFallbackNote(record))
        #expect(fixture.writtenHistory().map(\.speechAudio) == [record])
    }

    @Test(arguments: [Mode.Output.voiceCommand, .agent])
    func choosingBackupContinuesTheVoiceCommandOrAgentTakeAndKeepsTheSpeechRecord(output: Mode.Output) async throws {
        let fixture = try Fixture(stall: .uploading, output: output)
        defer { fixture.clean() }
        fixture.controller.speechEscapeDelayOverride = .zero
        try await fixture.start()
        let take = try fixture.release()
        try #require(await waitFor { fixture.controller.hud.lastPresented?.offersBackupTranscription == true && fixture.gate.waiting })
        fixture.controller.transcribeOnThisMac()
        await take.value
        #expect(await fixture.backup.transcriptions == 1)
        #expect(fixture.observations.insertions == 0)
        let record = try #require(fixture.controller.lastRecord?.speechAudio)
        let entry = try #require(fixture.writtenHistory().first)
        #expect(entry.outcome == (output == .voiceCommand ? .commandFailed : .failed))
        #expect(entry.heard == "backup words")
        #expect(entry.engine == "Local")
        #expect(entry.speechAudio == record)
        let note = try #require(DataBoundary.speechFallbackNote(record))
        #expect(fixture.controller.hud.lastPresented?.primaryText?.contains(note) == true)
        fixture.gate.resume()
        #expect(await waitFor { await fixture.cloud.lateReplies == 1 })
        #expect(fixture.writtenHistory().count == 1)
    }

    @Test(arguments: [false, true])
    func cancellingAfterSendingDisclosesEvenWhenHistoryIsNotKept(excludesHistory: Bool) async throws {
        let fixture = try Fixture(stall: .uploading, historyEnabled: excludesHistory, excludesHistory: excludesHistory)
        defer { fixture.clean() }
        try await fixture.start()
        let take = try fixture.release()
        try #require(await waitFor { fixture.gate.waiting })
        fixture.controller.handleScreenLocked()
        #expect(fixture.controller.hud.lastPresented?.primaryText == "Cancelled — audio may have been received by speech.test")
        #expect(fixture.writtenHistory().isEmpty)
        fixture.gate.resume()
        await take.value
    }

    @Test func connectionLostMidUploadNeverClaimsTheAudioStayedLocal() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DroppedSpeechUpload.self]
        let uploader = CloudSpeechUploader(
            session: URLSession(configuration: config), keyProvider: { _ in .found("test-key") },
            tokenCommandRunner: { _ in "test-token" }, tokenCache: TokenCommandCache(), isOnline: { true })
        let fixture = try Fixture(uploadOverride: uploader)
        defer { fixture.clean() }
        try await fixture.start()
        try await fixture.release().value
        #expect(fixture.observations.inserted == "backup words")
        let record = try #require(fixture.controller.lastRecord?.speechAudio)
        #expect(record.fate == .mayHaveBeenReceived)
        #expect(record.reason == DataBoundary.speechConnectionLostReason)
        #expect(fixture.writtenHistory().first?.speechAudio == record)
        #expect(fixture.controller.hud.lastPresented?.secondaryText == "Sent — may have been received; transcribed on this Mac. Speech is still your speech model.")
        #expect(!fixture.observations.states.contains { state in
            ([state.primaryText, state.secondaryText].compactMap { $0 } + state.dataBoundaryBadges)
                .contains { $0.contains(DataBoundary.onThisMacLabel) }
        })
    }

    @Test func confirmedSilenceStopsBeforeEitherSource() async throws {
        let fixture = try Fixture(noSpeech: true)
        defer { fixture.clean() }
        try await fixture.start()
        try await fixture.release().value
        #expect(await fixture.cloud.requests == 0)
        #expect(await fixture.backup.transcriptions == 0)
        #expect(fixture.observations.inserted == nil)
        #expect(fixture.controller.lastRecord?.outcome == .noSpeech)
    }
}
