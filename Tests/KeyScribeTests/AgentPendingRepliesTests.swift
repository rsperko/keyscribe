import Foundation
import KeyScribeKit
import Testing
@testable import KeyScribeApp

@MainActor
struct AgentPendingRepliesTests {
    final class Queue {
        var collected: Set<String> = []
        var withdrawn: [String] = []
        func withdraw(_ id: String) -> Bool {
            withdrawn.append(id)
            return !collected.contains(id)
        }
    }

    enum Answer: Equatable, Sendable { case replied(String), late, gone, unsure }

    enum Kind: String, CaseIterable, Sendable { case keepsWaiting, ends }

    enum First: String, CaseIterable, Sendable {
        case reply, timeout, disconnectUncollected, disconnectCollected, cancelUncollected, cancelCollected
    }

    nonisolated static func read(_ event: AgentEvent) -> Answer? {
        switch event {
        case .submitted: .replied("submitted")
        case .refused(_, let reason, _): .replied(reason)
        case .checked(_, _, let report): .replied(report.promptBox ?? "")
        default: nil
        }
    }

    static func rule(_ kind: Kind) -> AgentPendingReplies.Interrupted<Answer> {
        switch kind {
        case .keepsWaiting: .keepsWaiting
        case .ends: .ends(uncollected: .gone, collected: .unsure)
        }
    }

    static func waiting(
        _ pending: AgentPendingReplies, _ id: String = "w1", session: String = "s1", timeout: Duration = .seconds(60),
        kind: Kind = .ends
    ) -> (Task<Answer, Never>, () -> Bool) {
        var sent = false
        let task = Task {
            await pending.wait(
                for: id, in: session, timeout: timeout, timedOut: Answer.late, cancelled: rule(kind), disconnected: rule(kind),
                send: { sent = true }, read: read)
        }
        return (task, { sent })
    }

    struct Expected: Equatable {
        var answer: Answer
        var withdrawn: [String]
        var lateReplyTaken: Bool
    }

    static func expected(_ kind: Kind, _ first: First) -> Expected {
        switch (first, kind) {
        case (.reply, _): Expected(answer: .replied("draft"), withdrawn: [], lateReplyTaken: false)
        case (.timeout, _): Expected(answer: .late, withdrawn: [], lateReplyTaken: false)
        case (_, .keepsWaiting): Expected(answer: .replied("submitted"), withdrawn: [], lateReplyTaken: true)
        case (.disconnectUncollected, .ends), (.cancelUncollected, .ends): Expected(answer: .gone, withdrawn: ["w1"], lateReplyTaken: false)
        case (.disconnectCollected, .ends), (.cancelCollected, .ends): Expected(answer: .unsure, withdrawn: ["w1"], lateReplyTaken: false)
        }
    }

    @Test(arguments: Kind.allCases, First.allCases)
    func eachWayAWaitCanEndSettlesItOnceAndWithdrawsOnlyWhenItsKindEnds(kind: Kind, first: First) async {
        let queue = Queue()
        let pending = AgentPendingReplies(withdraw: queue.withdraw)
        let (task, sent) = Self.waiting(pending, timeout: first == .timeout ? .milliseconds(20) : .seconds(60), kind: kind)
        await waitFor { sent() }
        if first == .disconnectCollected || first == .cancelCollected { queue.collected.insert("w1") }
        switch first {
        case .reply: #expect(pending.handle(.refused(request: "w1", reason: "draft")))
        case .timeout: _ = await task.value
        case .disconnectUncollected, .disconnectCollected: pending.withdraw(sessions: ["s1"])
        case .cancelUncollected, .cancelCollected:
            task.cancel()
            if kind == .ends { _ = await task.value } else { await waitFor(within: .milliseconds(100)) { false } }
        }
        let lateReplyTaken = pending.handle(.submitted(request: "w1", turn: ""))
        let answer = await task.value
        #expect(Expected(answer: answer, withdrawn: queue.withdrawn, lateReplyTaken: lateReplyTaken) == Self.expected(kind, first))
    }

    @Test func aReplyToAnotherRequestOrOfAKindTheRequestDoesNotReadLeavesItWaiting() async {
        let pending = AgentPendingReplies(withdraw: Queue().withdraw)
        let (task, sent) = Self.waiting(pending)
        await waitFor { sent() }
        #expect(!pending.handle(.submitted(request: "other", turn: "")))
        #expect(!pending.handle(.focused(request: "w1")))
        #expect(pending.handle(.submitted(request: "w1", turn: "")))
        #expect(await task.value == .replied("submitted"))
    }

    @Test func aCheckIsAnsweredByItsOwnIdNotTheRequestItChecks() async {
        let pending = AgentPendingReplies(withdraw: Queue().withdraw)
        let (task, sent) = Self.waiting(pending, "check-1")
        await waitFor { sent() }
        #expect(!pending.handle(.checked(request: "check-1", check: "c9", report: AgentDeliveryReport(state: .seen))))
        #expect(pending.handle(.checked(request: "r7", check: "check-1", report: AgentDeliveryReport(state: .seen, promptBox: "ready"))))
        #expect(await task.value == .replied("ready"))
    }

    @Test func disconnectingOneConversationLeavesAnothersRequestWaiting() async {
        let queue = Queue()
        let pending = AgentPendingReplies(withdraw: queue.withdraw)
        let (task, sent) = Self.waiting(pending, "w2", session: "s2")
        await waitFor { sent() }
        pending.withdraw(sessions: ["s1"])
        #expect(queue.withdrawn.isEmpty)
        #expect(pending.handle(.submitted(request: "w2", turn: "")))
        #expect(await task.value == .replied("submitted"))
    }

    @Test(arguments: Kind.allCases)
    func aWaitCancelledBeforeItStartsIsSentOnlyWhenItsKindKeepsWaiting(kind: Kind) async {
        let pending = AgentPendingReplies(withdraw: Queue().withdraw)
        var sent = false
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await pending.wait(
                for: "w1", in: "s1", timeout: .seconds(60), timedOut: Answer.late, cancelled: Self.rule(kind), disconnected: Self.rule(kind),
                send: { sent = true }, read: Self.read)
        }
        if kind == .keepsWaiting {
            await waitFor { sent }
            #expect(pending.handle(.submitted(request: "w1", turn: "")))
            #expect(await task.value == .replied("submitted"))
        } else {
            #expect(await task.value == .gone)
            #expect(!sent)
        }
    }

    @Test func stoppingEndsEveryWaitAsTimedOutAndNoLaterWaitIsSent() async {
        let queue = Queue()
        let pending = AgentPendingReplies(withdraw: queue.withdraw)
        let (task, sent) = Self.waiting(pending, kind: .keepsWaiting)
        await waitFor { sent() }
        pending.stop()
        #expect(await task.value == .late)
        let (after, afterSent) = Self.waiting(pending, "w2")
        #expect(await after.value == .late)
        #expect(!afterSent())
        #expect(queue.withdrawn.isEmpty)
    }
}
