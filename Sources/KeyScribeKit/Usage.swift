import Foundation
import Synchronization

public protocol UsageSink: Sendable {
    func record(_ event: UsageEvent) async
}

public struct ConfigRef: Hashable, Sendable {
    public enum Origin: Hashable, Sendable {
        case builtIn(String)
        case custom
    }

    public let origin: Origin

    public static let custom = ConfigRef(origin: .custom)

    private static let starterModeIds = Set(ModeStore.starterModes().map(\.id))

    init(origin: Origin) { self.origin = origin }

    public init(_ mode: Mode) {
        let shipped = mode.isSystem || (mode.seedId == mode.id && Self.starterModeIds.contains(mode.id))
        origin = shipped ? .builtIn(mode.id) : .custom
    }

    public init(_ engine: any SpeechEngine) {
        origin = SpeechModelCatalog.entry(for: engine.id).map { .builtIn($0.id) } ?? .custom
    }

    public init(_ feature: Feature) { origin = .builtIn(feature.id) }

    public init(voiceOf settings: SpokenResultSettings) { origin = .builtIn(SpokenVoices.resolved(settings.voice)) }

    public init(_ connection: Connection) {
        self.init(connection, lineup: AIServiceCatalog.all)
    }

    public init(model connection: Connection) {
        self.init(model: connection, lineup: AIServiceCatalog.all)
    }

    public init(_ agent: AgentKind?, among registered: [AgentKind]) {
        origin = agent.flatMap { registered.contains($0) ? .builtIn($0.id) : nil } ?? .custom
    }

    init(_ connection: Connection, lineup: [ConnectionPreset]) {
        origin = Self.service(of: connection, in: lineup).map { .builtIn($0.id) } ?? .custom
    }

    init(model connection: Connection, lineup: [ConnectionPreset]) {
        let shipped = Self.service(of: connection, in: lineup)?.defaultModel == connection.model
        origin = shipped ? .builtIn(connection.model) : .custom
    }

    private static func service(of connection: Connection, in lineup: [ConnectionPreset]) -> ConnectionPreset? {
        let redirected = connection.provider != .openaiCompatible && !ConnectionPreset.normalize(connection.baseUrl).isEmpty
        guard !redirected else { return nil }
        let preset = ConnectionPreset.matching(
            provider: connection.provider, baseURL: connection.baseUrl, authMethod: connection.authMethod, in: lineup)
        return lineup.contains(preset) && !preset.isCustom ? preset : nil
    }
}

public enum UsageEvent: Equatable, Sendable {
    public static let schemaVersion = 7

    case take(UsageTake)
    case agentDelivery(take: UUID, UsageAgentDelivery)
    case commandResult(take: UUID, UsageCommandResult)
    case settings(UsageSettings)
    case spokenReply(UsageSpokenReply)
    case spokenReplyFollowUp(reply: UUID, UsageSpokenReply.FollowUp)
    case dropped(Int)
}

public enum InputTransport: Equatable, Sendable, CaseIterable {
    case builtIn, usb, bluetooth, other
}

public enum UsageFailure: Equatable, Sendable, CaseIterable {
    case microphone, noAudio, captureLost, speechModel, transcription, busy, featureOff, accessibility
    case noConnection, selection, recordingLimit, rewrite, unrestoredToken, insertion, voiceCommand, agent
}

public enum UsageAgentDelivery: Equatable, Sendable, CaseIterable {
    case sent, sentWithDraft, queued, kept, notSent, uncertain, waiting
}

public enum UsageCommandResult: Equatable, Sendable, CaseIterable {
    case done, started, failed, needsChoice, cancelled

    public init?(_ outcome: HistoryEntry.Outcome) {
        switch outcome {
        case .command: self = .done
        case .commandStarted: self = .started
        case .commandFailed: self = .failed
        case .commandNeedsChoice: self = .needsChoice
        case .commandCancelled: self = .cancelled
        case .inserted, .copied, .localFallback, .failed, .rewrittenLater, .answered, .cancelled: return nil
        }
    }
}

public struct UsageTake: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case inserted, copied, localFallback, noSpeech, command, answered
        case failed(UsageFailure)
        case cancelled(afterRelease: Bool)
    }

    public struct Rewrite: Equatable, Sendable {
        public enum Result: Equatable, Sendable, CaseIterable { case used, fellBack, skipped, unfinished }

        public let connection: ConfigRef
        public let model: ConfigRef
        public let provider: Connection.Provider
        public let result: Result
        public let redaction: Bool
        public let issuedTokens: Int

        public init(_ connection: Connection, result: Result, redaction: Bool, issuedTokens: Int) {
            self.connection = ConfigRef(connection)
            self.model = ConfigRef(model: connection)
            self.provider = connection.provider
            self.result = result
            self.redaction = redaction
            self.issuedTokens = issuedTokens
        }
    }

    public enum KeyKind: Equatable, Sendable, CaseIterable {
        case modifier, chord, mouseButton

        public init(_ key: KeyDescriptor) {
            switch key {
            case .modifiers: self = .modifier
            case .chord: self = .chord
            case .mouseButton: self = .mouseButton
            }
        }
    }

    public struct Trigger: Equatable, Sendable {
        public let pressStyle: PressStyle
        public let key: KeyKind

        public init(pressStyle: PressStyle, key: KeyKind) {
            self.pressStyle = pressStyle
            self.key = key
        }

        public init(pressStyle: PressStyle, key: KeyDescriptor) {
            self.init(pressStyle: pressStyle, key: KeyKind(key))
        }
    }

    public struct Insertion: Equatable, Sendable {
        public let method: Mode.Insertion
        public let decision: InsertionDecision

        public init(method: Mode.Insertion, decision: InsertionDecision) {
            self.method = method
            self.decision = decision
        }
    }

    public let id: UUID
    public let mode: ConfigRef?
    public let output: Mode.Output?
    public let engine: ConfigRef
    public let outcome: Outcome
    public let audioSeconds: Double?
    public let stageMillis: [DictationRecord.Stage: Double]
    public let rewrite: Rewrite?
    public let insertion: Insertion?
    public let agentDelivery: UsageAgentDelivery?
    public let agent: ConfigRef?
    public let command: UsageCommandResult?
    public let stoppedAtLimit: Bool
    public let trigger: Trigger?
    public let modeChoice: ModeChoiceReason?
    public let inputTransport: InputTransport?

    public init(
        id: UUID, mode: Mode?, engine: any SpeechEngine, outcome: Outcome, audioSeconds: Double?,
        stageMillis: [DictationRecord.Stage: Double], rewrite: Rewrite?, insertion: Insertion?,
        agentDelivery: UsageAgentDelivery?, agent: ConfigRef?, command: UsageCommandResult?, stoppedAtLimit: Bool,
        trigger: Trigger?, modeChoice: ModeChoiceReason?, inputTransport: InputTransport?
    ) {
        self.id = id
        self.mode = mode.map(ConfigRef.init)
        self.output = mode?.output
        self.engine = ConfigRef(engine)
        self.outcome = outcome
        self.audioSeconds = audioSeconds
        self.stageMillis = stageMillis
        self.rewrite = rewrite
        self.insertion = insertion
        self.agentDelivery = agentDelivery
        self.agent = agent
        self.command = command
        self.stoppedAtLimit = stoppedAtLimit
        self.trigger = trigger
        self.modeChoice = modeChoice
        self.inputTransport = inputTransport
    }
}

public final class UsageChannel: Sendable {
    public static let bufferLimit = 256

    private final class Drops: Sendable {
        let count = Mutex(0)

        func drain() -> Int {
            count.withLock { count in
                defer { count = 0 }
                return count
            }
        }
    }

    private let continuation: AsyncStream<UsageEvent>.Continuation
    private let drops = Drops()

    public init(sink: any UsageSink, bufferLimit: Int = UsageChannel.bufferLimit) {
        let (events, continuation) = AsyncStream.makeStream(of: UsageEvent.self, bufferingPolicy: .bufferingNewest(bufferLimit))
        self.continuation = continuation
        Task { [drops] in
            for await event in events {
                let dropped = drops.drain()
                if dropped > 0 { await sink.record(.dropped(dropped)) }
                await sink.record(event)
            }
        }
    }

    deinit { continuation.finish() }

    public func send(_ event: UsageEvent) {
        if case .dropped = continuation.yield(event) { drops.count.withLock { $0 += 1 } }
    }
}
