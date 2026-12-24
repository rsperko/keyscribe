import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct FirstRunAISetupTests {
    private func makeModel(
        supportDir: URL,
        modesDir: URL,
        permits: @escaping (Connection) -> Bool = { _ in true },
        saveAPIKey: @escaping (String, String) -> Bool = { _, _ in true },
        deleteAPIKey: @escaping (String) -> Bool = { _ in true },
        testConnection: @escaping (Connection, String?) async -> ConnectionTestState = { _, _ in .passed },
        listModels: @escaping (Connection, String?) async throws -> [String] = { _, _ in [] },
        onComplete: @escaping () -> Void = {}
    ) -> FirstRunModel {
        FirstRunModel(
            download: { _, _ in },
            selectEngine: { _ in },
            repository: ConfigRepository(supportDir: supportDir, config: ConfigCache(supportDir: supportDir)), permits: permits,
            saveAPIKey: saveAPIKey,
            deleteAPIKey: deleteAPIKey,
            testConnection: testConnection,
            listModels: listModels,
            onComplete: onComplete)
    }

    private func aiDraft(
        name: String = "Fixture Service", provider: Connection.Provider, model: String, baseURL: String = "",
        authMethod: Connection.AuthMethod = .apiKey, apiKey: String = "", tokenCommand: String = ""
    ) -> AIConnectionDraft {
        AIConnectionDraft(
            name: name, provider: provider, model: model, baseURL: baseURL, authMethod: authMethod,
            apiKey: apiKey, tokenCommand: tokenCommand, wireAPI: .auto)
    }

    @Test func resumeOnboardingStartsAtTheTrialStep() {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-resume-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        let model = FirstRunModel(
            download: { _, _ in }, selectEngine: { _ in }, resumeOnboarding: true,
            repository: ConfigRepository(supportDir: supportDir, config: ConfigCache(supportDir: supportDir)), permits: { _ in true },
            onComplete: {})
        #expect(model.step == .tryIt)
    }

    @Test func permissionsOnlyStillStartsAtThePermissionsStep() {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-permsonly-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        let model = FirstRunModel(
            download: { _, _ in }, selectEngine: { _ in }, permissionsOnly: true,
            repository: ConfigRepository(supportDir: supportDir, config: ConfigCache(supportDir: supportDir)), permits: { _ in true },
            onComplete: {})
        #expect(model.step == .permissions)
        model.stopPolling()
    }

    @Test func creatingAIServiceConnectsAndEnablesLaunchRewriteModes() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        ModeStore.seedStarterFilesForTesting(in: modesDir)
        var custom = Mode(id: "custom", name: "Custom")
        custom.aiRewrite = .init(connection: "", prompt: "Custom prompt")
        try ModeStore.write(custom, to: modesDir)
        var completed = 0
        var savedKeyRef: String?
        var savedKey: String?
        let model = makeModel(
            supportDir: supportDir,
            modesDir: modesDir,
            saveAPIKey: { ref, key in
                savedKeyRef = ref
                savedKey = key
                return true
            },
            onComplete: { completed += 1 })

        model.aiDraft = aiDraft(name: "Gemini Flash", provider: .gemini, model: "gemini-2.5-flash", apiKey: "secret")
        await model.createAIService()

        let connections = ConnectionStore.loadOrDefault(supportDir: supportDir).connections
        let connection = try #require(connections.first)
        #expect(connection.id == "gemini-flash")
        #expect(connection.provider == .gemini)
        #expect(connection.model == "gemini-2.5-flash")
        #expect(savedKeyRef == connection.keyRef)
        #expect(savedKey == "secret")
        #expect(completed == 0)
        #expect(model.step == .playground)

        let modes = ModeStore.loadAll(in: modesDir)
        let connected = modes.filter { ["polish", "edit-selection"].contains($0.id) }
        #expect(connected.count == 2)
        #expect(connected.allSatisfy { $0.enabled })
        #expect(connected.allSatisfy { $0.aiRewrite?.connection == connection.id })
        let examples = modes.filter { ["message", "email", "ai-prompt", "code", "markdown", "shell"].contains($0.id) }
        #expect(examples.count == 6)
        #expect(examples.allSatisfy { !$0.enabled })
        #expect(examples.allSatisfy { $0.aiRewrite?.connection == "" })
        #expect(try #require(modes.first { $0.id == "custom" }).aiRewrite?.connection == "")
    }

    @Test func connectingLeavesADeliberatelyDisabledLinkedHeadlineAlone() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        ModeStore.seedStarterFilesForTesting(in: modesDir)

        let repository = ConfigRepository(supportDir: supportDir, config: ConfigCache(supportDir: supportDir))
        try repository.upsertConnection(
            Connection(id: "existing", name: "Existing", provider: .gemini, model: "m", keyRef: "keyscribe.llm.existing"))
        var polish = try #require(ModeStore.loadAll(in: modesDir).first { $0.id == "polish" })
        polish.aiRewrite?.connection = "existing"
        polish.enabled = false
        try ModeStore.write(polish, to: modesDir)

        let model = makeModel(supportDir: supportDir, modesDir: modesDir)
        model.aiDraft = aiDraft(name: "Gemini Flash", provider: .gemini, model: "gemini-2.5-flash", apiKey: "secret")
        await model.createAIService()

        let newConnection = try #require(
            ConnectionStore.loadOrDefault(supportDir: supportDir).connections.first { $0.id != "existing" })
        let modes = ModeStore.loadAll(in: modesDir)
        let polishAfter = try #require(modes.first { $0.id == "polish" })
        #expect(!polishAfter.enabled)                                   // deliberate disable respected
        #expect(polishAfter.aiRewrite?.connection == "existing")        // not repointed to the new service
        let editSelection = try #require(modes.first { $0.id == "edit-selection" })
        #expect(editSelection.enabled)                                  // the unlinked headline is still wired
        #expect(editSelection.aiRewrite?.connection == newConnection.id)
    }

    @Test func connectingOnAFreshProfileMaterializesHeadlineModesAsSeeds() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        ModeStore.ensureSystemModes(in: modesDir)
        let model = makeModel(supportDir: supportDir, modesDir: modesDir)

        model.aiDraft = aiDraft(name: "Local", provider: .gemini, model: "gemini-2.5-flash", apiKey: "secret")
        await model.createAIService()

        let connection = try #require(ConnectionStore.loadOrDefault(supportDir: supportDir).connections.first)
        let modes = ModeStore.loadAll(in: modesDir)
        let headline = modes.filter { ["polish", "edit-selection"].contains($0.id) }
        #expect(headline.count == 2)
        #expect(headline.allSatisfy { $0.enabled })
        #expect(headline.allSatisfy { $0.seedId == $0.id })
        #expect(headline.allSatisfy { $0.aiRewrite?.connection == connection.id })
        #expect(modes.filter { ["message", "email", "code", "markdown", "shell", "ai-prompt", "ask-about-selection"].contains($0.id) }.isEmpty)
        #expect(model.step == .playground)
        let ledger = ModeStore.loadLedger(in: supportDir.appendingPathComponent("lkg", isDirectory: true))
        #expect(ledger?.entry("polish")?.fingerprint != nil)
        #expect(ledger?.entry("edit-selection")?.fingerprint != nil)
    }

    @Test func choosingAppleSpeechSelectsItWithoutDownloadingAndContinuesSetup() {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        var selected: String?
        var completed = 0
        var downloads = 0
        let model = FirstRunModel(
            download: { _, _ in downloads += 1 },
            selectEngine: { selected = $0 },
            repository: ConfigRepository(supportDir: supportDir, config: ConfigCache(supportDir: supportDir)), permits: { _ in true },
            onComplete: { completed += 1 })

        model.selectedEngineId = "apple"
        model.confirmModelChoice()

        #expect(selected == "apple")
        #expect(downloads == 0)
        #expect(!model.downloading)
        #expect(model.step == .permissions)
        #expect(completed == 0)
    }

    @Test func failedKeySaveDoesNotConnectModesOrFinish() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        ModeStore.seedStarterFilesForTesting(in: modesDir)
        var completed = 0
        let model = makeModel(
            supportDir: supportDir,
            modesDir: modesDir,
            saveAPIKey: { _, _ in false },
            onComplete: { completed += 1 })

        model.aiDraft = aiDraft(provider: .openai, model: "fixture-model", apiKey: "secret")
        await model.createAIService()

        #expect(completed == 0)
        #expect(model.aiSetupError == "Could not save the API key.")
        #expect(ConnectionStore.loadOrDefault(supportDir: supportDir).connections.isEmpty)
        let modes = ModeStore.loadAll(in: modesDir)
        #expect(modes.filter { $0.seedId != nil && $0.aiRewrite != nil }.allSatisfy { $0.aiRewrite?.connection == "" })
    }

    @Test func emptyAPIKeyDoesNotSaveOrTestConnection() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        ModeStore.seedStarterFilesForTesting(in: modesDir)
        var saveCalled = false
        var testCalled = false
        let model = makeModel(
            supportDir: supportDir,
            modesDir: modesDir,
            saveAPIKey: { _, _ in saveCalled = true; return true },
            testConnection: { _, _ in testCalled = true; return .passed })

        model.aiDraft = aiDraft(provider: .openai, model: "gpt-5.4-mini", apiKey: "   ")
        await model.createAIService()

        #expect(model.aiSetupError == "API key is required.")
        #expect(saveCalled == false)
        #expect(testCalled == false)
        #expect(ConnectionStore.loadOrDefault(supportDir: supportDir).connections.isEmpty)
    }

    @Test func choosingOpenAICompatibleKeepsAPIKeyAsDefaultCredential() {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        let model = makeModel(
            supportDir: supportDir,
            modesDir: supportDir.appendingPathComponent("modes", isDirectory: true))

        let escapeHatch = ConnectionPreset(
            id: "escape-hatch", name: "Escape Hatch", provider: .openaiCompatible,
            baseURL: nil, defaultModel: "", allowedAuthMethods: [.none, .apiKey, .tokenCommand])
        model.aiDraft = aiDraft(provider: .openai, model: "fixture-model")
        model.aiDraft.applyPreset(escapeHatch, updateDefaultName: true)

        #expect(model.aiProvider == .openaiCompatible)
        #expect(model.aiAuthMethod == .apiKey)
    }

    @Test func closingTheWizardMidTestDoesNotConnectOrEnableModes() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        ModeStore.seedStarterFilesForTesting(in: modesDir)

        let started = Signal(), release = Signal()
        var completed = 0
        var deletedKeyRef: String?
        var savedKeyRef: String?
        let model = makeModel(
            supportDir: supportDir,
            modesDir: modesDir,
            saveAPIKey: { ref, _ in savedKeyRef = ref; return true },
            deleteAPIKey: { deletedKeyRef = $0; return true },
            testConnection: { _, _ in started.fire(); await release.wait(); return .passed },
            onComplete: { completed += 1 })

        model.aiDraft = aiDraft(name: "Gemini", provider: .gemini, model: "gemini-2.5-flash", apiKey: "secret")

        model.connect()
        await started.wait()
        let task = model.setupTask  // capture before stopPolling nils it
        model.stopPolling()       // user closes the wizard → connect task cancelled
        release.fire()            // the test returns .passed after the cancel
        await task?.value

        #expect(completed == 0)
        #expect(model.step != .playground)
        #expect(deletedKeyRef == nil)
        #expect(savedKeyRef == nil)
        #expect(ConnectionStore.loadOrDefault(supportDir: supportDir).connections.isEmpty)
        let modes = ModeStore.loadAll(in: modesDir)
        #expect(modes.filter { $0.seedId != nil && $0.aiRewrite != nil }.allSatisfy { $0.aiRewrite?.connection == "" })
    }

    @Test func failedConnectionTestDoesNotPersistOrFinish() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        ModeStore.seedStarterFilesForTesting(in: modesDir)
        var completed = 0
        var deletedKeyRef: String?
        var savedKeyRef: String?
        let model = makeModel(
            supportDir: supportDir,
            modesDir: modesDir,
            saveAPIKey: { ref, _ in savedKeyRef = ref; return true },
            deleteAPIKey: { deletedKeyRef = $0; return true },
            testConnection: { _, _ in .failed("401 Unauthorized") },
            onComplete: { completed += 1 })

        model.aiDraft = aiDraft(name: "Gemini", provider: .gemini, model: "gemini-2.5-flash", apiKey: "bad-key")
        await model.createAIService()

        #expect(completed == 0)
        #expect(model.aiSetupError == "Connection test failed: 401 Unauthorized")
        #expect(deletedKeyRef == nil)
        #expect(savedKeyRef == nil)
        #expect(ConnectionStore.loadOrDefault(supportDir: supportDir).connections.isEmpty)
        let modes = ModeStore.loadAll(in: modesDir)
        #expect(modes.filter { $0.seedId != nil && $0.aiRewrite != nil }.allSatisfy { $0.aiRewrite?.connection == "" })
    }

    @Test func fetchingModelsSelectsFirstDiscoveredModelWhenCurrentModelIsBlank() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        let model = makeModel(
            supportDir: supportDir,
            modesDir: modesDir,
            listModels: { connection, apiKey in
                #expect(connection.provider == .openaiCompatible)
                #expect(connection.baseUrl == "http://127.0.0.1:11234/v1")
                #expect(apiKey == "secret")
                return ["qwen3", "llama"]
            })

        model.aiDraft = aiDraft(
            provider: .openaiCompatible, model: "", baseURL: "http://127.0.0.1:11234/v1", apiKey: "secret")
        await model.fetchAIModels()

        #expect(model.aiDraft.availableModels == ["qwen3", "llama"])
        #expect(model.aiModel == "qwen3")
        #expect(model.aiModelDiscoveryError == nil)
    }

    @Test(arguments: [true, false])
    func aModelListArrivingAfterTheServiceChangedIsDropped(succeeds: Bool) async {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        var changeService: () -> Void = {}
        let model = makeModel(
            supportDir: supportDir, modesDir: supportDir.appendingPathComponent("modes", isDirectory: true),
            listModels: { _, _ in
                changeService()
                guard succeeds else { throw URLError(.timedOut) }
                return ["only-on-old-server"]
            })
        model.aiDraft = aiDraft(provider: .openaiCompatible, model: "", baseURL: "http://old/v1", authMethod: .none)
        changeService = { model.aiDraft.baseURL = "http://new/v1" }
        defer { changeService = {} }

        await model.fetchAIModels()

        #expect(model.aiModel.isEmpty)
        #expect(model.aiDraft.availableModels.isEmpty)
        #expect(model.aiDraft.modelDiscoveryState == nil)
    }

    @Test func fetchingModelsCanUseOpenAICompatibleNoAuth() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        let model = makeModel(
            supportDir: supportDir,
            modesDir: modesDir,
            listModels: { connection, apiKey in
                #expect(connection.provider == .openaiCompatible)
                #expect(connection.authMethod == .none)
                #expect(connection.baseUrl == "http://127.0.0.1:11234/v1")
                #expect(apiKey == nil)
                return ["qwen3"]
            })

        model.aiDraft = aiDraft(
            provider: .openaiCompatible, model: "", baseURL: "http://127.0.0.1:11234/v1", authMethod: .none)
        await model.fetchAIModels()

        #expect(model.aiDraft.availableModels == ["qwen3"])
        #expect(model.aiModel == "qwen3")
        #expect(model.aiModelDiscoveryError == nil)
    }

    @Test func creatingOpenAICompatibleNoAuthDoesNotSaveKey() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        ModeStore.seedStarterFilesForTesting(in: modesDir)
        var saveCalled = false
        let model = makeModel(
            supportDir: supportDir,
            modesDir: modesDir,
            saveAPIKey: { _, _ in saveCalled = true; return false },
            testConnection: { connection, _ in
                #expect(connection.authMethod == .none)
                #expect(connection.baseUrl == "http://127.0.0.1:11234/v1")
                return .passed
            })

        model.aiDraft = aiDraft(
            name: "Local oMLX", provider: .openaiCompatible, model: "qwen3",
            baseURL: "http://127.0.0.1:11234/v1", authMethod: .none, apiKey: "ignored")
        await model.createAIService()

        let connection = try #require(ConnectionStore.loadOrDefault(supportDir: supportDir).connections.first)
        #expect(connection.authMethod == .none)
        #expect(connection.tokenCommand == nil)
        #expect(saveCalled == false)
        #expect(model.step == .playground)
    }

    @Test func creatingOpenAICompatibleTokenCommandPersistsCommandWithoutSavingKey() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        ModeStore.seedStarterFilesForTesting(in: modesDir)
        var saveCalled = false
        let model = makeModel(
            supportDir: supportDir,
            modesDir: modesDir,
            saveAPIKey: { _, _ in saveCalled = true; return false },
            testConnection: { connection, _ in
                #expect(connection.authMethod == .tokenCommand)
                #expect(connection.tokenCommand == "print-token")
                return .passed
            })

        model.aiDraft = aiDraft(
            name: "Token Proxy", provider: .openaiCompatible, model: "qwen3",
            baseURL: "http://127.0.0.1:11234/v1", authMethod: .tokenCommand, tokenCommand: "print-token")
        await model.createAIService()

        let connection = try #require(ConnectionStore.loadOrDefault(supportDir: supportDir).connections.first)
        #expect(connection.authMethod == .tokenCommand)
        #expect(connection.tokenCommand == "print-token")
        #expect(saveCalled == false)
        #expect(model.step == .playground)
    }

    @Test func creatingHostedProviderTokenCommandPersistsCommandWithoutSavingKey() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        ModeStore.seedStarterFilesForTesting(in: modesDir)
        var saveCalled = false
        let model = makeModel(
            supportDir: supportDir,
            modesDir: modesDir,
            saveAPIKey: { _, _ in saveCalled = true; return false },
            testConnection: { connection, _ in
                #expect(connection.provider == .openai)
                #expect(connection.authMethod == .tokenCommand)
                #expect(connection.tokenCommand == "print-token")
                return .passed
            })

        model.aiDraft = aiDraft(
            name: "OpenAI Proxy", provider: .openai, model: "gpt-5.4-mini",
            authMethod: .tokenCommand, apiKey: "ignored", tokenCommand: "print-token")
        await model.createAIService()

        let connection = try #require(ConnectionStore.loadOrDefault(supportDir: supportDir).connections.first)
        #expect(connection.authMethod == .tokenCommand)
        #expect(connection.tokenCommand == "print-token")
        #expect(saveCalled == false)
        #expect(model.step == .playground)
    }

    @Test func aServiceTheBuildRefusesIsNeverStoredTestedOrPersisted() async throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        ModeStore.seedStarterFilesForTesting(in: modesDir)
        var keychainTouched = false
        var tested = false
        let model = makeModel(
            supportDir: supportDir,
            modesDir: modesDir,
            permits: { _ in false },
            saveAPIKey: { _, _ in keychainTouched = true; return true },
            deleteAPIKey: { _ in keychainTouched = true; return true },
            testConnection: { _, _ in tested = true; return .passed })

        model.aiDraft = aiDraft(name: "Gemini", provider: .gemini, model: "gemini-2.5-flash", apiKey: "secret")
        await model.createAIService()

        #expect(model.aiSetupError == "This AI service isn't available in this app.")
        #expect(!keychainTouched)
        #expect(!tested)
        #expect(model.step != .playground)
        #expect(ConnectionStore.loadOrDefault(supportDir: supportDir).connections.isEmpty)
    }

    @Test func findingModelsForAServiceTheBuildRefusesNeverContactsIt() async {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        var listed = false
        let model = makeModel(
            supportDir: supportDir,
            modesDir: supportDir.appendingPathComponent("modes", isDirectory: true),
            permits: { _ in false },
            listModels: { _, _ in listed = true; return ["m"] })

        model.aiDraft = aiDraft(
            provider: .openaiCompatible, model: "", baseURL: "https://elsewhere.example.com/v1", apiKey: "secret")
        await model.fetchAIModels()

        #expect(!listed)
        #expect(model.aiModelDiscoveryError == "This AI service isn't available in this app.")
    }

    @Test func closingTheWizardMidDownloadDoesNotSwitchEngineOrAdvance() async {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-first-run-ai-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        let started = Signal()
        let release = Signal()
        var selected: String?
        let model = FirstRunModel(
            download: { _, _ in started.fire(); await release.wait() },
            selectEngine: { selected = $0 },
            repository: ConfigRepository(supportDir: supportDir, config: ConfigCache(supportDir: supportDir)), permits: { _ in true },
            onComplete: {})

        model.beginDownload()
        let task = model.downloadTask
        await started.wait()
        model.stopPolling()
        release.fire()
        await task?.value

        #expect(selected == nil)
        #expect(model.step != .permissions)
        #expect(model.downloading == false)
    }
}
