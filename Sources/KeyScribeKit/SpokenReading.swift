import Foundation

public enum SpokenFallback: Equatable, Sendable {
    case notInstalled, stillFinishing, unusable(SpokenAudioCheck.Problem), emptyStep, busy, tooSlow, failed, couldNotPlay

    public var reason: String {
        switch self {
        case .notInstalled: "the natural voice isn\u{2019}t installed"
        case .stillFinishing: "the natural voice was still finishing earlier replies"
        case .unusable(let problem): "the natural voice made \(problem.rawValue)"
        case .emptyStep: "the natural voice returned an empty step result"
        case .busy: "the natural voice was still busy with earlier audio"
        case .tooSlow: "the natural voice took too long"
        case .failed: "the natural voice failed"
        case .couldNotPlay: "the audio couldn\u{2019}t be played"
        }
    }

    public static var allCases: [SpokenFallback] {
        [.notInstalled, .stillFinishing] + SpokenAudioCheck.Problem.allCases.map { .unusable($0) }
            + [.emptyStep, .busy, .tooSlow, .failed, .couldNotPlay]
    }
}

public struct SpokenReading: Equatable, Sendable {
    public enum End: Equatable, Sendable, CaseIterable { case finished, failed, interrupted }

    public enum Event: Equatable, Sendable {
        case naturalStarted(renderMillis: Double)
        case checked(SpokenStepCheck)
        case fellBack(SpokenFallback)
        case ended(End)
    }

    public private(set) var reader: SpokenAttempt.Reader?
    public private(set) var fallback: SpokenFallback?
    public private(set) var renderMillis: Double?
    public private(set) var end: End?
    private var checks: [SpokenStepCheck] = []

    public init() {}

    public var stepCheck: SpokenStepCheck? { SpokenStepCheck.combined(checks) }

    public mutating func apply(_ event: Event) {
        guard end == nil else { return }
        switch event {
        case .naturalStarted(let millis):
            guard reader == nil else { return }
            reader = .natural
            renderMillis = millis
        case .checked(let check):
            checks.append(check)
        case .fellBack(let why):
            guard fallback == nil else { return }
            fallback = why
            if reader == nil { reader = .macOS }
        case .ended(let end):
            self.end = end
        }
    }
}
