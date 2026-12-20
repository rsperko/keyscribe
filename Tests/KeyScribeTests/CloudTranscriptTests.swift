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
    override func startLoading() { Self.lock.withLock { Self.attempts.started += 1 } }
    override func stopLoading() { Self.lock.withLock { Self.attempts.stopped += 1 } }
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
        nonisolated let isOnline: Bool
        let key: String?
        let credentialGate: Gate?
        let uploadGate: Gate?
        let reply: String?
        let observeHUD: @MainActor @Sendable () -> Bool
        private(set) var requests = 0
        private(set) var credentialLookups = 0
        private(set) var drewBeforeRequest = false

        init(online: Bool, key: String?, credentialGate: Gate?, uploadGate: Gate?, reply: String?, observeHUD: @escaping @MainActor @Sendable () -> Bool) {
            isOnline = online
            self.key = key
            self.credentialGate = credentialGate
            self.uploadGate = uploadGate
            self.reply = reply
            self.observeHUD = observeHUD
        }

        nonisolated let monitorStarts = Mutex(0)

        nonisolated func startNetworkMonitor() { monitorStarts.withLock { $0 += 1 } }

        func credential(for connection: Connection) async throws -> String? {
            credentialLookups += 1
            await credentialGate?.pause()
            return key
        }

        func transcribe(wav: Data, connection: Connection, model: String, credential: String?, deadline: Duration) async throws -> String {
            requests += 1
            drewBeforeRequest = await observeHUD()
            await uploadGate?.pause()
            guard let reply else { throw CloudSpeechFailure(kind: .http(500), bodyStarted: true) }
            return reply
        }
    }

    private actor BackupEngine: SpeechEngine {
        let id = "local"
        let displayName = "Local"
        let supportsRecognitionBias = false
        let supportsSampleInput = true
        private(set) var transcriptions = 0
        func loadIfNeeded() async throws {}
        func evict() async {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String {
            transcriptions += 1
            return "backup words"
        }
        func transcribe(samples: [Float], sampleRate: Int, biasTerms: [String]) async throws -> String {
            transcriptions += 1
            return "backup words"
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

    @MainActor
    private final class Fixture {
        let directory: URL
        let capture: Capture
        let observations: Observations
        let controller: DictationController
        let cloud: CloudSpy
        let backup = BackupEngine()
        let gate = Gate()
        let removedWAVs = WAVRemovals()
        let refusal: RefusalCase?

        init(refusal: RefusalCase? = nil, stall: TakeStage? = nil, reply: String? = "cloud words [END]",
             wavOnly: Bool = false, noSpeech: Bool = false, uploadOverride: (any CloudSpeechTranscribing)? = nil) throws {
            self.refusal = refusal
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let modesDir = directory.appendingPathComponent("modes")
            try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
            var mode = Mode(id: "plain", name: "Plain")
            mode.trailing = .none
            try ModeStore.write(mode, to: modesDir)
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
            try ConnectionStore.write(ConnectionSet(connections: [connection]), to: directory)

            var settings = Settings.defaults
            settings.stt = .init(engine: backup.id, eviction: .frugal)
            settings.stt.cloud = .init(connection: refusal == .missingConnection ? "missing" : connection.id, model: chosenModel)
            settings.features.setEnabled(refusal != .flagOff, for: .cloudTranscription)
            settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
            let observations = Observations()
            self.observations = observations
            cloud = CloudSpy(online: refusal != .offline, key: refusal == .missingCredential ? nil : "test-key",
                             credentialGate: stall == .credential ? gate : nil, uploadGate: stall == .uploading ? gate : nil, reply: reply,
                             observeHUD: { observations.drawsSending })
            let target = TargetSnapshot(bundleId: "test.bundle", isSecureField: refusal == .securePress)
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
                return TargetSnapshot(bundleId: "test.bundle", isSecureField: refusal == .secureRelease)
            }
            let uploader: (any CloudSpeechTranscribing)? = refusal == .noSeam ? nil : uploadOverride ?? cloud
            let detector = Detector(modelUsed: refusal != .vadDidNotRun, presence: noSpeech ? .noSpeech : .speech,
                                    gate: stall == .vad ? gate : nil, completed: { observations.vadCompleted = true })
            controller = DictationController(
                settings: settings, provider: provider, config: ConfigCache(supportDir: directory),
                history: nil, hud: nil, permits: { _ in refusal != .notPermitted },
                audio: capture, removeCapture: removedWAVs.remove, presenceDetector: detector,
                insert: { _, _, _, text, _ in observations.inserted = text; return true },
                pressSnapshot: pressSnapshot, snapshot: { target }, snapshotAsync: snapshotAsync,
                micStatus: { .granted }, accessibilityGranted: { true },
                prefetchClipboard: { if stall == .afterReply { observations.interruptOnce() } },
                activeEngineUsable: { _ in true },
                cloudSpeech: uploader, warmupClip: nil)
            controller.hud.onDraw = { state in
                guard case .transcribing(_, "Sending audio to speech.test…", _) = state else { return }
                observations.drawsSending = true
                if stall == .sendingHUD { observations.interruptOnce() }
            }
        }

        func start() async throws {
            if refusal == .scripted || refusal == .dryRun {
                try #require(controller.pressForScriptedTake(modeId: "plain", dryRun: refusal == .dryRun) != nil)
            } else {
                controller.setNextModeOverride(id: "plain")
                controller.handleStart()
            }
            let bringUp = try #require(controller.captureBringUpTask)
            await bringUp.value
        }

        func release() throws -> Task<Void, Never> {
            controller.handleCommit(scripted: refusal == .scripted || refusal == .dryRun)
            return try #require(controller.dictationTask)
        }

        func clean() {
            gate.resume()
            try? FileManager.default.removeItem(at: directory)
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
            #expect(fixture.controller.hud.lastPresented == .hidden)
        }
        #expect(fixture.controller.isIdleForScriptedTake)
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
        #expect(!FileManager.default.fileExists(atPath: fixture.capture.url.path))
    }

    @Test(arguments: [nil, "  \n"] as [String?])
    func failedOrEmptyUploadsUseBackupWithoutAnotherRequest(_ reply: String?) async throws {
        let fixture = try Fixture(reply: reply)
        defer { fixture.clean() }
        try await fixture.start()
        try await fixture.release().value
        #expect(await fixture.cloud.requests == 1)
        #expect(await fixture.backup.transcriptions == 1)
        #expect(fixture.observations.inserted == "backup words")
        #expect(!FileManager.default.fileExists(atPath: fixture.capture.url.path))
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
