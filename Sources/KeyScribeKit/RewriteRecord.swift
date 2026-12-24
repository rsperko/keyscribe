import Foundation

public struct RewriteRecord: Sendable {
    public struct Request: Sendable {
        public let contextCategories: [String]
        public let prompt: String
        public let startedAt: DispatchTime

        public init(contextCategories: [String], prompt: String, startedAt: DispatchTime) {
            self.contextCategories = contextCategories
            self.prompt = prompt
            self.startedAt = startedAt
        }
    }

    public enum Ending: Equatable, Sendable {
        case unfinished
        case used(received: String, reasoning: ReasoningOutcome?)
        case fellBack(reason: String?, received: String?, cutOff: Bool)
        case skippedByUser(afterMs: Double)
        case skippedAtLimit
    }

    public let connection: Connection
    public let redaction: Bool
    public let issuedTokenCount: Int
    public var request: Request?
    public private(set) var ending: Ending = .unfinished

    public init(connection: Connection, redaction: Bool, issuedTokenCount: Int) {
        self.connection = connection
        self.redaction = redaction
        self.issuedTokenCount = issuedTokenCount
    }

    public mutating func settle(_ ending: Ending) -> Bool {
        guard self.ending == .unfinished, ending != .unfinished else { return false }
        self.ending = ending
        return true
    }

    public var cloudInvolved: Bool { request != nil }
    public var skippedAtLimit: Bool { ending == .skippedAtLimit }
    public var keptLocalText: Bool { usageResult == .fellBack || usageResult == .skipped }

    public var historyReason: String? {
        switch ending {
        case .fellBack(let reason, _, _): reason
        case .skippedAtLimit: "The recording limit stopped this dictation, so the rewrite was skipped."
        default: nil
        }
    }

    public var diagnosticsReason: String? {
        switch ending {
        case .skippedAtLimit: "recording limit"
        case .skippedByUser: "skipped by the user"
        default: historyReason
        }
    }

    public var skippedAfterMs: Double? {
        if case .skippedByUser(let milliseconds) = ending { milliseconds } else { nil }
    }

    public var usageResult: UsageTake.Rewrite.Result {
        switch ending {
        case .unfinished: .unfinished
        case .used: .used
        case .fellBack: .fellBack
        case .skippedByUser, .skippedAtLimit: .skipped
        }
    }

    public var received: String? {
        switch ending {
        case .used(let received, _): received
        case .fellBack(_, let received, _): received
        default: nil
        }
    }

    public var reasoning: ReasoningOutcome? {
        if case .used(_, let reasoning) = ending { reasoning } else { nil }
    }

    public var cutOff: Bool {
        if case .fellBack(_, _, let cutOff) = ending { cutOff } else { false }
    }
}
