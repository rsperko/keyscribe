import AVFoundation
import Combine
import Foundation
import KeyScribeKit
import Testing
@testable import KeyScribeApp

@MainActor
struct CloudSpeechModelsTests {
    private actor Uploader: CloudSpeechTranscribing {
        struct Sent: Equatable {
            let wav: Data
            let model: String
            let deadline: Duration
        }

        var sent: [Sent] = []
        var credentialReads = 0
        let ready: Bool
        let replies: [String]
        nonisolated var isOnline: Bool { true }
        nonisolated func startNetworkMonitor() {}
        nonisolated func preconnect(connection: Connection) async {}

        init(ready: Bool = true, replies: [String] = ["words", ""]) {
            self.ready = ready
            self.replies = replies
        }

        func credential(for connection: Connection) async throws -> String? {
            credentialReads += 1
            return ready ? "stub" : nil
        }

        func transcribe(
            wav: Data, connection: Connection, model: String, credential: String?, deadline: Duration,
            onBodySent: @escaping @Sendable () -> Void
        ) async throws -> String {
            let reply = replies[sent.count % replies.count]
            sent.append(.init(wav: wav, model: model, deadline: deadline))
            return reply
        }
    }

    private static let clip = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/model-selftest.wav")

    private func connection(_ provider: Connection.Provider = .gemini) -> Connection {
        Connection(id: "speech", name: "Service", provider: provider, model: "", keyRef: "test.speech")
    }

    @Test func testerUsesOnlyTheBundledSpeechClipAndTwoSecondsOfSilence() async throws {
        let uploader = Uploader()
        let file = try AVAudioFile(forReading: Self.clip)
        let rate = Int(file.fileFormat.sampleRate)
        let samples = try AudioDecoder.pcmMono(Self.clip, sampleRate: rate)
        let seconds = Double(file.length) / Double(rate)
        let result = await CloudSpeechConnectionTester(uploader: uploader, clipURL: Self.clip, permits: { _ in true })
            .test(connection(), model: "gemini-transcribe-1")
        #expect(result == .passed)
        #expect(await uploader.credentialReads == 1)
        #expect(await uploader.sent == [
            .init(wav: WAVEncoding.pcm16(samples, sampleRate: rate), model: "gemini-transcribe-1",
                  deadline: .seconds(20 + seconds / 2)),
            .init(wav: WAVEncoding.pcm16(Array(repeating: 0, count: 32_000), sampleRate: 16_000),
                  model: "gemini-transcribe-1", deadline: .seconds(21))
        ])
    }

    @Test func failingGatesNeverUpload() async {
        let good = connection()
        var badEndpoint = connection(.openaiCompatible)
        badEndpoint.baseUrl = "file:///speech"
        let checks: [(Connection, String, Bool, Bool, URL?, Int)] = [
            (good, "gemini-transcribe-1", false, true, Self.clip, 0),
            (good, "unoffered", true, true, Self.clip, 0),
            (connection(.anthropic), "anything", true, true, Self.clip, 0),
            (badEndpoint, "typed", true, true, Self.clip, 0),
            (good, "gemini-transcribe-1", true, true, nil, 0),
            (good, "gemini-transcribe-1", true, false, Self.clip, 1)
        ]
        for (connection, model, permitted, ready, clip, expectedReads) in checks {
            let uploader = Uploader(ready: ready)
            let result = await CloudSpeechConnectionTester(uploader: uploader, clipURL: clip, permits: { _ in permitted })
                .test(connection, model: model)
            if case .failed = result {} else { Issue.record("Expected failed gate") }
            #expect(await uploader.sent.isEmpty)
            #expect(await uploader.credentialReads == expectedReads)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func availabilityRequiresTheFlagAndUploader(flag: Bool, hasUploader: Bool) async throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = connection()
        try repository.upsertConnection(service)
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true })
        var settings = enabledSettings()
        settings.features.setEnabled(flag, for: .cloudTranscription)
        settings.stt.cloud = .init(connection: service.id, model: "gemini-transcribe-1")
        let uploader = Uploader()
        var changed = false
        let cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: hasUploader ? uploader : nil,
                                           isLocalUsable: { _ in true }, apply: { _ in changed = true })
        let available = flag && hasUploader
        #expect(cloud.isAvailable == available)
        #expect((cloud.current != nil) == available)
        #expect((!cloud.presets.isEmpty) == available)
        #expect(ai.isUnused(service) == !available)
        if !available {
            cloud.useOnThisMac()
            cloud.delete(service.id)
            await cloud.test(service.id)
            #expect(!changed)
            #expect(await uploader.credentialReads == 0)
            #expect(ai.connections.contains(service))
        }
    }

    @Test(arguments: [false, true])
    func typedModelIsSavedOnlyAfterItQualifies(passes: Bool) async throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        var typed = connection(.openaiCompatible)
        typed.baseUrl = "http://localhost:8765/v1"
        typed.authMethod = .none
        try repository.upsertConnection(typed)
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true })
        let uploader = Uploader(replies: ["words", passes ? "" : "hallucination"])
        var settings = enabledSettings()
        var cloud: CloudSpeechModelsModel!
        cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: uploader, clipURL: Self.clip,
                                       isLocalUsable: { _ in true }, apply: {
            settings.stt = $0
            cloud.sync(settings)
        })
        defer { cloud = nil }
        #expect(cloud.addFromExistingConnection(typed.id))
        cloud.setModel("typed", for: typed.id)
        cloud.use(typed.id)
        #expect(settings.stt.cloudModels.isEmpty)
        #expect(cloud.rows.first?.usesHTTP == true)
        #expect(cloud.current == nil)
        await cloud.test(typed.id)
        #expect(settings.stt.cloudModels.map(\.model) == (passes ? ["typed"] : []))
        #expect(cloud.testStates[typed.id] == (passes ? .passed : .failed("This model invents words on silence.")))
    }

    @Test(arguments: ["unused", "rewrite", "mode", "delete service"])
    func speechConnectionsCountAsUsedAndDeleteOnlyWhenUnused(situation: String) throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        var saved = connection()
        if situation == "rewrite" { saved.model = "rewrite-model" }
        try repository.upsertConnection(saved)
        if situation == "mode" {
            var mode = Mode(id: "sample", name: "Sample")
            mode.aiRewrite = .init(connection: saved.id, prompt: "Rewrite")
            try repository.writeMode(mode)
        }
        var keysRemoved: [String] = []
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true }, deleteAPIKey: {
            keysRemoved.append($0)
            return true
        })
        var settings = enabledSettings()
        var cloud: CloudSpeechModelsModel!
        cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: Uploader(),
                                       isLocalUsable: { $0 == "apple" }, apply: {
            settings.stt = $0
            cloud.sync(settings)
        })
        defer { cloud = nil }
        #expect(cloud.addFromExistingConnection(saved.id))
        cloud.use(saved.id)
        #expect(cloud.currentLabel == "Service · gemini-transcribe-1 (cloud)")
        #expect(cloud.statusModelName == "Service (cloud)")
        #expect(!ai.isUnused(saved))
        #expect(ai.speechModel(for: saved)?.model == "gemini-transcribe-1")
        #expect(ai.isCurrentSpeechModel(saved))
        #expect(ai.speechDeleteWarning(for: saved) == "Your speech model uses this service; speech switches to Apple Speech on this Mac.")
        if saved.model.isEmpty { #expect(ai.rewriteModelLabel(for: saved) == "Rewrite: not set") }
        #expect(ai.summary(for: saved) == "Speech: gemini-transcribe-1\n\(ai.rewriteModelLabel(for: saved) ?? "")")
        let modeWarning = situation == "mode"
            ? " The Sample mode uses this service and will stop rewriting until you point it at another service." : ""
        #expect(ai.deleteMessage(for: saved) == "Your speech model uses this service; speech switches to Apple Speech on this Mac.\(modeWarning) Its connection settings and API key will be removed. This cannot be undone.")
        #expect(AIServiceStatus.derive(connection: saved, testState: nil, hasKey: false, permits: { _ in true },
                                       hasSpeechModel: true).text == "No key set")
        let removesConnection = situation == "unused" || situation == "delete service"
        #expect(cloud.deleteEffect(for: saved.id)?.removesConnection == removesConnection)
        #expect(cloud.deleteEffect(for: saved.id)?.switchesToBackup == "Apple Speech")
        if situation == "delete service" { ai.delete(saved) } else { cloud.delete(saved.id) }
        #expect(settings.stt.cloudModels.isEmpty)
        #expect(settings.stt.cloud == nil)
        #expect(cloud.currentLabel == "Apple Speech (on this Mac)")
        #expect(ai.connections.contains { $0.id == saved.id } == !removesConnection)
        #expect(keysRemoved == (removesConnection ? [saved.keyRef] : []))
    }

    @Test func removingTheLastUsableBackupIsBlockedButAnotherBackupIsNamed() {
        var stt = enabledSettings().stt
        stt.engine = "parakeet"
        stt.cloud = .init(connection: "speech", model: "gemini-transcribe-1")
        func makeModel(failed: Set<String>) -> SpeechModelsModel {
            SpeechModelsModel(activeId: stt.engine, stt: stt, download: { _, _ in }, verify: { _ in .skipped },
                              evictEngine: { _ in }, onActiveChange: { _ in }, onDictionaryMatchingChange: { _ in },
                              initialInstalledIds: ["parakeet"], initialFailedIds: failed, removeFiles: { _ in },
                              markInstalled: { _ in }, markRemoved: { _ in }, modelStatus: { _ in nil })
        }
        let only = makeModel(failed: ["apple"])
        only.syncCloudAvailability(true)
        only.requestDelete("parakeet")
        #expect(only.pendingDeleteBlockReason == "Cloud speech needs a model on this Mac as its backup. A small one, such as Apple Speech, is enough.")
        only.confirmDelete()
        #expect(only.modelOperationOwner == nil)
        #expect(only.isEngineUsable("parakeet"))
        let multiple = makeModel(failed: [])
        multiple.syncCloudAvailability(true)
        multiple.requestDelete("parakeet")
        #expect(multiple.pendingDeleteBlockReason == nil)
        #expect(multiple.pendingReplacementBackupName == "Apple Speech")
    }

    @Test func presetsListEachProviderOnce() throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true })
        let cloud = CloudSpeechModelsModel(settings: enabledSettings(), aiServices: ai, uploader: Uploader(),
                                           isLocalUsable: { _ in true }, apply: { _ in })
        #expect(cloud.presets.map(\.id) == ["openai", "gemini", "custom"])
    }

    @Test(arguments: ["no key", "key", "custom no auth", "custom missing url", "custom http", "no local model"])
    func setupAndUseBlockersExplainWhatIsMissing(situation: String) async throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        var service = connection(situation.hasPrefix("custom") ? .openaiCompatible : .gemini)
        if situation == "custom no auth" || situation == "custom http" {
            service.authMethod = .none
            service.baseUrl = "http://192.168.1.20:8000/v1"
        }
        if situation == "custom missing url" { service.authMethod = .none }
        try repository.upsertConnection(service)
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true },
                                        saveAPIKey: { _, _ in true }, deleteAPIKey: { _ in true })
        if situation == "key" || situation == "no local model" { ai.update(service, apiKey: "secret") }
        let uploader = Uploader()
        var settings = enabledSettings()
        var cloud: CloudSpeechModelsModel!
        cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: uploader, clipURL: Self.clip,
                                       isLocalUsable: { _ in situation != "no local model" }, apply: {
            settings.stt = $0
            cloud.sync(settings)
        })
        defer { cloud = nil }
        #expect(cloud.addFromExistingConnection(service.id))
        let expectedSetup: String? = switch situation {
        case "no key": "Save an API key first."
        case "custom missing url": "Base URL is required."
        default: nil
        }
        #expect(cloud.setupIssue(for: service.id) == expectedSetup)
        if situation.hasPrefix("custom") {
            #expect(cloud.useBlocker(for: service.id) == "Test Connection must pass before this model can be used.")
            await cloud.test(service.id)
            #expect(cloud.testStates[service.id] == .failed("Enter the model name, then test again."))
            #expect(await uploader.sent.isEmpty)
            #expect(cloud.rows.first?.usesHTTP == (situation != "custom missing url"))
            #expect(cloud.rows.first?.providerName == nil)
            #expect(cloud.rows.first?.pricingURL == nil)
        } else {
            let expectedUse: String? = switch situation {
            case "no local model": "Download a model on this Mac first. Cloud speech needs one as its backup."
            default: expectedSetup
            }
            #expect(cloud.useBlocker(for: service.id) == expectedUse)
            #expect(cloud.rows.first?.providerName == "Gemini")
            #expect(cloud.rows.first?.pricingURL?.host == "ai.google.dev")
        }
    }

    @Test func setupCopyNamesTheHostAndTermsAndWarnsAboutHTTP() {
        #expect(CloudSpeechSetupCopy.host(for: AIServiceCatalog.gemini) == "generativelanguage.googleapis.com")
        #expect(CloudSpeechSetupCopy.host(for: AIServiceCatalog.openAI) == "api.openai.com")
        #expect(CloudSpeechSetupCopy.host(for: AIServiceCatalog.custom) == nil)
        #expect(CloudSpeechSetupCopy.disclosure(host: "api.openai.com", providerName: "OpenAI")
            == "When it's your speech model, every dictation's voice goes to api.openai.com, voice commands and agent requests included. Redaction hides text only and can't apply to audio. OpenAI's retention and prices apply.")
        #expect(CloudSpeechSetupCopy.disclosure(host: nil, providerName: nil)
            == "When it's your speech model, every dictation's voice goes to the server at its Base URL, voice commands and agent requests included. Redaction hides text only and can't apply to audio. The server's own retention and prices apply.")
        #expect(CloudSpeechSetupCopy.unencrypted(host: "192.168.1.20") == "Audio is not encrypted between this Mac and 192.168.1.20.")
        #expect(CloudSpeechSetupCopy.pricingURL(for: .openai)?.host == "openai.com")
        #expect(CloudSpeechSetupCopy.pricingURL(for: .openaiCompatible) == nil)
    }

    @Test(arguments: ["current", "saved", "shared"])
    func deleteMessageNamesWhatIsRemovedAndTheBackup(situation: String) throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        var service = connection()
        if situation == "shared" { service.model = "rewrite-model" }
        try repository.upsertConnection(service)
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true })
        var settings = enabledSettings()
        var cloud: CloudSpeechModelsModel!
        cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: Uploader(),
                                       isLocalUsable: { _ in true }, apply: {
            settings.stt = $0
            cloud.sync(settings)
        })
        defer { cloud = nil }
        #expect(cloud.addFromExistingConnection(service.id))
        if situation != "saved" { cloud.use(service.id) }
        #expect(cloud.isCurrent(service.id) == (situation != "saved"))
        #expect(cloud.backupID == "apple")
        let expected = switch situation {
        case "current": "Speech switches to Apple Speech on this Mac. Its connection settings and API key will be removed. This cannot be undone."
        case "saved": "Its connection settings and API key will be removed. This cannot be undone."
        default: "Speech switches to Apple Speech on this Mac. Service stays in AI Services with its sign-in. This cannot be undone."
        }
        #expect(cloud.deleteMessage(for: service.id) == expected)
    }

    @Test func speechModelsReportCloudChangesAndWhetherCloudIsCurrent() throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = connection()
        try repository.upsertConnection(service)
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true })
        var settings = enabledSettings()
        let speech = SpeechModelsModel(activeId: "apple", stt: settings.stt, download: { _, _ in }, verify: { _ in .skipped },
                                       evictEngine: { _ in }, onActiveChange: { _ in }, onDictionaryMatchingChange: { _ in },
                                       initialInstalledIds: [], initialFailedIds: [], removeFiles: { _ in },
                                       markInstalled: { _ in }, markRemoved: { _ in }, modelStatus: { _ in nil })
        var cloud: CloudSpeechModelsModel!
        cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: Uploader(),
                                       isLocalUsable: { _ in true }, apply: {
            settings.stt = $0
            cloud.sync(settings)
            speech.syncSTT(settings.stt)
        })
        defer { cloud = nil }
        speech.attachCloudModels(cloud)
        speech.syncCloudAvailability(cloud.isAvailable)
        var changes = 0
        let subscription = speech.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        #expect(cloud.addFromExistingConnection(service.id))
        #expect(changes > 0)
        #expect(!speech.cloudModelIsCurrent)
        cloud.use(service.id)
        #expect(speech.cloudModelIsCurrent)
        cloud.useOnThisMac()
        #expect(!speech.cloudModelIsCurrent)
    }

    private func makeRepository() -> (URL, ConfigRepository) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keyscribe-cloud-settings-\(UUID())")
        return (dir, ConfigRepository(supportDir: dir, config: ConfigCache(supportDir: dir)))
    }

    private func enabledSettings() -> Settings {
        var settings = Settings.defaults
        settings.features.setEnabled(true, for: .cloudTranscription)
        settings.stt.engine = "apple"
        return settings
    }
}
