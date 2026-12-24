import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

// Lineup-agnostic by design: reference the catalog only through its contract members (defaultPreset,
// custom, all) or local fixtures, so a swapped downstream AIServiceCatalog stays green. Exact
// public-lineup pinning lives in AIServiceCatalogTests.
struct AIConnectionDraftTests {
    private let noAuthGateway = ConnectionPreset(
        id: "gateway-open", name: "Gateway (Open)", provider: .openaiCompatible,
        baseURL: "https://gateway.example.com/open/v1", defaultModel: "standard-model",
        allowedAuthMethods: [.none], defaultAuthMethod: Connection.AuthMethod.none)

    private let keyedGateway = ConnectionPreset(
        id: "gateway-keyed", name: "Gateway (Keyed)", provider: .openaiCompatible,
        baseURL: "https://gateway.example.com/keyed/v1", defaultModel: "standard-model",
        allowedAuthMethods: [.apiKey, .tokenCommand])

    private let commandGateway = ConnectionPreset(
        id: "gateway-command", name: "Gateway (Command)", provider: .openaiCompatible,
        baseURL: "https://gateway.example.com/command/v1", defaultModel: "standard-model",
        allowedAuthMethods: [.apiKey, .tokenCommand], defaultAuthMethod: .tokenCommand,
        defaultTokenCommand: "gateway-cli token mint")

    private let escapeHatch = ConnectionPreset(
        id: "escape-hatch", name: "Escape Hatch", provider: .openaiCompatible,
        baseURL: nil, defaultModel: "", allowedAuthMethods: [.none, .apiKey, .tokenCommand])

    private func fixtureDraft(
        name: String = "Fixture Service", provider: Connection.Provider = .openaiCompatible,
        model: String = "fixture-model", baseURL: String = "", authMethod: Connection.AuthMethod = .apiKey,
        apiKey: String = "", tokenCommand: String = ""
    ) -> AIConnectionDraft {
        AIConnectionDraft(
            name: name, provider: provider, model: model, baseURL: baseURL, authMethod: authMethod,
            apiKey: apiKey, tokenCommand: tokenCommand, wireAPI: .auto)
    }

    @Test func defaultDraftMirrorsTheCatalogDefaultPreset() {
        let draft = AIConnectionDraft()
        let preset = AIServiceCatalog.defaultPreset

        #expect(draft.name == preset.name)
        #expect(draft.provider == preset.provider)
        #expect(draft.model == preset.defaultModel)
        #expect(draft.baseURL == (preset.baseURL ?? ""))
        #expect(draft.authMethod == preset.defaultAuthMethod)
        #expect(draft.tokenCommand == (preset.defaultTokenCommand ?? ""))
        #expect(draft.selectedPreset.id == preset.id)
    }

    @Test func draftPreservesTheConfiguredWireAPI() {
        let stored = Connection(
            id: "gateway", name: "Gateway", provider: .openaiCompatible, model: "new-model",
            keyRef: "k", baseUrl: "https://gateway.example/v1", wireAPI: .responses)
        let draft = AIConnectionDraft(connection: stored)

        #expect(draft.wireAPI == .responses)
        #expect(draft.connection(id: stored.id, keyRef: stored.keyRef).wireAPI == .responses)
    }

    @Test func derivePresetIdKeepsAManagedPresetThatAllowsTheStoredAuth() {
        let lineup = [noAuthGateway, keyedGateway, ConnectionPreset.custom]

        #expect(AIConnectionDraft.derivePresetId(
            provider: .openaiCompatible, baseURL: "https://gateway.example.com/open/v1",
            authMethod: .none, in: lineup) == "gateway-open")
        #expect(AIConnectionDraft.derivePresetId(
            provider: .openaiCompatible, baseURL: "https://gateway.example.com/keyed/v1",
            authMethod: .tokenCommand, in: lineup) == "gateway-keyed")
        #expect(AIConnectionDraft.derivePresetId(
            provider: .openaiCompatible, baseURL: "https://gateway.example.com/open/v1",
            authMethod: .apiKey, in: lineup) == "custom")
    }

    @Test func derivePresetIdPicksTheEntryAcceptingTheAuthWhenPresetsShareAnEndpoint() {
        let openProxy = ConnectionPreset(
            id: "proxy-open", name: "Proxy", provider: .openaiCompatible,
            baseURL: "https://proxy.example.com/v1", defaultModel: "standard-model",
            allowedAuthMethods: [.none], defaultAuthMethod: Connection.AuthMethod.none)
        let authedProxy = ConnectionPreset(
            id: "proxy-authed", name: "Proxy (Authenticated)", provider: .openaiCompatible,
            baseURL: "https://proxy.example.com/v1", defaultModel: "standard-model",
            allowedAuthMethods: [.apiKey, .tokenCommand], defaultAuthMethod: .tokenCommand)
        let lineup = [openProxy, authedProxy]

        #expect(AIConnectionDraft.derivePresetId(
            provider: .openaiCompatible, baseURL: "https://proxy.example.com/v1",
            authMethod: Connection.AuthMethod.none, in: lineup) == "proxy-open")
        #expect(AIConnectionDraft.derivePresetId(
            provider: .openaiCompatible, baseURL: "https://proxy.example.com/v1",
            authMethod: .tokenCommand, in: lineup) == "proxy-authed")
        #expect(AIConnectionDraft.derivePresetId(
            provider: .openaiCompatible, baseURL: "https://proxy.example.com/v1",
            authMethod: .apiKey, in: lineup) == "proxy-authed")
    }

    @Test func draftOpensAStoredConnectionAtItsCatalogPreset() {
        let preset = AIServiceCatalog.defaultPreset
        let connection = Connection(
            id: "stored", name: preset.name, provider: preset.provider,
            model: preset.defaultModel, keyRef: "keyscribe.llm.stored",
            baseUrl: preset.baseURL, authMethod: preset.defaultAuthMethod,
            tokenCommand: preset.defaultTokenCommand)
        let draft = AIConnectionDraft(connection: connection)

        #expect(draft.selectedPreset.id == preset.id)
    }

    @Test func applyingANoAuthOnlyPresetSnapsToNoAuthAndDropsCredentials() {
        var draft = fixtureDraft(apiKey: "secret")

        draft.applyPreset(noAuthGateway, updateDefaultName: false)

        #expect(draft.authMethod == .none)
        #expect(draft.baseURL == "https://gateway.example.com/open/v1")
        #expect(draft.model == "standard-model")
        #expect(draft.tokenCommand.isEmpty)
        #expect(!draft.hasUnsavedAPIKey)
        #expect(draft.requestAPIKey == nil)
    }

    @Test func applyingAKeyOrCommandPresetPreservesTheAuthChoiceButNotTheCommand() {
        var fromCommand = fixtureDraft(
            baseURL: "https://self-hosted.example.com/v1", authMethod: .tokenCommand, tokenCommand: "print-token")
        fromCommand.applyPreset(keyedGateway, updateDefaultName: false)
        #expect(fromCommand.authMethod == .tokenCommand)
        #expect(fromCommand.tokenCommand.isEmpty)

        fromCommand.applyPreset(.custom, updateDefaultName: false)
        #expect(fromCommand.tokenCommand == "print-token")

        var fromNone = fixtureDraft(baseURL: "https://self-hosted.example.com/v1", authMethod: .none)
        fromNone.applyPreset(keyedGateway, updateDefaultName: false)
        #expect(fromNone.authMethod == keyedGateway.defaultAuthMethod)
    }

    @Test func applyingACommandDefaultPresetSeedsItsDefaultCommand() {
        var fromDisallowed = fixtureDraft(baseURL: "https://self-hosted.example.com/v1", authMethod: .none)
        fromDisallowed.apiKey = "stale-typed-key"
        fromDisallowed.applyPreset(commandGateway, updateDefaultName: false)
        #expect(fromDisallowed.authMethod == .tokenCommand)
        #expect(fromDisallowed.tokenCommand == "gateway-cli token mint")
        #expect(!fromDisallowed.hasUnsavedAPIKey)

        var fromKey = fixtureDraft(baseURL: "https://self-hosted.example.com/v1", apiKey: "secret")
        fromKey.applyPreset(commandGateway, updateDefaultName: false)
        #expect(fromKey.authMethod == .apiKey)
        #expect(fromKey.tokenCommand == "gateway-cli token mint")
        #expect(fromKey.apiKey == "secret")
    }

    @Test func switchingToCommandAuthReseedsThePresetDefaultWhenEmpty() {
        let lineup = [commandGateway, ConnectionPreset.custom]
        var draft = fixtureDraft(baseURL: "https://self-hosted.example.com/v1", apiKey: "secret")
        draft.applyPreset(commandGateway, updateDefaultName: false)

        draft.changeAuthMethod(to: .tokenCommand, in: lineup)
        #expect(draft.tokenCommand == "gateway-cli token mint")

        draft.tokenCommand = "my-own-command"
        draft.changeAuthMethod(to: .apiKey, in: lineup)
        #expect(draft.tokenCommand.isEmpty)

        draft.changeAuthMethod(to: .tokenCommand, in: lineup)
        #expect(draft.tokenCommand == "gateway-cli token mint")
    }

    @Test func onboardingKeepsAPIKeyAsTheOpenAICompatibleDefault() {
        var draft = fixtureDraft(name: AIServiceCatalog.defaultPreset.name, provider: .openai)

        draft.applyPreset(escapeHatch, updateDefaultName: true)

        #expect(draft.provider == .openaiCompatible)
        #expect(draft.authMethod == .apiKey)
        #expect(draft.name == escapeHatch.name)
    }

    @Test func settingsDefaultsOpenAICompatibleWithoutAStoredKeyToAPIKey() {
        var draft = fixtureDraft(name: "New AI Service", provider: .openai)

        draft.applyPreset(escapeHatch, updateDefaultName: false)

        #expect(draft.provider == .openaiCompatible)
        #expect(draft.authMethod == .apiKey)
        #expect(draft.name == "New AI Service")
    }

    @Test func setupReadinessAllowsOpenAICompatibleNoAuthWithBaseURLAndModel() {
        let draft = fixtureDraft(model: "qwen3", baseURL: "http://127.0.0.1:11234/v1", authMethod: .none)

        #expect(draft.canConnectForSetup)
        #expect(draft.requestAPIKey == nil)
    }

    @Test func setupReadinessExplainsMissingBaseURLBeforeFetchingModels() {
        let draft = fixtureDraft(model: "qwen3", baseURL: "", apiKey: "secret")

        #expect(!draft.canFetchModelsForSetup)
        #expect(draft.setupModelFetchDisabledReason == "Base URL is required before fetching models.")
    }

    @Test func settingsRequiresSavedKeyBeforeTestingAPIKeyConnections() {
        let draft = fixtureDraft(provider: .gemini, model: "gemini-2.5-flash")

        #expect(!draft.canTestInSettings(hasStoredKey: false, permits: { _ in true }))
        #expect(draft.testDisabledReasonInSettings(hasStoredKey: false, permits: { _ in true }) == "Save an API key before testing.")
        #expect(draft.canTestInSettings(hasStoredKey: true, permits: { _ in true }))
    }

    @Test func settingsDisablesTestAndModelFetchForAServiceTheBuildRefuses() {
        let draft = fixtureDraft(provider: .gemini, model: "gemini-2.5-flash")
        let refused: (Connection) -> Bool = { _ in false }
        let reason = "This AI service isn't available in this app."

        #expect(!draft.canTestInSettings(hasStoredKey: true, permits: refused))
        #expect(draft.testDisabledReasonInSettings(hasStoredKey: true, permits: refused) == reason)
        #expect(!draft.canFetchModelsInSettings(hasStoredKey: true, permits: refused))
        #expect(draft.modelFetchDisabledReasonInSettings(hasStoredKey: true, permits: refused) == reason)
    }

    private struct SettingsCheck {
        var label: String
        var draft: AIConnectionDraft
        var hasStoredKey = false
        var permitted = true
        var testReason: String?
        var fetchReason: String?

        var canTest: Bool { draft.canTestInSettings(hasStoredKey: hasStoredKey, permits: { _ in permitted }) }
        var canFetch: Bool { draft.canFetchModelsInSettings(hasStoredKey: hasStoredKey, permits: { _ in permitted }) }
        var shownTestReason: String? {
            draft.testDisabledReasonInSettings(hasStoredKey: hasStoredKey, permits: { _ in permitted })
        }
        var shownFetchReason: String? {
            draft.modelFetchDisabledReasonInSettings(hasStoredKey: hasStoredKey, permits: { _ in permitted })
        }
    }

    @Test func settingsTestAndModelFetchAgreeOnEveryServiceSetup() {
        let providers: [Connection.Provider] = [.openai, .anthropic, .gemini, .openaiCompatible]
        let methods: [Connection.AuthMethod] = [.none, .apiKey, .tokenCommand]
        for provider in providers {
            for method in methods {
                for baseURL in ["https://gateway.example.com/v1", "", "  ", "gateway", "https://user:pass@gateway.example.com"] {
                    for command in ["print-token", "", "  ", "print\ntoken"] {
                        for apiKey in ["", "  ", "sk-typed"] {
                            for hasStoredKey in [true, false] {
                                for permitted in [true, false] {
                                    let check = SettingsCheck(
                                        label: "\(provider) \(method) url=\(baseURL) command=\(command) typed=\(apiKey) stored=\(hasStoredKey) permitted=\(permitted)",
                                        draft: fixtureDraft(
                                            provider: provider, baseURL: baseURL, authMethod: method,
                                            apiKey: apiKey, tokenCommand: command),
                                        hasStoredKey: hasStoredKey, permitted: permitted)
                                    #expect(check.canTest == check.canFetch, "\(check.label)")
                                    #expect(check.canTest == (check.shownTestReason == nil), "\(check.label)")
                                    #expect(check.canFetch == (check.shownFetchReason == nil), "\(check.label)")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func settingsTestAndModelFetchExplainWhatEachSetupNeeds() {
        let url = "https://gateway.example.com/v1"
        let checks = [
            SettingsCheck(label: "no auth", draft: fixtureDraft(baseURL: url, authMethod: .none)),
            SettingsCheck(label: "saved key", draft: fixtureDraft(baseURL: url), hasStoredKey: true),
            SettingsCheck(label: "hosted saved key", draft: fixtureDraft(provider: .openai), hasStoredKey: true),
            SettingsCheck(label: "command", draft: fixtureDraft(baseURL: url, authMethod: .tokenCommand, tokenCommand: "print-token")),
            SettingsCheck(label: "hosted command", draft: fixtureDraft(provider: .anthropic, authMethod: .tokenCommand, tokenCommand: "print-token")),
            SettingsCheck(
                label: "saved key beside an oversized blank one",
                draft: fixtureDraft(
                    baseURL: url, apiKey: String(repeating: " ", count: UserInputValidation.secretLimit + 1)),
                hasStoredKey: true),
            SettingsCheck(
                label: "typed key", draft: fixtureDraft(baseURL: url, apiKey: "sk-typed"), hasStoredKey: true,
                testReason: "Typed key is not saved yet.", fetchReason: "Save the typed key before fetching models."),
            SettingsCheck(
                label: "missing key", draft: fixtureDraft(baseURL: url),
                testReason: "Save an API key or choose No Auth.",
                fetchReason: "Save an API key or choose No Auth before fetching models."),
            SettingsCheck(
                label: "hosted missing key", draft: fixtureDraft(provider: .gemini),
                testReason: "Save an API key before testing.", fetchReason: "Save an API key before fetching models."),
            SettingsCheck(
                label: "missing base URL", draft: fixtureDraft(), hasStoredKey: true,
                testReason: "Base URL is required.", fetchReason: "Base URL is required before fetching models."),
            SettingsCheck(
                label: "invalid base URL", draft: fixtureDraft(baseURL: "gateway"), hasStoredKey: true,
                testReason: "Enter a complete http or https URL.", fetchReason: "Enter a complete http or https URL."),
            SettingsCheck(
                label: "missing command", draft: fixtureDraft(baseURL: url, authMethod: .tokenCommand),
                testReason: "Token command is required.", fetchReason: "Token command is required before fetching models."),
            SettingsCheck(
                label: "hosted missing command", draft: fixtureDraft(provider: .openai, authMethod: .tokenCommand),
                testReason: "Token command is required.", fetchReason: "Token command is required before fetching models."),
            SettingsCheck(
                label: "invalid command",
                draft: fixtureDraft(baseURL: url, authMethod: .tokenCommand, tokenCommand: "print\ntoken"),
                testReason: "Use one line.", fetchReason: "Use one line."),
            SettingsCheck(
                label: "missing model", draft: fixtureDraft(model: "", baseURL: url, authMethod: .none),
                testReason: "Model ID is required."),
            SettingsCheck(
                label: "invalid model", draft: fixtureDraft(model: "one\ntwo", baseURL: url, authMethod: .none),
                testReason: "Use one line."),
            SettingsCheck(
                label: "missing model and base URL", draft: fixtureDraft(model: ""), hasStoredKey: true,
                testReason: "Model ID is required.", fetchReason: "Base URL is required before fetching models."),
            SettingsCheck(
                label: "missing model and command", draft: fixtureDraft(model: "", baseURL: url, authMethod: .tokenCommand),
                testReason: "Model ID is required.", fetchReason: "Token command is required before fetching models."),
            SettingsCheck(
                label: "missing name", draft: fixtureDraft(name: "", baseURL: url, authMethod: .none),
                testReason: "Service name is required."),
        ]
        for check in checks {
            #expect(check.shownTestReason == check.testReason, "\(check.label)")
            #expect(check.canTest == (check.testReason == nil), "\(check.label)")
            #expect(check.shownFetchReason == check.fetchReason, "\(check.label)")
            #expect(check.canFetch == (check.fetchReason == nil), "\(check.label)")
        }
    }

    @Test func settingsHidesTheModelFetchReasonWhileModelsLoad() {
        var draft = fixtureDraft(provider: .gemini)
        draft.modelDiscoveryState = .loading

        #expect(draft.modelFetchDisabledReasonInSettings(hasStoredKey: false, permits: { _ in true }) == nil)
    }

    @Test func setupRefusesABaseURLOrCommandItCannotUseAndSaysWhy() {
        let badURL = fixtureDraft(baseURL: "gateway", apiKey: "secret")
        #expect(!badURL.canFetchModelsForSetup)
        #expect(badURL.setupModelFetchDisabledReason == "Enter a complete http or https URL.")

        let badCommand = fixtureDraft(provider: .openai, authMethod: .tokenCommand, tokenCommand: "print\ntoken")
        #expect(!badCommand.canConnectForSetup)
        #expect(!badCommand.canFetchModelsForSetup)
        #expect(badCommand.setupModelFetchDisabledReason == "Use one line.")

        let badKey = fixtureDraft(provider: .openai, apiKey: "sk-\u{7}secret")
        #expect(!badKey.canConnectForSetup)
        #expect(!badKey.canFetchModelsForSetup)
        #expect(badKey.setupModelFetchDisabledReason == "Remove control characters.")
    }

    @Test func applyHostedPresetSeedsEndpointModelAndAPIKeyAuth() {
        var draft = fixtureDraft(name: AIServiceCatalog.defaultPreset.name, provider: .openai)

        draft.applyPreset(keyedGateway, updateDefaultName: true)

        #expect(draft.provider == .openaiCompatible)
        #expect(draft.baseURL == "https://gateway.example.com/keyed/v1")
        #expect(draft.model == "standard-model")
        #expect(draft.authMethod == .apiKey)
        #expect(draft.name == "Gateway (Keyed)")
        #expect(draft.presetId == keyedGateway.id)
    }

    @Test func hostedPresetIsConnectableInSetupWithOnlyAKey() {
        var draft = fixtureDraft()
        draft.applyPreset(keyedGateway, updateDefaultName: true)
        draft.changeAuthMethod(to: .apiKey)

        #expect(!draft.canConnectForSetup)
        draft.apiKey = "sk-secret"
        #expect(draft.canConnectForSetup)
        #expect(draft.presetId == keyedGateway.id)
    }

    @Test func applyPresetKeepsAUserTypedNameButFollowsPresetDefaults() {
        var custom = fixtureDraft(name: "My Rewriter", provider: .openai)
        custom.applyPreset(keyedGateway, updateDefaultName: true)
        #expect(custom.name == "My Rewriter")

        var defaulted = fixtureDraft(name: AIServiceCatalog.defaultPreset.name, provider: .openai)
        defaulted.applyPreset(keyedGateway, updateDefaultName: true)
        #expect(defaulted.name == "Gateway (Keyed)")
    }

    @Test func switchingBackToCustomClearsTheManagedEndpoint() {
        var draft = fixtureDraft()
        draft.applyPreset(keyedGateway, updateDefaultName: true)
        draft.applyPreset(.custom, updateDefaultName: true)

        #expect(draft.selectedPreset.isCustom)
        #expect(draft.baseURL.isEmpty)
        #expect(draft.provider == .openaiCompatible)
    }

    @Test func typingAHostedPresetURLIntoCustomStaysCustom() {
        let managedURL = AIServiceCatalog.all.first { $0.isManaged }?.baseURL
            ?? "https://gateway.example.com/keyed/v1"
        var draft = fixtureDraft(provider: .openai)
        draft.applyPreset(.custom, updateDefaultName: true)

        draft.baseURL = managedURL

        #expect(draft.selectedPreset.isCustom)
    }

    @Test func switchingServiceAndBackRestoresThePreviousEndpointModelAndAuth() {
        var draft = fixtureDraft(model: "qwen3", baseURL: "https://self-hosted.example.com/v1", authMethod: .none)
        #expect(draft.selectedPreset.isCustom)

        draft.applyPreset(keyedGateway, updateDefaultName: true)
        #expect(draft.baseURL == "https://gateway.example.com/keyed/v1")
        #expect(draft.model == "standard-model")

        draft.applyPreset(.custom, updateDefaultName: true)
        #expect(draft.model == "qwen3")
        #expect(draft.baseURL == "https://self-hosted.example.com/v1")
        #expect(draft.authMethod == .none)
    }

    @Test func reapplyingTheCurrentPresetChangesNothing() {
        var draft = AIConnectionDraft()
        draft.model = "custom-typed-model"

        draft.applyPreset(AIServiceCatalog.defaultPreset, updateDefaultName: true)

        #expect(draft.model == "custom-typed-model")
        #expect(draft.baseURL == (AIServiceCatalog.defaultPreset.baseURL ?? ""))
    }

    @Test func draftRoundTripsReasoningOutputRoomAndTemperature() {
        let stored = Connection(
            id: "o", name: "OpenAI", provider: .openai, model: "gpt-5.6-luna", keyRef: "k",
            params: .init(temperature: 0.7, maxTokens: 4096, reasoning: .level("xhigh"), outputCeiling: 16384))
        var draft = AIConnectionDraft(connection: stored)
        #expect(draft.connection(id: "o", keyRef: "k").params == stored.params)

        draft.params.reasoning = .lowestAvailable
        draft.params.maxTokens = 3000
        let edited = draft.connection(id: "o", keyRef: "k").params
        #expect(edited.reasoning == .lowestAvailable)
        #expect(edited.maxTokens == 3000)
        #expect(edited.temperature == 0.7)
    }

    @Test func switchingProviderKeepsTheChosenReasoning() {
        let geminiPreset = ConnectionPreset(
            id: "gemini-fixture", name: "Gemini Fixture", provider: .gemini, defaultModel: "gemini-model")
        let stored = Connection(
            id: "o", name: "OpenAI", provider: .openai, model: "gpt-5.6-luna", keyRef: "k",
            params: .init(reasoning: .level("high"), outputCeiling: 128_000))
        var toGemini = AIConnectionDraft(connection: stored)
        toGemini.applyPreset(geminiPreset, updateDefaultName: false)
        let params = toGemini.connection(id: "o", keyRef: "k").params
        #expect(params.reasoning == .level("high"))
        #expect(params.outputCeiling == nil)
    }

    @Test func aSavedCeilingFollowsOnlyTheModelAndServiceItWasLearnedFor() {
        let stored = Connection(
            id: "c", name: "Router", provider: .openaiCompatible, model: "small-model", keyRef: "k",
            baseUrl: "https://router.example/v1", params: .init(outputCeiling: 4096))
        let untouched = AIConnectionDraft(connection: stored)
        #expect(untouched.outputCeiling == 4096)
        #expect(untouched.connection(id: "c", keyRef: "k").params.outputCeiling == 4096)

        var newModel = AIConnectionDraft(connection: stored)
        newModel.model = "large-model"
        #expect(newModel.outputCeiling == nil)
        #expect(newModel.connection(id: "c", keyRef: "k").params.outputCeiling == nil)

        var newEndpoint = AIConnectionDraft(connection: stored)
        newEndpoint.baseURL = "https://other.example/v1"
        #expect(newEndpoint.connection(id: "c", keyRef: "k").params.outputCeiling == nil)
    }

    @Test func fetchedModelDetailsDescribeOnlyTheEndpointTheyCameFrom() {
        let stored = Connection(
            id: "c", name: "Router", provider: .openaiCompatible, model: "kimi", keyRef: "k",
            baseUrl: "https://router.example/v1", authMethod: Connection.AuthMethod.none)
        var draft = AIConnectionDraft(connection: stored)
        draft.modelReasoning = ModelReasoningCatalog(for: stored, models: [
            "kimi": ModelReasoningSupport(levels: ["low", "high"], canTurnOff: false, maxOutputTokens: 32768),
        ])
        #expect(draft.reasoningSupport != nil)
        #expect(draft.outputCeiling == 32768)

        draft.baseURL = "https://router.example/v2"
        #expect(draft.reasoningSupport == nil)
        #expect(draft.outputCeiling == nil)
        #expect(draft.reasoningOptions == [.lowestAvailable] + ReasoningPreference.levels.map(ReasoningPreference.level) + [.modelDefault])
        #expect(draft.connection(id: "c", keyRef: "k").params.outputCeiling == nil)
    }

    @Test func outputRoomBelowTheMinimumIsAnIssue() {
        var draft = AIConnectionDraft()
        #expect(draft.outputRoomIssue == nil)
        draft.params.maxTokens = 100
        #expect(draft.outputRoomIssue == .wholeNumberAtLeast(Connection.Params.minimumMaxTokens))
        #expect(UserInputValidation.outputRoomIssue("abc") != nil)
        #expect(UserInputValidation.outputRoomIssue(" 4096 ") == nil)
    }

    @Test(arguments: [("my-model", "my-model"), ("", "server-a"), ("  ", "server-a")])
    func fetchedModelsFillOnlyAnEmptyModel(current: String, expected: String) {
        var draft = AIConnectionDraft()
        draft.model = current
        draft.applyFetchedModels(["server-a", "server-b"])
        #expect(draft.model == expected)
        #expect(draft.availableModels == ["server-a", "server-b"])
    }

    @Test func pickerOffersOnlyListedLevelsWhenMetadataIsKnown() {
        var draft = AIConnectionDraft()
        draft.model = "moonshotai/kimi-k3"
        #expect(draft.reasoningOptions == [.lowestAvailable] + ReasoningPreference.levels.map(ReasoningPreference.level) + [.modelDefault])

        draft.applyFetchedModels(["moonshotai/kimi-k3"], reasoning: ModelReasoningCatalog(endpoint: draft.endpointIdentity, models: [
            "moonshotai/kimi-k3": ModelReasoningSupport(levels: ["low", "high", "max"], canTurnOff: false, maxOutputTokens: 32768),
        ]))
        #expect(draft.reasoningOptions == [.lowestAvailable, .level("low"), .level("high"), .level("max"), .modelDefault])
        #expect(draft.connection(id: "c", keyRef: "k").params.outputCeiling == 32768)

        draft.params.reasoning = .level("medium")
        #expect(draft.reasoningOptions.contains(.level("medium")))
        #expect(!ReasoningChoices.isListed(draft.params.reasoning, support: draft.reasoningSupport))
    }
}
