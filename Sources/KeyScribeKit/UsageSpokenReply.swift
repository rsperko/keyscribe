import Foundation

public struct UsageStepCheck: Equatable, Sendable {
    public let outcome: SpokenStepCheck.Outcome
    public let step: SpokenStepCheck.Step?
    public let outputs: [SpokenStepCheck.Output]
    public let shape: SpokenStepCheck.Shape?
    public let zeroShare: Double

    public init(_ check: SpokenStepCheck) {
        outcome = check.outcome
        step = check.step
        outputs = SpokenStepCheck.Output.allCases.filter(check.outputs.contains)
        shape = check.shape
        zeroShare = (check.zeroShare * 100).rounded() / 100
    }
}

public struct UsageSpokenReply: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case played, interrupted, failed, shownAsText
        case notRead(Unread)
    }

    public enum Unread: Equatable, Sendable, CaseIterable {
        case inFront, replaced, dictationStarted, cancelled, disconnected, stopped, notStarted, noText
    }

    public enum Route: Equatable, Sendable, CaseIterable { case gpuTail, cpuTail, other }

    public enum FollowUp: Equatable, Sendable {
        public enum Asked: Equatable, Sendable, CaseIterable { case clicked, spoken }

        case soundedWrong(Asked)
        case renderedAgain(UsageStepCheck?)
        case renderFailed(UsageStepCheck?)
    }

    public let id: UUID
    public let outcome: Outcome
    public let reader: SpokenAttempt.Reader?
    public let voice: ConfigRef?
    public let route: Route?
    public let fallback: SpokenFallback?
    public let renderMillis: Double?
    public let firstAudioMillis: Double?
    public let stepCheck: UsageStepCheck?
    public let summaryFailed: Bool

    private init(
        id: UUID, outcome: Outcome, reading: SpokenReading?, voice: ConfigRef?, route: Route?, firstAudioMillis: Double?,
        summaryFailed: Bool
    ) {
        let natural = reading?.reader == .natural
        self.id = id
        self.outcome = outcome
        reader = reading?.reader
        self.voice = natural ? voice : nil
        self.route = natural ? route : nil
        fallback = reading?.fallback
        renderMillis = reading?.renderMillis
        self.firstAudioMillis = firstAudioMillis
        stepCheck = reading?.stepCheck.map(UsageStepCheck.init)
        self.summaryFailed = summaryFailed
    }

    public static func notRead(id: UUID, _ why: Unread) -> UsageSpokenReply {
        UsageSpokenReply(id: id, outcome: .notRead(why), reading: nil, voice: nil, route: nil, firstAudioMillis: nil, summaryFailed: false)
    }

    public static func shownAsText(id: UUID, summaryFailed: Bool) -> UsageSpokenReply {
        UsageSpokenReply(
            id: id, outcome: .shownAsText, reading: nil, voice: nil, route: nil, firstAudioMillis: nil, summaryFailed: summaryFailed)
    }

    public static func heard(
        id: UUID, reading: SpokenReading?, voice: ConfigRef, route: Route, firstAudioMillis: Double, summaryFailed: Bool
    ) -> UsageSpokenReply {
        let outcome: Outcome = switch reading?.end {
        case .finished: .played
        case .failed: .failed
        case .interrupted, nil: .interrupted
        }
        return UsageSpokenReply(
            id: id, outcome: outcome, reading: reading, voice: voice, route: route, firstAudioMillis: firstAudioMillis,
            summaryFailed: summaryFailed)
    }
}
