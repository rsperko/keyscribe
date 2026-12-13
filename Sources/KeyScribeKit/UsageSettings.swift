import Foundation

public struct UsageSettings: Equatable, Sendable {
    public enum Bucket: Equatable, Sendable, CaseIterable {
        case zero, oneToFive, sixToTwenty, overTwenty

        public init(_ count: Int) {
            switch count {
            case ..<1: self = .zero
            case 1...5: self = .oneToFive
            case 6...20: self = .sixToTwenty
            default: self = .overTwenty
            }
        }
    }

    public struct TriggerCount: Equatable, Sendable {
        public let trigger: UsageTake.Trigger
        public let count: Bucket
    }

    public struct SpokenReplies: Equatable, Sendable {
        public let enabled: Bool
        public let textOnly: Bool
        public let voice: ConfigRef
        public let service: ConfigRef?
    }

    public struct Counts: Equatable, Sendable {
        public let customModes: Bucket
        public let enabledBuiltInModes: Bucket
        public let rewriteModes: Bucket
        public let redactionModes: Bucket
        public let contextModes: Bucket
        public let connections: Bucket
        public let dictionaryEntries: Bucket
        public let replacements: Bucket
        public let sharedVocabularies: Bucket
    }

    public let historyEnabled: Bool
    public let historyDays: Int?
    public let features: [ConfigRef]
    public let spokenReplies: SpokenReplies
    public let agentHosts: [ConfigRef]
    public let triggers: [TriggerCount]
    public let counts: Counts

    public init(settings: Settings, config: ResolvedConfig, hosts registered: [AgentKind]) {
        let modes = config.modes
        let enabled = modes.filter(\.enabled)
        let rewriting = enabled.filter { $0.aiRewrite != nil }
        let connections = config.connections.connections
        let spoken = settings.agents.spokenResult
        historyEnabled = settings.history.enabled
        historyDays = HistoryRetention.presetDays.contains(settings.history.retentionDays) ? settings.history.retentionDays : nil
        features = Feature.allCases.filter(settings.features.isEnabled).map { ConfigRef($0) }
        spokenReplies = SpokenReplies(
            enabled: spoken.enabled, textOnly: spoken.textOnly, voice: ConfigRef(voiceOf: spoken),
            service: connections.first { $0.id == spoken.connection }.map { ConfigRef($0) })
        agentHosts = settings.agents.hosts.map { id in ConfigRef(registered.first { $0.id == id }, among: registered) }
        let keys = enabled.flatMap(\.triggerKeys).compactMap { key in
            (try? KeyDescriptor(parsing: key.key)).map { UsageTake.Trigger(pressStyle: key.effectivePressStyle, key: $0) }
        }
        triggers = PressStyle.allCases.flatMap { style in
            UsageTake.KeyKind.allCases.compactMap { kind in
                let trigger = UsageTake.Trigger(pressStyle: style, key: kind)
                let count = keys.filter { $0 == trigger }.count
                return count == 0 ? nil : TriggerCount(trigger: trigger, count: Bucket(count))
            }
        }
        counts = Counts(
            customModes: Bucket(modes.filter { ConfigRef($0) == .custom }.count),
            enabledBuiltInModes: Bucket(enabled.filter { ConfigRef($0) != .custom }.count),
            rewriteModes: Bucket(rewriting.count),
            redactionModes: Bucket(rewriting.filter(\.commands.privacy).count),
            contextModes: Bucket(rewriting.filter { $0.effectiveContext.app || $0.effectiveContext.precedingText }.count),
            connections: Bucket(connections.count),
            dictionaryEntries: Bucket(config.dictionary.words.count),
            replacements: Bucket(config.replacements.rules.count),
            sharedVocabularies: Bucket(config.shared.count))
    }
}
