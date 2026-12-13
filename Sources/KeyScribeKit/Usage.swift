import Foundation

public protocol UsageSink: Sendable {
    func record(_ event: UsageEvent) async
}

public struct ConfigRef: Hashable, Sendable {
    public let id: String

    public init(_ mode: Mode) { id = mode.id }
    public init(_ engine: any SpeechEngine) { id = engine.id }
    public init(_ connection: Connection) { id = connection.id }
    public init(model connection: Connection) { id = connection.model }
}

public enum UsageEvent: Equatable, Sendable {
    case take(UsageTake)
    case agentDelivery(take: UUID, UsageAgentDelivery)
    case commandResult(take: UUID, UsageCommandResult)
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
    public let command: UsageCommandResult?
    public let stoppedAtLimit: Bool

    public init(
        id: UUID, mode: Mode?, engine: any SpeechEngine, outcome: Outcome, audioSeconds: Double?,
        stageMillis: [DictationRecord.Stage: Double], rewrite: Rewrite?, insertion: Insertion?,
        agentDelivery: UsageAgentDelivery?, command: UsageCommandResult?, stoppedAtLimit: Bool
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
        self.command = command
        self.stoppedAtLimit = stoppedAtLimit
    }
}

public final class UsageChannel: Sendable {
    public static let bufferLimit = 256

    private let continuation: AsyncStream<UsageEvent>.Continuation

    public init(sink: any UsageSink, bufferLimit: Int = UsageChannel.bufferLimit) {
        let (events, continuation) = AsyncStream.makeStream(of: UsageEvent.self, bufferingPolicy: .bufferingNewest(bufferLimit))
        self.continuation = continuation
        Task {
            for await event in events { await sink.record(event) }
        }
    }

    deinit { continuation.finish() }

    public func send(_ event: UsageEvent) {
        continuation.yield(event)
    }
}
