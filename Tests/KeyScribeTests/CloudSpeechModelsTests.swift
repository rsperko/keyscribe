import AVFoundation
import Combine
import Foundation
import KeyScribeKit
import Testing
@testable import KeyScribeApp

@MainActor
struct CloudSpeechModelsTests {
    private static let geminiPreset = ConnectionPreset(id: "gemini", name: "Gemini", provider: .gemini, defaultModel: "")
    private static let openAIPreset = ConnectionPreset(id: "openai", name: "OpenAI", provider: .openai, defaultModel: "")
    private static let lineup = [
        openAIPreset,
        ConnectionPreset(id: "anthropic", name: "Anthropic", provider: .anthropic, defaultModel: ""),
        geminiPreset,
        ConnectionPreset(id: "hosted", name: "Hosted", provider: .openaiCompatible,
                         baseURL: "https://hosted.example.com/v1", defaultModel: ""),
        AIServiceCatalog.custom,
    ]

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
        let failFirst: Bool
        let holdsFirst: Bool
        var observedCancellation = false
        private var waiter: CheckedContinuation<Void, Never>?
        var isWaiting: Bool { waiter != nil }

        func release() {
            waiter?.resume()
            waiter = nil
        }
        nonisolated var isOnline: Bool { true }
        nonisolated func startNetworkMonitor() {}
        nonisolated func preconnect(connection: Connection) async {}

        init(ready: Bool = true, replies: [String] = ["words", ""], failFirst: Bool = false, holdsFirst: Bool = false) {
            self.ready = ready
            self.replies = replies
            self.failFirst = failFirst
            self.holdsFirst = holdsFirst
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
            if sent.count == 1 {
                if failFirst { throw CloudSpeechFailure(kind: .timedOut) }
                if holdsFirst {
                    await withCheckedContinuation { waiter = $0 }
                    observedCancellation = Task.isCancelled
                }
            }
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
        var saved = connection()
        saved.id = "saved"
        var unsaved = connection()
        unsaved.id = "unsaved"
        for connection in [service, saved, unsaved] { try repository.upsertConnection(connection) }
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true }, saveAPIKey: { _, _ in true })
        var settings = enabledSettings()
        settings.features.setEnabled(flag, for: .cloudTranscription)
        settings.stt.cloud = .init(connection: service.id, model: "gemini-transcribe-1")
        settings.stt.saveCloudModel(.init(connection: saved.id, model: "gemini-transcribe-1"))
        let uploader = Uploader()
        var changed = false
        let cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: hasUploader ? uploader : nil,
                                           isLocalUsable: { _ in true }, apply: { _ in changed = true })
        let available = flag && hasUploader
        #expect(cloud.isAvailable == available)
        #expect((cloud.current != nil) == available)
        #expect(ai.isUnused(service) == !available)
        if !available {
            await cloud.test(service.id)
            #expect(ai.update(saved, apiKey: "stub"))
            cloud.use(saved.id)
            #expect(!changed)
            cloud.setModel("gemini-transcribe-1", for: unsaved.id)
            #expect(!cloud.addFromExistingConnection(unsaved.id))
            #expect(cloud.addFromPreset(AIServiceCatalog.custom) == nil)
            #expect(!changed)
            #expect(await uploader.credentialReads == 0)
            #expect(ai.connections.map(\.id).sorted() == ["saved", "speech", "unsaved"])
        }
    }

    @Test func providerOffersSavedSignInsOfTheSameServiceSoNoKeyIsPastedTwice() throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        func service(_ id: String, _ provider: Connection.Provider, baseUrl: String? = nil,
                     auth: Connection.AuthMethod = .apiKey) -> Connection {
            Connection(id: id, name: id, provider: provider, model: "", keyRef: "test.saved-sign-in.\(id)",
                       baseUrl: baseUrl, authMethod: auth, tokenCommand: auth == .tokenCommand ? "print-token" : nil)
        }
        let services = [
            service("gemini-keyed", .gemini), service("gemini-bare", .gemini), service("gemini-listed", .gemini),
            service("gemini-command", .gemini, auth: .tokenCommand), service("openai-keyed", .openai),
            service("openai-elsewhere", .openai, baseUrl: "https://proxy.example.com/v1"),
            service("openai-http", .openai, baseUrl: "http://api.openai.com/v1"),
            service("openai-explicit", .openai, baseUrl: "https://api.openai.com/v1/"),
            service("openrouter", .openaiCompatible, baseUrl: "https://openrouter.ai/api/v1"),
            service("home", .openaiCompatible, baseUrl: "http://192.168.1.20:8000/v1", auth: .none),
            Connection(id: "gemini-no-command", name: "gemini-no-command", provider: .gemini, model: "",
                       keyRef: "test.saved-sign-in.gemini-no-command", authMethod: .tokenCommand),
        ]
        for service in services { try repository.upsertConnection(service) }
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true },
                                        saveAPIKey: { _, _ in true }, deleteAPIKey: { _ in true })
        for service in services where service.id.hasSuffix("keyed") || service.id.hasSuffix("listed")
            || service.id.hasPrefix("openai-") || service.id == "openrouter" {
            #expect(ai.update(service, apiKey: "stub"))
        }
        var settings = enabledSettings()
        settings.stt.saveCloudModel(.init(connection: "gemini-listed", model: "gemini-transcribe-1"))
        var cloud: CloudSpeechModelsModel!
        cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: Uploader(), lineup: Self.lineup,
                                       isLocalUsable: { _ in true }, apply: {
            settings.stt = $0
            cloud.sync(settings)
        })
        defer { cloud = nil }
        #expect(cloud.presets.map(\.id) == ["openai", "gemini", AIServiceCatalog.custom.id])
        #expect(cloud.existingConnections.map(\.id).contains("openrouter"))
        #expect(cloud.savedSignIns(for: Self.geminiPreset).map(\.id).sorted() == ["gemini-command", "gemini-keyed"])
        #expect(cloud.savedSignIns(for: Self.openAIPreset).map(\.id).sorted() == ["openai-explicit", "openai-keyed"])
        #expect(cloud.savedSignIns(for: AIServiceCatalog.custom).isEmpty)
        #expect(cloud.addFromExistingConnection("gemini-keyed"))
        #expect(ai.connections.count == services.count)
        #expect(cloud.savedSignIns(for: Self.geminiPreset).map(\.id).sorted() == ["gemini-command"])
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
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true }, saveAPIKey: { _, _ in true }, deleteAPIKey: {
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
        #expect(ai.update(saved, apiKey: "stub"))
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

    @Test(arguments: [true, false], ["only downloaded model", "apple speech usable", "apple speech language uncovered"])
    func lastBackupDeleteIsBlockedOnlyWhileCloudSpeechIsAvailable(available: Bool, situation: String) async throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        var settings = enabledSettings()
        settings.features.setEnabled(available, for: .cloudTranscription)
        settings.stt.engine = "parakeet"
        let choice = CloudSpeechChoice(connection: "speech", model: "gemini-transcribe-1")
        settings.stt.cloud = choice
        try repository.upsertConnection(connection())
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true })
        var cloud: CloudSpeechModelsModel!
        cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: Uploader(), isLocalUsable: { _ in true },
                                       apply: { settings.stt = $0; cloud.sync(settings) })
        defer { cloud = nil }
        let appleUsable = situation == "apple speech usable"
        let local = SpeechModelsModel(activeId: "parakeet", stt: settings.stt, download: { _, _ in }, verify: { _ in .skipped },
                                      evictEngine: { _ in }, onDictionaryMatchingChange: { _ in },
                                      initialInstalledIds: ["parakeet"],
                                      initialFailedIds: situation == "only downloaded model" ? ["apple"] : [],
                                      removeFiles: { _ in }, markInstalled: { _ in }, markRemoved: { _ in },
                                      markFailed: { _ in }, clearFailed: { _ in }, modelStatus: { _ in nil })
        if situation == "apple speech language uncovered" {
            local.refreshCatalog(EngineRegistry.availableCatalog.filter { $0.id != "apple" })
        }
        local.attachCloudModels(cloud)
        AppDelegate.wireSpeechSelection(local, select: AppDelegate.speechEngineSelection(
            read: { settings.stt }, apply: { settings.stt = $0; cloud.sync(settings); local.syncSTT(settings.stt) }))
        local.requestDelete("parakeet")
        let blocked = available && !appleUsable
        #expect(local.pendingDeleteBlockReason == (blocked ? "Cloud speech needs a downloaded model on this Mac as its backup." : nil))
        #expect(local.pendingReplacementBackupName == (available && appleUsable ? "Apple Speech" : nil))
        local.confirmDelete()
        if blocked {
            #expect(local.modelOperationOwner == nil)
            #expect(local.isEngineUsable("parakeet"))
            #expect(settings.stt.cloud == choice)
            return
        }
        #expect(await waitFor { !local.isEngineUsable("parakeet") && local.modelOperationOwner == nil })
        #expect(settings.stt.engine == (appleUsable ? "apple" : "parakeet"))
        #expect(settings.stt.cloud == choice)
        #expect(settings.stt.cloudModels == [choice])
    }

    @Test func cloudBecomingCurrentWhileDeleteWaitsBlocksRemovalOfTheLastBackup() async throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        var settings = enabledSettings()
        settings.stt.engine = "parakeet"
        try repository.upsertConnection(connection())
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true })
        var cloud: CloudSpeechModelsModel!
        cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: Uploader(), isLocalUsable: { _ in true },
                                       apply: { settings.stt = $0; cloud.sync(settings) })
        defer { cloud = nil }
        var deferred: [() -> Void] = []
        var removed: [String] = []
        let local = SpeechModelsModel(activeId: "parakeet", stt: settings.stt, download: { _, _ in }, verify: { _ in .skipped },
                                      evictEngine: { _ in }, onDictionaryMatchingChange: { _ in },
                                      deferWhileBusy: { deferred.append($0) },
                                      initialInstalledIds: ["parakeet"], initialFailedIds: ["apple"], removeFiles: { _ in },
                                      markInstalled: { _ in }, markRemoved: { removed.append($0) },
                                      markFailed: { _ in }, clearFailed: { _ in }, modelStatus: { _ in nil })
        local.attachCloudModels(cloud)
        local.requestDelete("parakeet")
        local.confirmDelete()
        #expect(await waitFor { deferred.count == 1 })
        settings.stt.cloud = .init(connection: "speech", model: "gemini-transcribe-1")
        cloud.sync(settings)
        local.syncSTT(settings.stt)
        deferred[0]()
        #expect(await waitFor { local.modelOperationOwner == nil })
        #expect(removed.isEmpty)
        #expect(local.isEngineUsable("parakeet"))
    }

    @Test(arguments: [false, true])
    func destinationCaptionStatesTheEffectOnlyWhileCloudSpeechIsAvailable(available: Bool) throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = connection()
        var saved = connection()
        saved.id = "saved"
        var plain = connection()
        plain.id = "plain"
        for connection in [current, saved, plain] { try repository.upsertConnection(connection) }
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true })
        var settings = enabledSettings()
        settings.features.setEnabled(available, for: .cloudTranscription)
        settings.stt.cloud = .init(connection: current.id, model: "gemini-transcribe-1")
        settings.stt.saveCloudModel(.init(connection: saved.id, model: "gemini-transcribe-1"))
        let cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: Uploader(),
                                           isLocalUsable: { _ in true }, apply: { _ in })
        #expect(cloud.isAvailable == available)
        #expect(ai.speechDestinationCaption(for: current) == (available
            ? "Changing where this service connects removes its speech model, and speech switches to Apple Speech on this Mac." : nil))
        #expect(ai.speechDestinationCaption(for: saved) == (available
            ? "Changing where this service connects removes its saved speech model." : nil))
        #expect(ai.speechDestinationCaption(for: plain) == nil)
    }

    @Test func presetsListEachProviderOnce() throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true })
        let cloud = CloudSpeechModelsModel(settings: enabledSettings(), aiServices: ai, uploader: Uploader(),
                                           lineup: Self.lineup, isLocalUsable: { _ in true }, apply: { _ in })
        #expect(cloud.presets.map(\.id) == ["openai", "gemini", AIServiceCatalog.custom.id])
        let shipped = CloudSpeechModelsModel(settings: enabledSettings(), aiServices: ai, uploader: Uploader(),
                                             isLocalUsable: { _ in true }, apply: { _ in })
        #expect(shipped.presets.contains(AIServiceCatalog.custom))
        #expect(shipped.presets.allSatisfy { AIServiceCatalog.all.contains($0) || $0 == AIServiceCatalog.custom })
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
                                       lineup: Self.lineup, isLocalUsable: { _ in situation != "no local model" }, apply: {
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
            cloud.use(service.id)
            #expect(cloud.isCurrent(service.id) == (expectedUse == nil))
            #expect(cloud.rows.first?.providerName == "Gemini")
            #expect(cloud.rows.first?.pricingURL?.host == "ai.google.dev")
        }
    }

    @Test func setupCopyNamesTheHostAndTermsAndWarnsAboutHTTP() {
        #expect(CloudSpeechSetupCopy.host(for: Self.geminiPreset) == "generativelanguage.googleapis.com")
        #expect(CloudSpeechSetupCopy.host(for: Self.openAIPreset) == "api.openai.com")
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
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true }, saveAPIKey: { _, _ in true })
        #expect(ai.update(service, apiKey: "stub"))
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
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true }, saveAPIKey: { _, _ in true })
        #expect(ai.update(service, apiKey: "stub"))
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

    @Test(arguments: ["provider", "url", "normalized url", "name", "key"], 0..<4)
    func editingTheSpeechDestinationRetiresItsSavedChoice(edit: String, state: Int) async throws {
        let current = state & 1 != 0
        let typed = state & 2 != 0
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        var service = connection(typed ? .openaiCompatible : .openai)
        service.baseUrl = "https://speech.test/v1"
        let choice = CloudSpeechChoice(connection: service.id, model: typed ? "whisper" : "gpt-transcribe")
        try repository.upsertConnection(service)
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true },
                                        saveAPIKey: { _, _ in true }, deleteAPIKey: { _ in true })
        var settings = enabledSettings()
        settings.stt.saveCloudModel(choice)
        if current { settings.stt.useCloudModel(connection: service.id) }
        var cloud: CloudSpeechModelsModel!
        cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: Uploader(), clipURL: Self.clip,
                                       isLocalUsable: { _ in true }, apply: {
            settings.stt = $0
            cloud.sync(settings)
        })
        defer { cloud = nil }
        var updated = service
        switch edit {
        case "provider": updated.provider = typed ? .openai : .openaiCompatible
        case "url": updated.baseUrl = "https://speech.test/v2"
        case "normalized url": updated.baseUrl = " HTTPS://SPEECH.TEST:443/v1/ "
        case "name": updated.name = "Renamed"
        default: break
        }
        let retires = edit == "provider" || edit == "url"
        let saved = edit == "provider" ? ai.updateAcrossCredentialBoundary(updated)
            : ai.update(updated, apiKey: edit == "key" ? "stub" : nil)
        #expect(saved)
        #expect(settings.stt.cloudModels == (retires ? [] : [choice]))
        #expect(settings.stt.cloud == (!retires && current ? choice : nil))
        #expect(settings.stt.engine == "apple")
        if typed && edit == "url" {
            #expect(cloud.rows.first?.isSaved == false)
            #expect(cloud.modelDraft(for: service.id) == choice.model)
            await cloud.test(service.id)
            #expect(settings.stt.cloudModels == [choice])
            #expect(settings.stt.cloud == nil)
        }
    }

    @Test(arguments: [false, true])
    func aConnectionWriteCannotLeaveAnUnretiredSpeechChoice(deleting: Bool) throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        var service = connection(.openaiCompatible)
        service.baseUrl = "https://speech.test/v1"
        try repository.upsertConnection(service)
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true }, deleteAPIKey: { _ in true })
        var settings = enabledSettings()
        let choice = CloudSpeechChoice(connection: service.id, model: "whisper")
        settings.stt.cloud = choice
        let cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: Uploader(),
                                           isLocalUsable: { _ in true }, applyBeforeConnectionChange: { _ in false },
                                           apply: { _ in Issue.record("unexpected speech settings write") })
        var updated = service
        updated.baseUrl = "https://other.test/v1"
        #expect(!(deleting ? ai.delete(service) : ai.update(updated, apiKey: nil)))
        #expect(ConnectionStore.loadOrDefault(supportDir: directory).connection(id: service.id) == service)
        #expect(cloud.current?.choice == choice)
    }

    @Test(arguments: [false, true])
    func deletingWithTheFlagOffRemovesTheChoiceAndNeverReportsMissingRewriteModel(current: Bool) throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = connection()
        try repository.upsertConnection(service)
        let choice = CloudSpeechChoice(connection: service.id, model: "gemini-transcribe-1")
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true }, deleteAPIKey: { _ in true })
        var settings = Settings.defaults
        settings.stt.saveCloudModel(choice)
        if current { settings.stt.useCloudModel(connection: service.id) }
        var cloud: CloudSpeechModelsModel!
        cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: Uploader(), isLocalUsable: { _ in true }, apply: {
            settings.stt = $0
            cloud.sync(settings)
        })
        defer { cloud = nil }
        #expect(!cloud.isAvailable)
        #expect(ai.speechModel(for: service) == nil)
        #expect(ai.savedSpeechModel(for: service) == choice)
        #expect(ai.status(for: service).text == "No key set")
        #expect(ai.delete(service))
        #expect(settings.stt.cloudModels.isEmpty)
        #expect(settings.stt.cloud == nil)
    }

    @Test(arguments: [false, true])
    func aFailedOrEmptySpeechClipStopsTheTest(fails: Bool) async {
        let uploader = Uploader(replies: ["", "invented"], failFirst: fails)
        let result = await CloudSpeechConnectionTester(uploader: uploader, clipURL: Self.clip, permits: { _ in true })
            .test(connection(), model: "gemini-transcribe-1")
        #expect(result == .failed(fails ? "Speech request timed out." : "No text came back for the speech clip."))
        #expect(await uploader.sent.count == 1)
    }

    @Test(arguments: ["edit", "destination", "key", "model", "delete", "flag"])
    func anInFlightTestIsCancelledAndCannotPublish(edit: String) async throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        var service = connection(.openaiCompatible)
        service.baseUrl = "https://speech.test/v1"
        try repository.upsertConnection(service)
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true },
                                        saveAPIKey: { _, _ in true }, deleteAPIKey: { _ in true })
        let uploader = Uploader(holdsFirst: true)
        var settings = enabledSettings()
        var cloud: CloudSpeechModelsModel!
        cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: uploader, clipURL: Self.clip,
                                       isLocalUsable: { _ in true }, apply: {
            settings.stt = $0
            cloud.sync(settings)
        })
        defer { cloud = nil }
        #expect(cloud.addFromExistingConnection(service.id))
        cloud.setModel("whisper", for: service.id)
        let running = Task { await cloud.test(service.id) }
        guard await waitFor({ await uploader.isWaiting }) else {
            running.cancel()
            Issue.record("The speech clip did not start")
            return
        }
        #expect(cloud.testStates[service.id] == .testing)
        switch edit {
        case "edit":
            service.name = "Renamed"
            #expect(ai.update(service, apiKey: nil))
        case "destination":
            service.baseUrl = "https://other.test/v1"
            #expect(ai.update(service, apiKey: nil))
        case "key": #expect(ai.update(service, apiKey: "stub"))
        case "model": cloud.setModel("new-model", for: service.id)
        case "delete": #expect(ai.delete(service))
        default:
            settings.features.setEnabled(false, for: .cloudTranscription)
            cloud.sync(settings)
        }
        #expect(cloud.testStates[service.id] == nil)
        await uploader.release()
        await running.value
        #expect(await uploader.observedCancellation)
        #expect(await uploader.sent.count == 1)
        #expect(cloud.testStates[service.id] == nil)
        #expect(settings.stt.cloudModels.isEmpty)
    }

    @Test(arguments: [false, true], ["pick local", "delete service", "edit destination"])
    func savedChoiceRulesDoNotDependOnTheFlag(enabled: Bool, action: String) throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        var service = connection(.openaiCompatible)
        service.baseUrl = "https://speech.test/v1"
        try repository.upsertConnection(service)
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true }, deleteAPIKey: { _ in true })
        var settings = enabledSettings()
        settings.features.setEnabled(enabled, for: .cloudTranscription)
        settings.stt.engine = "parakeet"
        let choice = CloudSpeechChoice(connection: service.id, model: "whisper")
        settings.stt.cloud = choice
        var cloud: CloudSpeechModelsModel!
        cloud = CloudSpeechModelsModel(settings: settings, aiServices: ai, uploader: Uploader(), isLocalUsable: { _ in true },
                                       apply: { settings.stt = $0; cloud.sync(settings) })
        defer { cloud = nil }
        let local = SpeechModelsModel(activeId: "parakeet", stt: settings.stt, download: { _, _ in }, verify: { _ in .skipped },
                                     evictEngine: { _ in }, onActiveChange: { _ in }, onDictionaryMatchingChange: { _ in },
                                     initialInstalledIds: ["parakeet"], initialFailedIds: ["apple"], modelStatus: { _ in nil })
        local.attachCloudModels(cloud)
        AppDelegate.wireSpeechSelection(local, select: AppDelegate.speechEngineSelection(
            read: { settings.stt }, apply: { settings.stt = $0 }))
        switch action {
        case "pick local": local.select("parakeet")
        case "delete service": #expect(ai.delete(service))
        default:
            service.baseUrl = "https://speech.test/v2"
            #expect(ai.update(service, apiKey: nil))
        }
        #expect(settings.stt.cloud == nil)
        #expect(settings.stt.cloudModels == (action == "pick local" ? [choice] : []))
    }

    @Test(arguments: ["on disk", "in memory", "unreadable settings"])
    func addingAServiceDoesNotMintAnIdStillNamedBySpeech(source: String) async throws {
        let (directory, repository) = makeRepository()
        defer { try? FileManager.default.removeItem(at: directory) }
        var settings = Settings.defaults
        settings.stt.cloud = .init(connection: "gemini", model: "gemini-transcribe-1")
        settings.stt.saveCloudModel(.init(connection: "gemini-2", model: "gemini-transcribe-1"))
        switch source {
        case "on disk": try SettingsStore.write(settings, to: directory)
        case "in memory": repository.speechConnectionIDs = { settings.stt.cloudModels.map(\.connection) }
        default:
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try "schema_version = \"broken".write(
                to: directory.appendingPathComponent(SettingsStore.fileName), atomically: true, encoding: .utf8)
        }
        let ai = AIServiceSettingsModel(repository: repository, permits: { _ in true })
        let connector = AIServiceConnector(repository: repository, permits: { _ in true }, saveAPIKey: { _, _ in true },
                                           deleteAPIKey: { _ in true }, testConnection: { _, _ in .passed })
        let draft = AIConnectionDraft(name: "Gemini", provider: .gemini, model: "rewrite", baseURL: "", authMethod: .apiKey,
                                      apiKey: "stub", tokenCommand: "", wireAPI: .auto)
        let retried = repository.connectionID(for: "Gemini", reusing: "gemini")
        let added = try #require(ai.addConnection(preset: Self.geminiPreset, model: "rewrite")?.id)
        guard case .connected(let connected) = await connector.connect(draft: draft, reusingId: nil).outcome else {
            Issue.record("The service did not connect")
            return
        }
        let minted = [retried, added, connected.id]
        if source == "unreadable settings" {
            #expect(minted.allSatisfy { $0.hasPrefix("gemini-") && !["gemini-2", "gemini-3"].contains($0) })
            #expect(Set(minted).count == 3)
        } else {
            #expect(minted == ["gemini-3", "gemini-3", "gemini-4"])
        }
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
