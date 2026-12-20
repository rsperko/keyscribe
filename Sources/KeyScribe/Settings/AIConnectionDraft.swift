import Foundation
import KeyScribeKit

enum ConnectionTestState: Equatable {
    case testing
    case passed
    case failed(String)
}

enum ModelDiscoveryState: Equatable {
    case loading
    case loaded
    case failed(String)
}

struct ModelReasoningCatalog: Equatable {
    var endpoint: String
    var models: [String: ModelReasoningSupport]

    init(endpoint: String, models: [String: ModelReasoningSupport]) {
        self.endpoint = endpoint
        self.models = models
    }

    init(for connection: Connection, models: [String: ModelReasoningSupport]) {
        self.init(endpoint: Self.endpoint(provider: connection.provider, baseURL: connection.baseUrl ?? ""), models: models)
    }

    static func endpoint(provider: Connection.Provider, baseURL: String) -> String {
        let url = provider == .openaiCompatible ? baseURL.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return provider.rawValue + "\n" + url
    }
}

struct AIConnectionDraft: Equatable {
    // Kept per preset so an accidental Service flip is restorable within the editing session
    // (ui_components.md: never silently reset a dependent user value).
    struct ServiceValues: Equatable {
        var model: String
        var baseURL: String
        var authMethod: Connection.AuthMethod
        var tokenCommand: String
        var wireAPI: Connection.WireAPI
    }

    var name: String
    var provider: Connection.Provider
    var model: String
    var baseURL: String
    var authMethod: Connection.AuthMethod
    var apiKey: String
    var tokenCommand: String
    var wireAPI: Connection.WireAPI
    var availableModels: [String]
    var modelDiscoveryState: ModelDiscoveryState?
    // Stored, not derived from baseURL — a typed custom URL matching a hosted preset would otherwise
    // hide the very fields being edited.
    var presetId: String
    var stashedServiceValues: [String: ServiceValues] = [:]
    var params = Connection.Params()
    var modelReasoning: ModelReasoningCatalog?
    private var ceilingSource: String?

    init(
        name: String = AIServiceCatalog.defaultPreset.name,
        provider: Connection.Provider = AIServiceCatalog.defaultPreset.provider,
        model: String = AIServiceCatalog.defaultPreset.defaultModel,
        baseURL: String = AIServiceCatalog.defaultPreset.baseURL ?? "",
        authMethod: Connection.AuthMethod = AIServiceCatalog.defaultPreset.defaultAuthMethod,
        apiKey: String = "",
        tokenCommand: String = AIServiceCatalog.defaultPreset.defaultTokenCommand ?? "",
        wireAPI: Connection.WireAPI = AIServiceCatalog.defaultPreset.wireAPI,
        availableModels: [String] = [],
        modelDiscoveryState: ModelDiscoveryState? = nil
    ) {
        self.name = name
        self.provider = provider
        self.model = model
        self.baseURL = baseURL
        self.authMethod = authMethod
        self.apiKey = apiKey
        self.tokenCommand = tokenCommand
        self.wireAPI = wireAPI
        self.availableModels = availableModels
        self.modelDiscoveryState = modelDiscoveryState
        self.presetId = Self.derivePresetId(provider: provider, baseURL: baseURL, authMethod: authMethod)
    }

    // A connection at a hosted preset's URL with an auth method that preset doesn't offer (hand-edited
    // TOML) opens as Custom — presenting it as managed would hide the fields needed to fix it.
    static func derivePresetId(
        provider: Connection.Provider, baseURL: String, authMethod: Connection.AuthMethod,
        in presets: [ConnectionPreset] = AIServiceCatalog.all
    ) -> String {
        let match = ConnectionPreset.matching(
            provider: provider, baseURL: baseURL, authMethod: authMethod, in: presets)
        if match.isManaged, !match.allowedAuthMethods.contains(authMethod) { return ConnectionPreset.custom.id }
        return match.id
    }

    init(
        connection: Connection,
        apiKey: String = "",
        availableModels: [String] = [],
        modelDiscoveryState: ModelDiscoveryState? = nil
    ) {
        self.init(
            name: connection.name,
            provider: connection.provider,
            model: connection.model,
            baseURL: connection.baseUrl ?? "",
            authMethod: connection.authMethod,
            apiKey: apiKey,
            tokenCommand: connection.tokenCommand ?? "",
            wireAPI: connection.wireAPI,
            availableModels: availableModels,
            modelDiscoveryState: modelDiscoveryState)
        params = connection.params
        ceilingSource = ceilingIdentity
    }

    // Fetched details describe the models of one endpoint; once the draft points elsewhere they say nothing.
    private var currentModelReasoning: [String: ModelReasoningSupport] {
        guard let modelReasoning, modelReasoning.endpoint == endpointIdentity else { return [:] }
        return modelReasoning.models
    }

    var endpointIdentity: String {
        ModelReasoningCatalog.endpoint(provider: provider, baseURL: baseURL)
    }

    var outputCeiling: Int? {
        if !currentModelReasoning.isEmpty { return reasoningSupport?.maxOutputTokens }
        return ceilingIdentity == ceilingSource ? params.outputCeiling : nil
    }

    // A saved output ceiling was learned for one model on one service; carried to another it would cut off a
    // larger model's rewrites or overshoot a smaller one's limit.
    private var ceilingIdentity: String {
        [provider.rawValue, baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
         model.trimmingCharacters(in: .whitespacesAndNewlines)].joined(separator: "\n")
    }

    var reasoningSupport: ModelReasoningSupport? {
        currentModelReasoning[model.trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    var reasoningOptions: [ReasoningPreference] {
        ReasoningChoices.options(support: reasoningSupport, current: params.reasoning)
    }

    var outputRoomIssue: UserInputValidation.Issue? {
        params.maxTokens >= Connection.Params.minimumMaxTokens ? nil : .wholeNumberAtLeast(Connection.Params.minimumMaxTokens)
    }

    var effectiveAuthMethod: Connection.AuthMethod {
        if provider != .openaiCompatible, authMethod == .none { return .apiKey }
        return authMethod
    }

    var requestAPIKey: String? {
        guard effectiveAuthMethod == .apiKey else { return nil }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    var hasUnsavedAPIKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isFetchingModels: Bool {
        modelDiscoveryState == .loading
    }

    var modelDiscoveryError: String? {
        guard case .failed(let message) = modelDiscoveryState else { return nil }
        return message
    }

    // What the editor reports and enables: the draft's own fields plus whether this build offers the service
    // at all, since a refused endpoint must not look testable.
    private func draftIssue(permits: (Connection) -> Bool) -> Connection.ConfigIssue? {
        connection(id: "draft", keyRef: "draft").configIssue(permits: permits)
    }

    var canConnectForSetup: Bool {
        nameIssue == nil
            && modelIssue == nil
            && baseURLIssue == nil
            && tokenCommandIssue == nil
            && apiKeyIssue == nil
            && setupCredentialReady
    }

    var nameIssue: UserInputValidation.Issue? { UserInputValidation.nameIssue(name) }
    var modelIssue: UserInputValidation.Issue? { UserInputValidation.identifierIssue(model, required: true) }
    var baseURLIssue: UserInputValidation.Issue? {
        provider == .openaiCompatible ? UserInputValidation.endpointIssue(baseURL) : nil
    }
    var tokenCommandIssue: UserInputValidation.Issue? {
        effectiveAuthMethod == .tokenCommand ? UserInputValidation.identifierIssue(tokenCommand, required: true) : nil
    }
    var apiKeyIssue: UserInputValidation.Issue? { UserInputValidation.secretIssue(apiKey) }

    var canFetchModelsForSetup: Bool {
        setupCredentialReady
    }

    var setupModelFetchDisabledReason: String? {
        guard !isFetchingModels, !canFetchModelsForSetup else { return nil }
        return setupCredentialDisabledReason(action: "fetching models")
    }

    var setupCredentialReady: Bool {
        if provider == .openaiCompatible, baseURLIssue != nil { return false }
        switch effectiveAuthMethod {
        case .none:
            return true
        case .apiKey:
            return hasUnsavedAPIKey
        case .tokenCommand:
            return !tokenCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func setupCredentialDisabledReason(action: String) -> String? {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider == .openaiCompatible, base.isEmpty {
            return "Base URL is required before \(action)."
        }
        switch effectiveAuthMethod {
        case .none:
            return nil
        case .apiKey:
            return provider == .openaiCompatible
                ? "Enter an API key or choose No Auth before \(action)."
                : "API key is required before \(action)."
        case .tokenCommand:
            return "Token command is required before \(action)."
        }
    }

    func canFetchModelsInSettings(hasStoredKey: Bool, permits: (Connection) -> Bool) -> Bool {
        if hasUnsavedAPIKey { return false }
        if draftIssue(permits: permits) == .notPermitted { return false }
        switch provider {
        case .openaiCompatible:
            guard baseURLIssue == nil else { return false }
            switch effectiveAuthMethod {
            case .none:
                return true
            case .apiKey:
                return hasStoredKey
            case .tokenCommand:
                return !tokenCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        case .openai, .anthropic, .gemini:
            return hasStoredKey || effectiveAuthMethod == .tokenCommand
        }
    }

    func canTestInSettings(hasStoredKey: Bool, permits: (Connection) -> Bool) -> Bool {
        if hasUnsavedAPIKey || nameIssue != nil || modelIssue != nil || baseURLIssue != nil || tokenCommandIssue != nil || apiKeyIssue != nil || draftIssue(permits: permits) != nil { return false }
        switch provider {
        case .openaiCompatible:
            switch effectiveAuthMethod {
            case .none:
                return true
            case .apiKey:
                return hasStoredKey
            case .tokenCommand:
                return !tokenCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        case .openai, .anthropic, .gemini:
            return hasStoredKey || effectiveAuthMethod == .tokenCommand
        }
    }

    func modelFetchDisabledReasonInSettings(hasStoredKey: Bool, permits: (Connection) -> Bool) -> String? {
        guard !isFetchingModels, !canFetchModelsInSettings(hasStoredKey: hasStoredKey, permits: permits) else { return nil }
        if hasUnsavedAPIKey { return "Save the typed key before fetching models." }
        switch draftIssue(permits: permits) {
        case .notPermitted:
            return "This AI service isn't available in this app."
        case .missingBaseURL:
            return "Base URL is required before fetching models."
        case .invalidBaseURL:
            return UserInputValidation.endpointIssue(baseURL)?.message
        case .missingTokenCommand:
            return "Token command is required before fetching models."
        case .invalidTokenCommand:
            return UserInputValidation.identifierIssue(tokenCommand, required: true)?.message
        case .missingModel, .invalidModel, nil:
            break
        }
        if let baseURLIssue { return baseURLIssue.message }
        if provider == .openaiCompatible {
            if effectiveAuthMethod == .apiKey && !hasStoredKey {
                return "Save an API key or choose No Auth before fetching models."
            }
        } else if effectiveAuthMethod == .apiKey && !hasStoredKey {
            return "Save an API key before fetching models."
        }
        return nil
    }

    func testDisabledReasonInSettings(hasStoredKey: Bool, permits: (Connection) -> Bool) -> String? {
        if hasUnsavedAPIKey { return "Typed key is not saved yet." }
        switch draftIssue(permits: permits) {
        case .notPermitted:
            return "This AI service isn't available in this app."
        case .missingModel:
            return "Model ID is required."
        case .missingBaseURL:
            return "Base URL is required."
        case .invalidBaseURL:
            return UserInputValidation.endpointIssue(baseURL)?.message
        case .missingTokenCommand:
            return "Token command is required."
        case .invalidTokenCommand:
            return UserInputValidation.identifierIssue(tokenCommand, required: true)?.message
        case .invalidModel:
            return UserInputValidation.identifierIssue(model, required: true)?.message
        case nil:
            break
        }
        if let baseURLIssue { return baseURLIssue.message }
        if let modelIssue { return modelIssue.message }
        if let tokenCommandIssue { return tokenCommandIssue.message }
        if provider == .openaiCompatible {
            if effectiveAuthMethod == .apiKey && !hasStoredKey { return "Save an API key or choose No Auth." }
        } else if effectiveAuthMethod == .apiKey && !hasStoredKey {
            return "Save an API key before testing."
        }
        return nil
    }

    var selectedPreset: ConnectionPreset {
        ConnectionPreset.preset(id: presetId) ?? .custom
    }

    // Outgoing values are stashed and restored on switch-back, so an accidental flip destroys nothing.
    // The name follows the preset only while it still reads as a preset default (not user-typed).
    mutating func applyPreset(_ preset: ConnectionPreset, updateDefaultName: Bool) {
        guard preset.id != presetId else { return }
        stashedServiceValues[presetId] = ServiceValues(
            model: model, baseURL: baseURL, authMethod: authMethod, tokenCommand: tokenCommand, wireAPI: wireAPI)
        if updateDefaultName, ConnectionPreset.all.contains(where: { $0.name == name }) {
            name = preset.name
        }
        presetId = preset.id
        provider = preset.provider
        if let restored = stashedServiceValues[preset.id] {
            model = restored.model
            baseURL = restored.baseURL
            authMethod = restored.authMethod
            tokenCommand = restored.tokenCommand
            wireAPI = restored.wireAPI
        } else {
            model = preset.defaultModel
            baseURL = preset.baseURL ?? ""
            tokenCommand = preset.defaultTokenCommand ?? ""
            wireAPI = preset.wireAPI
        }
        // A disallowed token command survives on a non-managed preset (hand-edited TOML keeps its command);
        // any other disallowed method snaps to the preset's default.
        if !preset.allowedAuthMethods.contains(authMethod), preset.isManaged || authMethod != .tokenCommand {
            authMethod = preset.defaultAuthMethod
        }
        if authMethod != .tokenCommand, !preset.allowedAuthMethods.contains(.tokenCommand) {
            tokenCommand = ""
        }
        // A typed key belongs to the API-key flow only — carrying it into a no-auth/token-command preset
        // leaves hasUnsavedAPIKey blocking Test/fetch behind a hidden field.
        if authMethod != .apiKey { apiKey = "" }
        params.outputCeiling = nil
        resetModelDiscovery()
    }

    mutating func changeAuthMethod(
        to newMethod: Connection.AuthMethod, in presets: [ConnectionPreset] = AIServiceCatalog.all
    ) {
        authMethod = provider != .openaiCompatible && newMethod == .none ? .apiKey : newMethod
        if authMethod == .tokenCommand, tokenCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            tokenCommand = (ConnectionPreset.preset(id: presetId, in: presets) ?? .custom).defaultTokenCommand ?? ""
        }
        if authMethod != .tokenCommand { tokenCommand = "" }
        if authMethod != .apiKey { apiKey = "" }
        resetModelDiscovery()
    }

    mutating func applyFetchedModels(_ models: [String], reasoning: ModelReasoningCatalog? = nil) {
        availableModels = models
        modelReasoning = reasoning
        modelDiscoveryState = .loaded
        if !models.isEmpty, !models.contains(model.trimmingCharacters(in: .whitespacesAndNewlines)) {
            model = models[0]
        }
    }

    mutating func resetModelDiscovery() {
        availableModels = []
        modelReasoning = nil
        modelDiscoveryState = nil
    }

    func connection(id: String, keyRef: String) -> Connection {
        let command = tokenCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        var connection = Connection(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            provider: provider,
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            keyRef: keyRef,
            authMethod: effectiveAuthMethod,
            tokenCommand: effectiveAuthMethod == .tokenCommand && !command.isEmpty ? command : nil,
            params: params,
            wireAPI: wireAPI)
        connection.params.outputCeiling = outputCeiling
        if provider == .openaiCompatible {
            let trimmedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            connection.baseUrl = trimmedBaseURL.isEmpty ? nil : trimmedBaseURL
        }
        return connection
    }
}

func providerLabel(_ provider: Connection.Provider) -> String {
    switch provider {
    case .openai: "OpenAI"
    case .anthropic: "Anthropic"
    case .gemini: "Gemini"
    case .openaiCompatible: "OpenAI-compatible"
    }
}

// A hosted preset (OpenRouter/Groq/Mistral) reads as its own name rather than generic "OpenAI-compatible";
// a custom endpoint still reads "OpenAI-compatible". Mirrors the editor's rule so list and editor never
// name the same connection differently.
func serviceLabel(_ connection: Connection, in presets: [ConnectionPreset] = AIServiceCatalog.all) -> String {
    let presetId = AIConnectionDraft.derivePresetId(
        provider: connection.provider, baseURL: connection.baseUrl ?? "", authMethod: connection.authMethod,
        in: presets)
    let preset = ConnectionPreset.preset(id: presetId, in: presets) ?? .custom
    return preset.isManaged ? preset.name : providerLabel(connection.provider)
}
