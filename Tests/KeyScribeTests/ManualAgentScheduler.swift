import Foundation

final class ManualAgentScheduler: @unchecked Sendable {
    private struct Scheduled {
        let date: Date
        let queue: DispatchQueue
        let work: @Sendable () -> Void
    }

    private let lock = NSLock()
    private var time = Date(timeIntervalSinceReferenceDate: 0)
    private var scheduled: [Scheduled] = []

    var now: Date { lock.withLock { time } }
    var nextWake: Date? { lock.withLock { scheduled.map(\.date).min() } }

    func schedule(_ queue: DispatchQueue, at date: Date, _ work: @escaping @Sendable () -> Void) {
        lock.withLock { scheduled.append(Scheduled(date: date, queue: queue, work: work)) }
    }

    func schedule(_ queue: DispatchQueue, after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) {
        lock.withLock { scheduled.append(Scheduled(date: time.addingTimeInterval(seconds), queue: queue, work: work)) }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { time.addTimeInterval(seconds) }
        while let next = lock.withLock({ () -> Scheduled? in
            guard let index = scheduled.indices.min(by: { scheduled[$0].date < scheduled[$1].date }), scheduled[index].date <= time else { return nil }
            return scheduled.remove(at: index)
        }) {
            next.queue.sync(execute: next.work)
        }
    }
}
