import Foundation

enum AutomationVerdict: Equatable, Sendable {
    case allowed, denied, needsAsking, unknown
}

enum AutomationConsent {
    struct Settled: Equatable, Sendable {
        var readable: [String] = []
        var refused: [String] = []
        var unanswered: [String] = []
        var neverAsked: [String] = []
    }

    static let checkDeadline: TimeInterval = 0.5
    static let answerDeadline: TimeInterval = 60
    private static let consentLock = NSLock()
    nonisolated(unsafe) private static var consentQueues: [String: DeadlineQueue] = [:]
    static let promptQueue = DeadlineQueue(label: "com.keyscribe.voice-commands.automation-prompt")

    private static func consentQueue(for bundleId: String) -> DeadlineQueue {
        consentLock.withLock {
            if let queue = consentQueues[bundleId] { return queue }
            let queue = DeadlineQueue(label: "com.keyscribe.voice-commands.automation-consent.\(bundleId)")
            consentQueues[bundleId] = queue
            return queue
        }
    }

    static func settle(
        _ bundleIds: [String], queue: DeadlineQueue? = nil, checkWithin: TimeInterval = checkDeadline,
        answerWithin: TimeInterval = answerDeadline, mayAsk: Bool = true,
        verdict: @escaping @Sendable (String, Bool) -> AutomationVerdict = AutomationConsent.verdict(of:asking:),
        willAsk: @Sendable (String) async -> Void = { _ in }
    ) async -> Settled {
        var settled = Settled()
        for bundleId in bundleIds {
            let queue = queue ?? consentQueue(for: bundleId)
            var answer = await queue.run(within: checkWithin) { verdict(bundleId, false) }
            if mayAsk, case .finished(.needsAsking) = answer {
                await willAsk(bundleId)
                answer = await queue.run(within: answerWithin) { verdict(bundleId, true) }
            }
            switch answer {
            case .finished(.allowed): settled.readable.append(bundleId)
            case .finished(.unknown): mayAsk ? settled.readable.append(bundleId) : settled.unanswered.append(bundleId)
            case .finished(.denied): settled.refused.append(bundleId)
            case .finished(.needsAsking): mayAsk ? settled.unanswered.append(bundleId) : settled.neverAsked.append(bundleId)
            case .expired: settled.unanswered.append(bundleId)
            }
        }
        return settled
    }

    nonisolated static func verdict(of bundleId: String, asking: Bool) -> AutomationVerdict {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleId)
        switch AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, asking) {
        case noErr: return .allowed
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .needsAsking
        default: return .unknown
        }
    }
}
