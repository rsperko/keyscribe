import Foundation

public struct AgentSymbol: Hashable, Sendable {
    public var glyph: String
    public var colors: [String]
    public var darkColors: [String]?
    public var artwork: String?

    public init(glyph: String, colors: [String] = [], darkColors: [String]? = nil, artwork: String? = nil) {
        self.glyph = glyph
        self.colors = colors
        self.darkColors = darkColors
        self.artwork = artwork
    }
}

public struct AgentKind: Hashable, Sendable {
    public var id: String
    public var displayName: String
    public var connectorName: String
    public var reloadCommand: String?
    public var resumeCommand: String?
    public var symbol: AgentSymbol?

    public init(
        id: String, displayName: String, connectorName: String, reloadCommand: String? = nil, resumeCommand: String? = nil,
        symbol: AgentSymbol? = nil
    ) {
        self.symbol = symbol
        self.id = id
        self.displayName = displayName
        self.connectorName = connectorName
        self.reloadCommand = reloadCommand
        self.resumeCommand = resumeCommand
    }
}

public struct AgentSession: Equatable, Sendable {
    public var agent: String
    public var id: String
    public var pid: Int?
    public var cwd: String
    public var explicitName: String?
    public var state: AgentLiveState
    public var startedAt: Int?
    public var title: AgentTitle
    public var setup: String?
    public var host: AgentHostLocation?
    public var innerAgent: String?
    public var alias: String?
    public var prominence: AgentProminence

    public init(
        agent: String, id: String, pid: Int?, cwd: String, explicitName: String? = nil, state: AgentLiveState, startedAt: Int? = nil,
        title: AgentTitle = AgentTitle(), setup: String? = nil, host: AgentHostLocation? = nil, innerAgent: String? = nil,
        alias: String? = nil, prominence: AgentProminence = []
    ) {
        self.prominence = prominence
        self.alias = alias
        self.innerAgent = innerAgent
        self.host = host
        self.setup = setup
        self.agent = agent
        self.id = id
        self.pid = pid
        self.cwd = cwd
        self.explicitName = explicitName
        self.state = state
        self.startedAt = startedAt
        self.title = title
    }

    public var folder: String { Self.folder(cwd: cwd) }

    var nameBase: String { Self.nameBase(cwd: cwd, agent: agent) }

    static func nameBase(cwd: String, agent: String) -> String {
        let known = folder(cwd: cwd)
        return known.isEmpty ? agent : known
    }

    static func folder(cwd: String) -> String {
        let last = cwd.split(separator: "/").last.map(String.init) ?? ""
        return AgentHandles.base(forFolder: last).isEmpty ? "" : last
    }
}

public struct AgentHostLocation: Hashable, Sendable {
    public var host: String
    public var instance: String
    public var native: String

    public init(host: String, instance: String, native: String) {
        self.host = host
        self.instance = instance
        self.native = native
    }

    public var conversationKey: String {
        native.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "@", with: "%40") + "@" + instance
    }
}

public struct AgentTitle: Equatable, Sendable {
    public var explicitName: String?
    public var generatedTitle: String?

    public init(explicitName: String? = nil, generatedTitle: String? = nil) {
        self.explicitName = explicitName
        self.generatedTitle = generatedTitle
    }
}

public enum AgentSessionID {
    public static let separator: Character = ":"

    public static func make(agent: String, native: String) -> String {
        "\(agent)\(separator)\(native)"
    }

    public static func split(_ id: String) -> (agent: String, native: String)? {
        guard let at = id.firstIndex(of: separator), at != id.startIndex else { return nil }
        return (String(id[..<at]), String(id[id.index(after: at)...]))
    }

    public static func native(_ id: String) -> String { split(id)?.native ?? id }

    public static func agent(of id: String) -> String? { split(id)?.agent }
}
