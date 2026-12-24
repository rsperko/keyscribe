import Foundation
import TOMLKit

public struct Connection: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var provider: Provider
    public var model: String
    public var keyRef: String
    public var baseUrl: String?
    public var authMethod: AuthMethod
    public var tokenCommand: String?
    public var params: Params
    public var wireAPI: WireAPI

    public enum Provider: String, Codable, Sendable, CaseIterable {
        case openai, anthropic, gemini
        case openaiCompatible = "openai_compatible"

        public var defaultParams: Params { Params() }
    }

    public enum AuthMethod: String, Codable, Sendable {
        case apiKey = "api_key"
        case tokenCommand = "token_command"
        case none
    }

    public enum WireAPI: String, Codable, Sendable {
        case auto
        case chatCompletions = "chat_completions"
        case responses
    }

    public struct Params: Codable, Equatable, Sendable {
        public static let minimumMaxTokens = 256

        public var temperature: Double
        public var maxTokens: Int
        public var reasoning: ReasoningPreference
        public var outputCeiling: Int?
        enum CodingKeys: String, CodingKey {
            case temperature, reasoning
            case maxTokens = "max_tokens"
            case outputCeiling = "output_ceiling"
            case legacyReasoningEffort = "reasoning_effort"
            case legacyGeminiThinkingLevel = "gemini_thinking_level"
        }
        public init(
            temperature: Double = 0.2, maxTokens: Int = 2048,
            reasoning: ReasoningPreference = .lowestAvailable, outputCeiling: Int? = nil
        ) {
            self.temperature = temperature
            self.maxTokens = maxTokens
            self.reasoning = reasoning
            self.outputCeiling = outputCeiling
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.2
            maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? 2048
            outputCeiling = try c.decodeIfPresent(Int.self, forKey: .outputCeiling)
            let stored = try c.decodeIfPresent(ReasoningPreference.self, forKey: .reasoning)
            let effort = ReasoningPreference(legacyEffort: try c.decodeIfPresent(String.self, forKey: .legacyReasoningEffort))
            let gemini = ReasoningPreference(
                legacyGeminiLevel: try c.decodeIfPresent(String.self, forKey: .legacyGeminiThinkingLevel))
            reasoning = stored ?? effort ?? gemini ?? .lowestAvailable
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(temperature, forKey: .temperature)
            try c.encode(maxTokens, forKey: .maxTokens)
            try c.encode(reasoning, forKey: .reasoning)
            try c.encodeIfPresent(outputCeiling, forKey: .outputCeiling)
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, provider, model
        case keyRef = "key_ref"
        case baseUrl = "base_url"
        case authMethod = "auth_method"
        case tokenCommand = "token_command"
        case params, wireAPI = "wire_api"
    }

    public init(
        id: String, name: String, provider: Provider, model: String,
        keyRef: String, baseUrl: String? = nil, authMethod: AuthMethod? = nil,
        tokenCommand: String? = nil, params: Params? = nil, wireAPI: WireAPI = .auto
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.model = model
        self.keyRef = keyRef
        self.baseUrl = baseUrl
        self.authMethod = authMethod ?? (tokenCommand?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? .tokenCommand : .apiKey)
        self.tokenCommand = tokenCommand
        self.params = params ?? provider.defaultParams
        self.wireAPI = wireAPI
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        provider = try c.decode(Provider.self, forKey: .provider)
        model = try c.decode(String.self, forKey: .model)
        keyRef = try c.decode(String.self, forKey: .keyRef)
        baseUrl = try c.decodeIfPresent(String.self, forKey: .baseUrl)
        tokenCommand = try c.decodeIfPresent(String.self, forKey: .tokenCommand)
        authMethod = try c.decodeIfPresent(AuthMethod.self, forKey: .authMethod)
            ?? (tokenCommand?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? .tokenCommand : .apiKey)
        params = try c.decodeIfPresent(Params.self, forKey: .params) ?? provider.defaultParams
        wireAPI = try c.decodeIfPresent(WireAPI.self, forKey: .wireAPI) ?? .auto
    }
}

public extension Connection {
    func changesSpeechDestination(to updated: Connection) -> Bool {
        provider != updated.provider || speechBaseURL != updated.speechBaseURL
    }

    private var speechBaseURL: String {
        let raw = trimmedBaseURL(baseUrl).removingTrailingSlash
        guard let origin = normalizedOrigin(raw), let url = URLComponents(string: raw) else { return raw }
        return origin + url.percentEncodedPath + (url.percentEncodedQuery.map { "?" + $0 } ?? "")
    }

    func crossesCredentialBoundary(to updated: Connection) -> Bool {
        guard provider == updated.provider else { return true }
        guard provider == .openaiCompatible else { return false }
        let currentOrigin = normalizedOrigin(baseUrl)
        let updatedOrigin = normalizedOrigin(updated.baseUrl)
        // A base URL that won't parse to an origin can't be compared structurally — two *different*
        // unparseable endpoints both normalize to nil and would read as the same origin, reusing the key
        // across a real endpoint change. Fall back to the raw trimmed text so any change still crosses.
        if currentOrigin == nil || updatedOrigin == nil {
            return trimmedBaseURL(baseUrl) != trimmedBaseURL(updated.baseUrl)
        }
        return currentOrigin != updatedOrigin
    }

    private func trimmedBaseURL(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizedOrigin(_ value: String?) -> String? {
        guard let value, let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        let port = switch (scheme, url.port) {
        case ("https", 443), ("http", 80), (_, nil): ""
        case (_, let port?): ":\(port)"
        }
        return "\(scheme)://\(host)\(port)"
    }
}

extension Connection {
    // Structural misconfiguration detectable without a network call (unlike a wrong key, which only Test
    // Connection reveals). A missing key is NOT here — it's legitimate for a local/no-auth endpoint.
    // `notPermitted` is the one issue that isn't about the fields: the build's catalog does not offer this
    // service, so nothing typed here can resolve it. It is reported ONLY by `configIssue(permits:)` — the
    // bare `configIssue` stays purely structural so that asking "are these fields valid?" never depends on
    // which lineup the build ships. Everything that represents the build to the user or reaches the network
    // (status badges, Test/Find models, the rewrite and preconnect paths) takes that policy as a required
    // argument, and only the app's composition roots (and RewriteService's deprecated client-only initializer)
    // read AIServiceCatalog.permits.
    public enum ConfigIssue: Equatable, Sendable {
        case notPermitted
        case missingModel
        case invalidModel
        case missingBaseURL
        case invalidBaseURL
        case missingTokenCommand
        case invalidTokenCommand
    }

    public var configIssue: ConfigIssue? { configIssue(permits: { _ in true }) }

    public var lacksRewriteModel: Bool { configIssue == .missingModel }

    public func configIssue(permits: (Connection) -> Bool, hasSpeechModel: Bool = false) -> ConfigIssue? {
        guard permits(self) else { return .notPermitted }
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isEmpty { return hasSpeechModel ? endpointOrAuthIssue : .missingModel }
        if UserInputValidation.identifierIssue(model, required: true) != nil { return .invalidModel }
        return endpointOrAuthIssue
    }

    public func speechConfigIssue(permits: (Connection) -> Bool) -> ConfigIssue? {
        guard permits(self) else { return .notPermitted }
        return endpointOrAuthIssue
    }

    private var endpointOrAuthIssue: ConfigIssue? {
        if provider == .openaiCompatible {
            let baseURL = (baseUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if baseURL.isEmpty { return .missingBaseURL }
            if UserInputValidation.endpointIssue(baseURL) != nil { return .invalidBaseURL }
        }
        if authMethod == .tokenCommand {
            let command = (tokenCommand ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if command.isEmpty { return .missingTokenCommand }
            if UserInputValidation.identifierIssue(command, required: true) != nil { return .invalidTokenCommand }
        }
        return nil
    }
}

public struct ConnectionSet: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var connections: [Connection]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case connections = "connection"
    }

    public init(schemaVersion: Int = 1, connections: [Connection] = []) {
        self.schemaVersion = schemaVersion
        self.connections = connections
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        connections = try c.decodeIfPresent([Connection].self, forKey: .connections) ?? []
    }

    public func connection(id: String) -> Connection? {
        connections.first { $0.id == id }
    }
}

public enum ConnectionStore {
    public static let currentSchemaVersion = 1
    public static let fileName = "connections.toml"

    public static func decode(from toml: String) throws -> ConnectionSet {
        try ConfigDecode.table(toml, supportedVersion: currentSchemaVersion) {
            try TOMLDecoder().decode(ConnectionSet.self, from: $0)
        }
    }

    public static func unknownKeys(in toml: String) -> [UnknownConfigKey] {
        ConfigKeyCheck.unknownKeys(ConnectionSet.self, in: toml, supportedVersion: currentSchemaVersion)
    }

    public static func load(supportDir: URL) -> ConfigLoad<ConnectionSet> {
        .read(supportDir.appendingPathComponent(fileName), decode: decode)
    }

    public static func loadOrDefault(supportDir: URL) -> ConnectionSet {
        if case .loaded(let set) = load(supportDir: supportDir) { return set }
        return ConnectionSet()
    }

    public static func write(_ set: ConnectionSet, to supportDir: URL) throws {
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try ConfigEncode.toml(set).write(
            to: supportDir.appendingPathComponent(fileName), atomically: true, encoding: .utf8)
    }

    public static func newID(for name: String, existing: [String]) -> String {
        let words = name.lowercased().split { !$0.isLetter && !$0.isNumber }
        let base = words.map(String.init).joined(separator: "-").isEmpty
            ? "connection"
            : words.map(String.init).joined(separator: "-")
        let used = Set(existing)
        var candidate = base
        var suffix = 2
        while used.contains(candidate) {
            candidate = "\(base)-\(suffix)"
            suffix += 1
        }
        return candidate
    }
}
