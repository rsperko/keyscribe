public struct DataBoundary: Sendable {
    private enum TextDestination {
        case onThisMac
        case cloudRewrite
        case cloudAnswer

        var label: String {
            switch self {
            case .onThisMac: DataBoundary.onThisMacLabel
            case .cloudRewrite: "Cloud rewrite"
            case .cloudAnswer: "Cloud answer"
            }
        }
    }

    private static let localDevice = "this Mac"
    public static let onThisMacLabel = "On \(localDevice)"
    public static let redactionLabel = "Best-effort redaction"

    private let text: TextDestination
    private let redaction: Bool
    private let contextCategories: [String]
    private let replySummary: Bool
    private let sendsToAgent: Bool
    private let speechModel: String?

    public init(history entry: HistoryEntry) {
        text = entry.cloudInvolved ? (entry.outcome == .answered ? .cloudAnswer : .cloudRewrite) : .onThisMac
        redaction = entry.redaction
        contextCategories = entry.contextCategories
        replySummary = entry.spokenReply?.connection != nil
        sendsToAgent = false
        speechModel = entry.engine
    }

    public init(answering: Bool, redacted: Bool, contextCategories: [String]) {
        text = answering ? .cloudAnswer : .cloudRewrite
        redaction = redacted
        self.contextCategories = contextCategories
        replySummary = false
        sendsToAgent = false
        speechModel = nil
    }

    public init(mode: Mode) {
        text = mode.aiRewrite == nil ? .onThisMac : (mode.answersAloud ? .cloudAnswer : .cloudRewrite)
        redaction = mode.commands.privacy
        contextCategories = []
        replySummary = false
        sendsToAgent = mode.output == .agent
        speechModel = nil
    }

    public var contextLabels: [String] {
        contextCategories.compactMap { category in
            switch category {
            case "app": "App shared"
            case "preceding text": "Preceding text shared"
            default: nil
            }
        }
    }

    public var badges: [String] {
        var labels: [String] = []
        let redactedRequest = text != .onThisMac && redaction
        if text != .onThisMac {
            labels.append(text.label)
            if redactedRequest { labels.append(Self.redactionLabel) }
            labels.append(contentsOf: contextLabels)
        }
        if replySummary {
            labels.append("Reply summary")
            if !redactedRequest { labels.append(Self.redactionLabel) }
        }
        return labels.isEmpty ? [Self.onThisMacLabel] : labels
    }

    public var modeListLabel: String {
        guard sendsToAgent else { return text.label }
        return text == .onThisMac ? "Sends to agent" : "\(text.label), sends to agent"
    }

    public var templateRunsLabel: String {
        text == .onThisMac ? text.label : "Needs an AI service"
    }

    public static let localEditorLabel = "Stays on \(localDevice)"

    public func editorServiceLabel(_ name: String) -> String {
        let redactionSuffix = redaction ? ", \(Self.redactionLabel.lowercased()) on" : ""
        return "\(text.label) via \(name)\(redactionSuffix)"
    }

    public var speechLabel: String {
        let location = "On-device"
        return speechModel.map { "\(location) · \($0)" } ?? location
    }
}
