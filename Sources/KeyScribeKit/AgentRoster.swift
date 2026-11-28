import Foundation

public struct AgentRoster: Equatable, Sendable {
    public enum Mark: Equatable, Sendable {
        case agent(name: String, id: String, letters: String, symbol: AgentSymbol? = nil)
        case host(String)

        public var letters: String? {
            guard case .agent(_, _, let letters, _) = self else { return nil }
            return letters
        }

        public var symbol: AgentSymbol? {
            guard case .agent(_, _, _, let symbol) = self else { return nil }
            return symbol
        }

        public var tint: Int {
            switch self {
            case .agent(_, let id, _, _), .host(let id): id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
            }
        }

        public var agentName: String? {
            guard case .agent(let name, _, _, _) = self else { return nil }
            return name
        }

        static func letters(for name: String, among names: Set<String>) -> String {
            let others = names.subtracting([name]).map { $0.lowercased() }
            let lower = name.lowercased()
            let length = (1...max(1, min(3, lower.count))).first { length in
                !others.contains { $0.hasPrefix(lower.prefix(length)) }
            } ?? min(2, lower.count)
            return String(name.prefix(length)).capitalized
        }
    }

    public struct Row: Equatable, Sendable {
        public let id: String
        public let number: Int
        public let name: String
        public let detail: String
        public let state: String
        public let available: Bool
        public let target: Bool
        public let app: String?
        public let mark: Mark?
        public let directory: String

        public var visibleState: String? { state == "Ready" ? nil : state }

        public var tooltip: String {
            [name, mark?.agentName, directory].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        }

        public init(
            id: String, number: Int, name: String, detail: String, state: String, available: Bool, target: Bool, app: String? = nil,
            mark: Mark? = nil, directory: String = ""
        ) {
            self.app = app
            self.mark = mark
            self.directory = directory
            self.id = id
            self.number = number
            self.name = name
            self.detail = detail
            self.state = state
            self.available = available
            self.target = target
        }
    }

    public let rows: [Row]
    public let namesAvailable: Bool
    public let disconnectedTarget: String?
    public let starting: String?

    public static let ended = "Ended"


    public init(
        frozen: [AgentConversation], live: [AgentConversation], focused: String?, namesAvailable: Bool = true,
        disconnected: [AgentConversation] = [], prompts: [String: AgentPrompt] = [:], starting: String? = nil,
        agentNames: [String: String] = [:], agentSymbols: [String: AgentSymbol] = [:], apps: [String: String] = [:]
    ) {
        self.namesAvailable = namesAvailable
        self.starting = starting
        disconnectedTarget = disconnected.first { $0.id == focused }?.handle
        let byId = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let mixedAgents = Set(frozen.map(\.agent)).count > 1
        let mixedHosts = Set(frozen.map { apps[$0.id] }).count > 1
        let agentName = { (agent: String) in agentNames[agent] ?? agent.capitalized }
        let shownNames = Set(frozen.map { agentName($0.agent) })
        rows = frozen.enumerated().map { index, conversation in
            let now = byId[conversation.id]
            let mark: Mark? = mixedAgents
                ? .agent(name: agentName(conversation.agent), id: conversation.agent,
                         letters: Mark.letters(for: agentName(conversation.agent), among: shownNames),
                         symbol: agentSymbols[conversation.agent])
                : mixedHosts ? apps[conversation.id].map(Mark.host) : nil
            return Row(
                id: conversation.id, number: index + 1, name: conversation.handle,
                detail: Self.detail(conversation),
                state: now.map { Self.stateLabel($0, prompt: prompts[$0.id]) } ?? Self.ended,
                available: now.map(Self.isAvailable) ?? false,
                target: conversation.id == focused, app: apps[conversation.id], mark: mark, directory: conversation.cwd)
        }
    }

    public var targetName: String? {
        rows.first(where: \.target)?.name ?? disconnectedTarget.map { "\($0), disconnected" } ?? starting
    }

    public static func isWaitingForInput(_ conversation: AgentConversation) -> Bool {
        switch conversation.state {
        case .waitingApproval, .waitingQuestion, .userDialog: true
        case .idle, .working, .disconnected: false
        }
    }

    public static func recordingOrder(
        _ conversations: [AgentConversation], lastUsed: [String: Date]
    ) -> [AgentConversation] {
        let alphabetical = conversations.sorted { $0.handle < $1.handle }
        let recency = { (conversation: AgentConversation) in
            max(lastUsed[conversation.id] ?? .distantPast, conversation.startedAt ?? .distantPast)
        }
        let recent = { (list: [AgentConversation]) in
            list.sorted {
                let (first, second) = (recency($0), recency($1))
                return first != second ? first > second : $0.handle < $1.handle
            }
        }
        return recent(alphabetical.filter(isWaitingForInput)) + recent(alphabetical.filter { !isWaitingForInput($0) })
    }

    public static func isAvailable(_ conversation: AgentConversation) -> Bool {
        conversation.reachable && conversation.state != .disconnected
    }

    public static func stateLabel(_ conversation: AgentConversation, prompt: AgentPrompt? = nil) -> String {
        guard conversation.reachable else { return "Not connected" }
        switch conversation.state.named(by: prompt) {
        case .idle: return "Ready"
        case .working: return "Working"
        case .waitingApproval: return "Waiting for approval"
        case .waitingQuestion: return "Waiting for an answer"
        case .userDialog: return "Dialog open"
        case .disconnected: return "Disconnected"
        }
    }

    private static func detail(_ conversation: AgentConversation) -> String {
        let project = URL(fileURLWithPath: conversation.cwd).lastPathComponent
        return AgentHandles.matchKey(project) == AgentHandles.matchKey(conversation.handle) ? "" : project
    }
}
