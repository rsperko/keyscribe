import Foundation
import Testing
@testable import KeyScribeKit

// Stands in for a CoreML/MLX SDK call that ignores cancellation and runs to completion regardless.
// Blocks on a DEDICATED thread, never a cooperative-pool one: `Thread.sleep` inside a Task parks a pool
// thread, and enough of these running in parallel starve the very deadline timer under test — the test then
// fails for lack of a scheduler, not because the deadline misbehaved. Suspending on a continuation the
// detached thread resumes preserves what is being modelled (cancellation does not shorten it) without
// consuming the pool.
private func nonCooperativeBlock(until release: Latch) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        Thread.detachNewThread {
            let giveUp = SuspendingClock.now + .seconds(60)
            while !release.isSet, SuspendingClock.now < giveUp { Thread.sleep(forTimeInterval: 0.005) }
            continuation.resume()
        }
    }
}

private func nonCooperativeBlock(seconds: TimeInterval) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: seconds)
            continuation.resume()
        }
    }
}

private func untilCancelled() async {
    try? await Task.sleep(until: .now + .seconds(60), clock: .suspending)
}

private func eventually(_ condition: () async -> Bool) async -> Bool {
    let giveUp = SuspendingClock.now + .seconds(60)
    while !(await condition()) {
        guard SuspendingClock.now < giveUp else { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

struct DeadlineTests {
    @Test func injectedWaitUsesTheFixedWindowAndExpiresUnfinishedWork() async {
        let requested = Latch()
        let release = Latch()
        let window = Duration(secondsComponent: 12, attosecondsComponent: 123)
        let task = Task {
            try await runWithDeadline(duration: window, waitToExpire: { duration in
                #expect(duration == window)
                requested.set()
                await nonCooperativeBlock(until: release)
            }) {
                await untilCancelled()
            }
        }
        #expect(await eventually { requested.isSet })
        release.set()
        await #expect(throws: DeadlineExceeded.self) { try await task.value }
    }

    @Test func returnsResultWhenOperationFinishesInTime() async throws {
        let value = try await runWithDeadline(seconds: 60) { "done" }
        #expect(value == "done")
    }

    @Test func throwsAtDeadlineEvenWhenOperationIgnoresCancellation() async {
        let release = Latch()
        defer { release.set() }
        let start = SuspendingClock.now
        await #expect(throws: DeadlineExceeded.self) {
            try await runWithDeadline(seconds: 0.1) {
                await nonCooperativeBlock(until: release)
                return "late"
            }
        }
        #expect(SuspendingClock.now - start >= .milliseconds(100))
    }

    @Test func adoptsALateResultWithinTheGraceWindowButNotPastIt() async throws {
        let release = Latch()
        await #expect(throws: DeadlineExceeded.self) {
            try await runWithDeadline(seconds: 0.15) {
                await nonCooperativeBlock(until: release)
                return "adopted"
            }
        }
        release.set()
        let value = try await runWithDeadline(duration: .seconds(1), waitToExpire: { _ in await untilCancelled() }) {
            await nonCooperativeBlock(seconds: 0.3)
            return "adopted"
        }
        #expect(value == "adopted")
    }

    @Test func propagatesOperationError() async {
        struct Boom: Error {}
        await #expect(throws: Boom.self) {
            try await runWithDeadline(seconds: 60) { throw Boom() }
        }
    }

    @Test func cancelledTimerNeverResumesFailureAfterFastSuccess() async throws {
        for _ in 0..<200 {
            let value = try await runWithDeadline(duration: .seconds(1), waitToExpire: { _ in await untilCancelled() }) {
                await nonCooperativeBlock(seconds: 0.02)
                return "in-time"
            }
            #expect(value == "in-time")
        }
    }

    @Test func onSettledFiresAfterAbandonedOperationTrulyFinishes() async {
        let settled = Counter()
        let release = Latch()
        await #expect(throws: DeadlineExceeded.self) {
            try await runWithDeadline(seconds: 0.1) {
                await nonCooperativeBlock(until: release)
                return "late"
            } onSettled: {
                Task { await settled.bump() }
            }
        }
        #expect(await settled.value == 0)
        release.set()
        #expect(await eventually { await settled.value == 1 })
    }
}

private final class Latch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

private actor Counter {
    private(set) var value = 0
    func bump() { value += 1 }
}

struct SingleFlightDeadlineTests {
    @Test func runsAndReturns() async throws {
        let gate = SingleFlightDeadline()
        let value = try await gate.run(seconds: 60) { "done" }
        #expect(value == "done")
    }

    @Test func secondRunWhileFirstIsWedgedThrowsBusy() async {
        let gate = SingleFlightDeadline()
        let concurrent = Counter()
        let release = Latch()
        async let first: Void = {
            try? await gate.run(seconds: 0.1) {
                await concurrent.bump()
                await nonCooperativeBlock(until: release)
            }
        }()
        defer { release.set() }
        #expect(await eventually { await concurrent.value == 1 })
        await #expect(throws: SingleFlightDeadline.Busy.self) {
            try await gate.run(seconds: 0.1) {
                await concurrent.bump()
                return "second"
            }
        }
        release.set()
        _ = await first
        #expect(await concurrent.value == 1)
    }

    @Test func gateReopensAfterOperationSettles() async throws {
        let gate = SingleFlightDeadline()
        let release = Latch()
        defer { release.set() }
        await #expect(throws: DeadlineExceeded.self) {
            try await gate.run(seconds: 0.1) { await nonCooperativeBlock(until: release) }
        }
        await #expect(throws: SingleFlightDeadline.Busy.self) {
            try await gate.run(seconds: 60) { "while wedged" }
        }
        release.set()
        #expect(await eventually { await !gate.isBusy })
        let value = try await gate.run(seconds: 60) { "ok" }
        #expect(value == "ok")
    }

    @Test func backToBackRunsOnTheSameTaskNeverObserveBusy() async throws {
        let gate = SingleFlightDeadline()
        for i in 0..<2000 {
            let value = try await gate.run(seconds: 60) { i }
            #expect(value == i)
        }
    }

    @Test func reEntryAfterOperationErrorNeverObservesBusy() async throws {
        struct Boom: Error {}
        let gate = SingleFlightDeadline()
        for _ in 0..<500 {
            _ = try? await gate.run(seconds: 60) { throw Boom() }
            let value = try await gate.run(seconds: 60) { "ok" }
            #expect(value == "ok")
        }
    }

    @Test func reEntryAfterOperationThrownCancellationNeverObservesBusy() async throws {
        let gate = SingleFlightDeadline()
        for _ in 0..<500 {
            _ = try? await gate.run(seconds: 60) { throw CancellationError() }
            _ = try? await gate.run(seconds: 60) { throw DeadlineExceeded() }
            let value = try await gate.run(seconds: 60) { "ok" }
            #expect(value == "ok")
        }
    }

    @Test func aCancelledCallerNeverEntersTheGate() async {
        let gate = SingleFlightDeadline()
        let ran = Counter()
        let t = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await gate.run(seconds: 60) {
                await ran.bump()
                return "x"
            }
        }
        t.cancel()
        await #expect(throws: CancellationError.self) { _ = try await t.value }
        #expect(await ran.value == 0)
        #expect(await gate.isBusy == false)
    }
}
