import Foundation

public final class AgentSendAuthority: @unchecked Sendable {
    @TaskLocal public static var current: AgentSendAuthority?
    @TaskLocal public static var committing: AgentSendAuthority?

    private let lock = NSLock()
    private let deadline: ContinuousClock.Instant
    private var revoked = false

    public init(deadline: ContinuousClock.Instant) {
        self.deadline = deadline
    }

    public var isLive: Bool {
        lock.withLock { !revoked && ContinuousClock.now < deadline }
    }

    public func revoke() {
        lock.withLock { revoked = true }
    }
}
