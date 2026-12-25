import Foundation
import Testing
@testable import KeyScribeKit

struct AgentCommandQueueTests {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
    private func command(_ id: String) -> AgentCommand { .submit(id: id, expectedSession: "s1", text: "hello \(id)", expiresAt: .distantFuture) }
    private let quiet = AgentCommandQueue.activeWindow + 1
    private static let i1 = AgentCommandQueue.Holder(instance: "i1", connection: "i1")
    private static let c1 = AgentCommandQueue.Holder(instance: "i1", connection: "c1")

    @Test(arguments: [false, true])
    func aSharedProcessCommandOnlyAcceptsItsCurrentConnectorsTimelyAnswerAndIsNeverReplayed(rename: Bool) {
        var queue = AgentCommandQueue()
        let command: AgentCommand = rename ? .rename(id: "r", expectedSession: "s1", text: "New name", expiresAt: at(2))
            : .front(id: "r", expectedSession: "s1", expiresAt: at(2))
        let event: AgentEvent = rename ? .renamed(request: "r") : .fronted(request: "r", session: "s2")
        let other = AgentCommandQueue.Holder(instance: "i2", connection: "c1")
        queue.hello(session: "s1", instance: Self.c1.instance, connection: Self.c1.connection, at: t0)
        queue.hello(session: "s2", instance: other.instance, connection: other.connection, at: t0)
        let queued = queue.enqueue(command, for: "s1", on: Self.c1, at: t0)
        #expect(queued)
        let unsolicited = queue.accept(event, from: Self.c1, at: t0)
        #expect(!unsolicited)
        #expect(queue.poll(session: "s1", instance: Self.c1.instance, connection: Self.c1.connection, at: at(1)) == [command])
        let otherAnswer = queue.accept(event, from: other, at: at(1))
        #expect(!otherAnswer)
        var late = queue
        let lateAnswer = late.accept(event, from: Self.c1, at: at(2))
        #expect(!lateAnswer)
        let answer = queue.accept(event, from: Self.c1, at: at(1))
        #expect(answer)
        let repeated = queue.accept(event, from: Self.c1, at: at(1))
        #expect(!repeated)
        let next = queue.enqueue(command, for: "s1", on: Self.c1, at: at(1))
        #expect(next)
        #expect(queue.hello(session: "s1", instance: Self.c1.instance, connection: "c2", at: at(1)).map(\.command) == [command])
        let onOldConnection = queue.enqueue(command, for: "s1", on: Self.c1, at: at(1))
        #expect(!onOldConnection)
        #expect(queue.poll(session: "s1", instance: Self.c1.instance, connection: "c2", at: at(1)) == [])
    }

    @Test func aCommandWhoseReplyIsStillBeingWrittenIsNeverRequeuedAndItsAckClockStartsWhenTheWriteEnds() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        #expect(queue.poll(session: "s1", instance: "i1", connection: "i1", at: at(1)) == [command("r1")])
        queue.tick(at: at(9))
        #expect(queue.undeliverable(at: at(9)).isEmpty)
        #expect(queue.poll(session: "s1", instance: "i1", connection: "i1", at: at(9)) == [])
        queue.written([Self.i1: ["r1"]], at: at(10))
        queue.tick(at: at(10 + AgentCommandQueue.ackTimeout - 1))
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(10 + AgentCommandQueue.ackTimeout - 1)) == [])
        queue.tick(at: at(10 + AgentCommandQueue.ackTimeout + 1))
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(10 + AgentCommandQueue.ackTimeout + 1)) == [command("r1")])
    }

    enum WhileWriting: CaseIterable, Sendable { case written, cut, ack, ackTimeoutPasses, connectionGap, helloOnANewConnection, retire }

    @Test(arguments: WhileWriting.allCases, [false, true])
    func eachEventWhileAReplyIsBeingWrittenSettlesTheCommandOnce(_ event: WhileWriting, redelivery: Bool) {
        var queue = AgentCommandQueue(ackTimeout: 5)
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        var now = at(1)
        _ = queue.poll(session: "s1", instance: "i1", connection: "c1", at: now)
        if redelivery {
            queue.written([Self.c1: ["r1"]], at: now)
            now = at(7)
            queue.tick(at: now)
            #expect(queue.poll(session: "s1", instance: "i1", connection: "c1", at: now) == [command("r1")])
        }
        var refusals: [AgentCommandQueue.Refusal] = []
        switch event {
        case .written: queue.written([Self.c1: ["r1"]], at: now)
        case .cut: refusals = queue.cut([Self.c1: ["r1"]], at: now)
        case .ack: queue.ack("r1", instance: "i1", connection: "c1")
        case .ackTimeoutPasses: queue.tick(at: now.addingTimeInterval(60))
        case .connectionGap: refusals = queue.connectionGap(session: "s1", instance: "i1")
        case .helloOnANewConnection: refusals = queue.hello(session: "s1", instance: "i1", connection: "c2", at: now)
        case .retire: refusals = queue.retire()
        }
        let expected: [AgentCommandQueue.Refusal] = switch event {
        case .written, .ack, .ackTimeoutPasses: []
        case .cut: [.init(command: command("r1"), reason: .cut, handedOff: redelivery, instance: "i1")]
        case .connectionGap, .helloOnANewConnection: [.init(command: command("r1"), reason: .connectionGap, handedOff: true, instance: "i1")]
        case .retire: [.init(command: command("r1"), reason: .retired, handedOff: true)]
        }
        #expect(refusals == expected)
        #expect(queue.isSettled == (event != .written && event != .ackTimeoutPasses))
        if event == .ackTimeoutPasses {
            #expect(queue.nextDue(at: now) == nil)
            #expect(queue.poll(session: "s1", instance: "i1", connection: "c1", at: now.addingTimeInterval(60)) == [])
        }
    }

    enum Newer: CaseIterable, Sendable { case afterTheCut, beforeTheCut, deliveredBeforeTheCut }

    @Test(arguments: Newer.allCases)
    func aCutStateCommandNeverReplaysOverANewerOne(_ newer: Newer) {
        var queue = AgentCommandQueue(ackTimeout: 5)
        let quiet = AgentCommand.quiet(id: "q1", expectedSession: "s1")
        let admit = AgentCommand.admit(id: "a1", expectedSession: "s1")
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.enqueue(quiet, for: "s1", at: t0)
        _ = queue.poll(session: "s1", instance: "i1", connection: "c1", at: at(1))
        if newer != .afterTheCut { queue.enqueue(admit, for: "s1", at: at(1)) }
        if newer == .deliveredBeforeTheCut {
            #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(1)) == [admit])
            queue.ack("a1", instance: "i1", connection: "c1")
        }
        #expect(queue.cut([Self.c1: ["q1"]], at: at(1)).isEmpty)
        if newer == .afterTheCut { queue.enqueue(admit, for: "s1", at: at(2)) }
        if newer != .deliveredBeforeTheCut {
            #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(2)) == [admit])
            queue.ack("a1", instance: "i1", connection: "c1")
        }
        queue.tick(at: at(8))
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(8)) == [])
        #expect(queue.isSettled)
    }

    @Test func aCutStateCommandIsRetriedLikeOneWhoseAcknowledgmentNeverCameAndNeverStandsAsNotDelivered() {
        var queue = AgentCommandQueue(ackTimeout: 5)
        let admit = AgentCommand.admit(id: "a1", expectedSession: "s1")
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.enqueue(admit, for: "s1", at: t0)
        _ = queue.poll(session: "s1", instance: "i1", connection: "c1", at: at(1))
        #expect(queue.cut([Self.c1: ["a1"]], at: at(1)).isEmpty)
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(2)) == [])
        queue.tick(at: at(7))
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(7)) == [admit])
    }

    @Test func aConnectionGapWithdrawsEverythingTheSessionHadOutstanding() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        _ = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(1))
        queue.enqueue(command("r2"), for: "s1", at: at(1))
        queue.enqueue(.submit(id: "r3", expectedSession: "s2", text: "other", expiresAt: .distantFuture), for: "s2", at: at(1))

        let withdrawn = queue.connectionGap(session: "s1", instance: "i1")
        #expect(withdrawn.map(\.command.id).sorted() == ["r1", "r2"])
        #expect(withdrawn.allSatisfy { $0.reason == .connectionGap })
        #expect(withdrawn.first { $0.command.id == "r1" }?.handedOff == true)
        #expect(withdrawn.first { $0.command.id == "r2" }?.handedOff == false)

        queue.hello(session: "s1", instance: "i2", connection: "i2", at: at(2))
        #expect(queue.pollWhole(session: "s1", instance: "i2", connection: "i2", at: at(2)) == [])
        queue.tick(at: at(20))
        #expect(queue.pollWhole(session: "s1", instance: "i2", connection: "i2", at: at(20)) == [])
    }

    @Test func theQueueIsSettledOnlyWhenNoCommandWaitsToBeCollectedOrAcknowledged() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        #expect(queue.isSettled)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        #expect(!queue.isSettled)
        _ = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(1))
        #expect(!queue.isSettled)
        queue.ack("r1", instance: "i1", connection: "i1")
        #expect(queue.isSettled)
    }

    @Test(arguments: [
        AgentCommand.status(id: "c1", expectedSession: "s1", text: "\u{201C}docs\u{201D}"),
        .quiet(id: "c1", expectedSession: "s1"), .admit(id: "c1", expectedSession: "s1"),
    ])
    func aStateEveryConnectorOfAConversationKeepsReachesEachOfThem(_ state: AgentCommand) {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "plugin", connection: "plugin", at: t0)
        queue.hello(session: "s1", instance: "agent", connection: "agent", at: at(1))
        queue.enqueue(state, for: "s1", at: at(2))
        #expect(queue.pollWhole(session: "s1", instance: "plugin", connection: "plugin", at: at(3)) == [state])
        #expect(queue.pollWhole(session: "s1", instance: "agent", connection: "agent", at: at(3)) == [state])
        queue.ack("c1", instance: "plugin", connection: "plugin")
        queue.ack("c1", instance: "agent", connection: "agent")
        #expect(queue.isSettled)
        #expect(queue.undeliverable(at: at(60)).isEmpty)
    }

    @Test func aRequestForOneAnswerIsNeverHandedToTwoConnectorsOfAConversation() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "plugin", connection: "plugin", at: t0)
        queue.hello(session: "s1", instance: "agent", connection: "agent", at: at(1))
        queue.enqueue(command("r1"), for: "s1", at: at(2))
        #expect(queue.pollWhole(session: "s1", instance: "plugin", connection: "plugin", at: at(3)) == [])
        #expect(queue.pollWhole(session: "s1", instance: "agent", connection: "agent", at: at(3)) == [])
    }

    @Test func aStateQueuedBeforeAnyConnectorIsActiveGoesToTheFirstOneThatPolls() {
        var queue = AgentCommandQueue()
        let label = AgentCommand.status(id: "c1", expectedSession: "s1", text: "\u{201C}docs\u{201D}")
        queue.enqueue(label, for: "s1", at: t0)
        queue.hello(session: "s1", instance: "plugin", connection: "plugin", at: at(1))
        #expect(queue.pollWhole(session: "s1", instance: "plugin", connection: "plugin", at: at(1)) == [label])
    }

    @Test func onePollAnswerNeverOutgrowsWhatAConnectorAcceptsAndTheRestFollowWholeInOrder() throws {
        var queue = AgentCommandQueue()
        let big = String(repeating: "a", count: 200 * 1024)
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        queue.hello(session: "s2", instance: "i2", connection: "i1", at: t0)
        let sent = ["r1", "r2", "r3"].map { AgentCommand.submit(id: $0, expectedSession: "s1", text: big, expiresAt: .distantFuture) }
        let other = AgentCommand.submit(id: "r4", expectedSession: "s2", text: big, expiresAt: .distantFuture)
        for command in sent { queue.enqueue(command, for: "s1", at: t0) }
        queue.enqueue(other, for: "s2", at: t0)
        var received: [AgentCommand] = []
        for second in 1...4 {
            let answer = queue.poll([("s1", "i1"), ("s2", "i2")], connection: "i1", at: at(Double(second))).compactMap { $0 }.flatMap { $0 }
            #expect(try AgentBridgeCodec.encode(answer).count <= AgentBridgeCodec.answerLimit)
            received += answer
        }
        #expect(received.map(\.id) == ["r1", "r2", "r3", "r4"])
    }

    @Test func twoCommandsThatFillTheBudgetExactlyStillLeaveRoomForTheClosingBracket() throws {
        var queue = AgentCommandQueue()
        let empty = AgentBridgeCodec.encodedSize(.submit(id: "r1", expectedSession: "s1", text: "", expiresAt: .distantFuture))
        let half = String(repeating: "a", count: AgentBridgeCodec.answerLimit / 2 - empty)
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        for id in ["r1", "r2"] { queue.enqueue(.submit(id: id, expectedSession: "s1", text: half, expiresAt: .distantFuture), for: "s1", at: t0) }
        var received: [String] = []
        for second in 1...2 {
            let answer = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(Double(second))) ?? []
            #expect(try AgentBridgeCodec.encode(answer).count <= AgentBridgeCodec.answerLimit)
            received += answer.map(\.id)
        }
        #expect(received == ["r1", "r2"])
    }

    @Test func aQueuedCommandIsDeliveredToThePollingInstance() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        let r1 = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(1))
        #expect(r1 == [command("r1")])
        let r2 = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(2))
        #expect(r2 == [])
    }

    @Test func anAcknowledgedCommandIsNeverRedelivered() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        _ = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(1))
        queue.ack("r1", instance: "i1", connection: "i1")
        queue.tick(at: at(2 + AgentCommandQueue.ackTimeout))
        let r3 = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(3 + AgentCommandQueue.ackTimeout))
        #expect(r3 == [])
    }

    @Test func anUnacknowledgedCommandIsRedeliveredAfterTheTimeout() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        _ = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(1))
        queue.tick(at: at(1 + AgentCommandQueue.ackTimeout - 0.1))
        let r4 = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(1 + AgentCommandQueue.ackTimeout - 0.1))
        #expect(r4 == [])
        queue.tick(at: at(1 + AgentCommandQueue.ackTimeout + 0.1))
        let r5 = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(1 + AgentCommandQueue.ackTimeout + 0.2))
        #expect(r5 == [command("r1")])
    }

    @Test func aCommandAnotherInstanceCollectedIsNeverReplayedToTheNewOne() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "old", connection: "old", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        _ = queue.pollWhole(session: "s1", instance: "old", connection: "old", at: at(1))
        queue.hello(session: "s1", instance: "new", connection: "new", at: at(2))
        queue.tick(at: at(2 + AgentCommandQueue.ackTimeout))
        #expect(queue.pollWhole(session: "s1", instance: "new", connection: "new", at: at(1 + quiet)) == [])
        let later = queue.undeliverable(at: at(1 + quiet))
        #expect(later.map(\.command) == [command("r1")])
        #expect(later.map(\.handedOff) == [true])
    }

    @Test func aNewConnectionLeavesWhatTheOldOneCollectedUncertainAndKeepsTheRestForReview() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        _ = queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(1))
        queue.enqueue(command("r2"), for: "s1", instance: "i1", at: at(1))

        let withdrawn = queue.hello(session: "s1", instance: "i1", connection: "c2", at: at(2))
        #expect(withdrawn.map(\.command.id) == ["r1"])
        #expect(withdrawn.map(\.reason) == [.connectionGap])
        #expect(withdrawn.map(\.handedOff) == [true])
        queue.tick(at: at(3 + AgentCommandQueue.ackTimeout))
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "c2", at: at(3 + AgentCommandQueue.ackTimeout)) == [command("r2")])
    }

    @Test func aSupersededConnectionIsToldToRegisterAndKeepsNothingAlive() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.hello(session: "s1", instance: "i1", connection: "c2", at: at(1))
        #expect(queue.isCurrent(instance: "i1", connection: "c2"))
        #expect(!queue.isCurrent(instance: "i1", connection: "c1"))
        #expect(!queue.isCurrent(instance: "i9", connection: "c2"))
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(2)) == nil)
        queue.touch(instance: "i1", connection: "c1", at: at(quiet))
        #expect(!queue.isLive(session: "s1", at: at(1 + quiet)))
    }

    @Test func oneInstanceOfASessionIsLiveOnlyWhileItselfIsHeardFrom() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "plugin", connection: "c1", at: t0)
        queue.hello(session: "s1", instance: "inner", connection: "c2", at: at(quiet))
        #expect(queue.isLive(session: "s1", at: at(quiet)))
        #expect(queue.isLive(instance: "inner", at: at(quiet)))
        #expect(!queue.isLive(instance: "plugin", at: at(quiet)))
        #expect(!queue.isLive(instance: "never", at: t0))
        queue.touch(instance: "plugin", connection: "c1", at: at(quiet))
        #expect(queue.isLive(instance: "plugin", at: at(quiet)))
        queue.forget(session: "s1")
        #expect(!queue.isLive(instance: "plugin", at: at(quiet)))
    }

    @Test func aCommandPinnedToOneInstanceReachesItWhileAnotherInstanceSharesTheSession() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "plugin", connection: "c1", at: t0)
        queue.hello(session: "s1", instance: "inner", connection: "c2", at: t0)
        queue.enqueue(command("r1"), for: "s1", instance: "plugin", at: t0)
        #expect(queue.pollWhole(session: "s1", instance: "inner", connection: "c2", at: at(1)) == [])
        #expect(queue.pollWhole(session: "s1", instance: "plugin", connection: "c1", at: at(1)) == [command("r1")])
    }

    @Test func aTurnReportNamingMoreMessagesThanTheBoundKeepsTheNewest() throws {
        let names = (0..<(AgentBridgeCodec.acceptedLimit + 3)).map { String(format: "%016x", $0) }
        let json = #"{"op":"turnComplete","session":"s1","reason":"answer","answer":"done","accepted":["# + names.map { #"{"digest":"\#($0)"}"# }.joined(separator: ",") + "]}"
        guard case .turnComplete(_, _, _, let after, _) = try AgentBridgeCodec.decodeEvent(Data(json.utf8)) else { Issue.record("not a turn end"); return }
        #expect(after?.accepted?.count == AgentBridgeCodec.acceptedLimit)
        #expect(after?.accepted?.last?.digest == names.last)
    }

    @Test func retiringSomeInstancesWithdrawsOnlyTheirSessionsCommands() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.hello(session: "s2", instance: "i2", connection: "c2", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        queue.enqueue(.submit(id: "r2", expectedSession: "s2", text: "other", expiresAt: .distantFuture), for: "s2", at: t0)
        #expect(queue.retire(instances: ["i1"]).map(\.command.id) == ["r1"])
        #expect(!queue.isCurrent(instance: "i1", connection: "c1"))
        #expect(queue.isCurrent(instance: "i2", connection: "c2"))
        #expect(queue.pollWhole(session: "s2", instance: "i2", connection: "c2", at: at(1))?.map(\.id) == ["r2"])
    }

    @Test func retiringWithdrawsEveryCommandAndEndsEveryConnection() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.hello(session: "s2", instance: "i2", connection: "c2", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        _ = queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(1))
        queue.enqueue(command("r2"), for: "s2", at: at(1))
        #expect(queue.retire() == [
            .init(command: command("r1"), reason: .retired, handedOff: true),
            .init(command: command("r2"), reason: .retired, handedOff: false),
        ])
        #expect(!queue.isCurrent(instance: "i1", connection: "c1"))
        #expect(!queue.isLive(session: "s2", at: at(1)))
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(2)) == nil)
        queue.tick(at: at(2 + AgentCommandQueue.ackTimeout))
        #expect(queue.undeliverable(at: at(3 + AgentCommandQueue.ackTimeout)).isEmpty)
    }

    @Test func anAcknowledgmentFromAnotherConnectionClearsNothing() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        _ = queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(1))
        queue.ack("r1", instance: "i1", connection: "c0")
        queue.ack("r1", instance: "i2", connection: "c1")
        queue.tick(at: at(2 + AgentCommandQueue.ackTimeout))
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(2 + AgentCommandQueue.ackTimeout)) == [command("r1")])
    }

    @Test func untargetedCommandsAreRefusedWhileTwoTerminalsShareTheSession() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "left", connection: "left", at: t0)
        queue.hello(session: "s1", instance: "right", connection: "right", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: at(1))
        let left = queue.pollWhole(session: "s1", instance: "left", connection: "left", at: at(2))
        #expect(left == [])
        for second in stride(from: 2.0, through: 1 + AgentCommandQueue.ambiguityGrace, by: 1) {
            queue.touch(instance: "left", connection: "left", at: at(second))
            queue.touch(instance: "right", connection: "right", at: at(second))
        }
        let refused = queue.undeliverable(at: at(1.5 + AgentCommandQueue.ambiguityGrace))
        #expect(refused.map(\.command) == [command("r1")])
        #expect(refused.map(\.reason) == [.ambiguous])
        #expect(refused.map(\.handedOff) == [false])
    }

    @Test func aCommandForOneInstanceReachesOnlyThatInstance() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "left", connection: "left", at: t0)
        queue.hello(session: "s1", instance: "right", connection: "right", at: t0)
        queue.enqueue(command("r1"), for: "s1", instance: "left", at: t0)
        let r13 = queue.pollWhole(session: "s1", instance: "right", connection: "right", at: at(1))
        #expect(r13 == [])
        let r14 = queue.pollWhole(session: "s1", instance: "left", connection: "left", at: at(1))
        #expect(r14 == [command("r1")])
    }

    @Test func aCommandForAnInstanceThatWentAwayIsReportedNotStranded() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "old", connection: "old", at: t0)
        queue.enqueue(command("r1"), for: "s1", instance: "old", at: t0)
        queue.hello(session: "s1", instance: "new", connection: "new", at: at(1))
        let other = queue.pollWhole(session: "s1", instance: "new", connection: "new", at: at(quiet))
        #expect(other == [])
        let refused = queue.undeliverable(at: at(quiet))
        #expect(refused.map(\.command) == [command("r1")])
        #expect(refused.map(\.reason) == [.instanceGone])
        #expect(refused.map(\.handedOff) == [false])
        #expect(queue.undeliverable(at: at(quiet + 1)).isEmpty)
    }

    enum Comeback: CaseIterable, Sendable { case gapHello, newConnection, pollsOnly }

    @Test(arguments: Comeback.allCases)
    func aCheckForAQuietInstanceWaitsUntilThatInstancePollsAgain(_ comeback: Comeback) {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "old", connection: "c1", at: t0)
        let check = AgentCommand.check(id: "k1", expectedSession: "s1", request: "r1", expiresAt: at(60))
        queue.enqueue(check, for: "s1", instance: "old", waitsForInstance: true, at: at(quiet))
        #expect(queue.undeliverable(at: at(quiet + 1)).isEmpty)
        queue.hello(session: "s1", instance: "other", connection: "o1", at: at(quiet + 1))
        #expect(queue.pollWhole(session: "s1", instance: "other", connection: "o1", at: at(quiet + 1)) == [])
        var connection = "c1"
        if comeback == .gapHello { #expect(queue.connectionGap(session: "s1", instance: "old").isEmpty) }
        if comeback != .pollsOnly {
            connection = "c2"
            queue.hello(session: "s1", instance: "old", connection: connection, at: at(quiet + 2))
        }
        #expect(queue.pollWhole(session: "s1", instance: "old", connection: connection, at: at(quiet + 2)) == [check])
    }

    @Test func aCheckForAnInstanceThatNeverReturnsExpires() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "old", connection: "c1", at: t0)
        queue.enqueue(.check(id: "k1", expectedSession: "s1", request: "r1", expiresAt: at(60)), for: "s1", instance: "old", waitsForInstance: true, at: at(quiet))
        #expect(queue.undeliverable(at: at(59)).isEmpty)
        #expect(queue.undeliverable(at: at(61)).map(\.reason) == [.expired])
    }

    @Test func aHandedOffCommandWhoseInstanceWentAwayIsUncertainNotUnsent() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "old", connection: "old", at: t0)
        queue.enqueue(command("r1"), for: "s1", instance: "old", at: t0)
        _ = queue.pollWhole(session: "s1", instance: "old", connection: "old", at: at(1))
        queue.tick(at: at(2 + quiet))
        let refused = queue.undeliverable(at: at(2 + quiet))
        #expect(refused.map(\.reason) == [.instanceGone])
        #expect(refused.map(\.handedOff) == [true])
        #expect(refused.map(\.instance) == ["old"])
    }

    @Test func commandsForOneSessionNeverReachAnother() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "a", connection: "a", at: t0)
        queue.hello(session: "s2", instance: "b", connection: "b", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        let r9 = queue.pollWhole(session: "s2", instance: "b", connection: "b", at: at(1))
        #expect(r9 == [])
    }

    @Test func anInstanceTheQueueDoesNotKnowIsToldToRegister() {
        var queue = AgentCommandQueue()
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: t0) == nil)
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(1)) == [])
        #expect(queue.pollWhole(session: "s2", instance: "i1", connection: "i1", at: at(2)) == nil)
    }

    @Test func aSessionIsLiveOnlyWhileAnInstanceKeepsPollingOrWaiting() {
        var queue = AgentCommandQueue()
        #expect(!queue.isLive(session: "s1", at: t0))
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        #expect(queue.isLive(session: "s1", at: at(1)))
        queue.touch(instance: "i1", connection: "i1", at: at(20))
        #expect(queue.isLive(session: "s1", at: at(21)))
        #expect(!queue.isLive(session: "s1", at: at(20 + quiet)))
    }

    @Test func activeInstancesAreListedNewestFirst() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "left", connection: "left", at: t0)
        queue.hello(session: "s1", instance: "right", connection: "right", at: at(1))
        #expect(queue.activeInstances(session: "s1", at: at(2)) == ["right", "left"])
    }

    @Test func aCommandHandedOffOnceCannotBeWithdrawnEvenAfterRequeueing() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        _ = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(1))
        queue.tick(at: at(2 + AgentCommandQueue.ackTimeout))
        let withdrawn = queue.withdraw("r1")
        #expect(!withdrawn)
        let redelivered = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(3 + AgentCommandQueue.ackTimeout))
        #expect(redelivered == [command("r1")])
    }

    @Test func anExpiredFocusIsNeverDeliveredEvenAfterTheConnectorReconnects() {
        var queue = AgentCommandQueue()
        queue.enqueue(.focus(id: "f1", expectedSession: "s1", expiresAt: at(3)), for: "s1", at: t0)
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: at(4))
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(4)) == [])
    }

    @Test func aForgottenSessionIsNotPolledOrLiveUntilItSaysHelloAgain() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.hello(session: "s2", instance: "i2", connection: "c2", at: t0)
        queue.forget(session: "s1")
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(1)) == nil)
        #expect(!queue.isLive(session: "s1", at: at(1)))
        #expect(queue.pollWhole(session: "s2", instance: "i2", connection: "c2", at: at(1)) == [])
        queue.hello(session: "s1", instance: "i1", connection: "c3", at: at(2))
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "c3", at: at(2)) == [])
    }

    @Test func anExpiredSubmitIsNeverDeliveredAndIsReportedAsExpiredNotHandedOff() {
        var queue = AgentCommandQueue()
        let submit = AgentCommand.submit(id: "r1", expectedSession: "s1", text: "x", expiresAt: at(3))
        queue.enqueue(submit, for: "s1", at: t0)
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: at(4))
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(4)) == [])
        #expect(queue.undeliverable(at: at(4)) == [.init(command: submit, reason: .expired, handedOff: false)])
        #expect(queue.undeliverable(at: at(5)).isEmpty)
    }

    @Test func aSubmitThatExpiresAfterTheConnectorCollectedItStaysHandedOff() {
        var queue = AgentCommandQueue()
        let submit = AgentCommand.submit(id: "r1", expectedSession: "s1", text: "x", expiresAt: at(3))
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        queue.enqueue(submit, for: "s1", at: t0)
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(1)) == [submit])
        queue.tick(at: at(2 + AgentCommandQueue.ackTimeout))
        #expect(queue.undeliverable(at: at(3 + AgentCommandQueue.ackTimeout)).map(\.handedOff) == [true])
    }

    @Test func aFocusRequeuedAfterItExpiredIsDropped() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        let focus = AgentCommand.focus(id: "f1", expectedSession: "s1", expiresAt: at(3))
        queue.enqueue(focus, for: "s1", at: t0)
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(1)) == [focus])
        queue.tick(at: at(2 + AgentCommandQueue.ackTimeout))
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(3 + AgentCommandQueue.ackTimeout)) == [])
    }

    @Test func withdrawingAQueuedCommandWorksUntilItIsDelivered() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        let r10 = queue.withdraw("r1")
        #expect(r10)
        let r11 = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(1))
        #expect(r11 == [])
        queue.enqueue(command("r2"), for: "s1", at: at(1))
        _ = queue.pollWhole(session: "s1", instance: "i1", connection: "i1", at: at(2))
        let r12 = queue.withdraw("r2")
        #expect(!r12)
    }

    @Test func aHeldPollKeepsItsInstanceLiveUntilReleasedAndForOneWindowAfter() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.hold([AgentCommandQueue.Holder(instance: "i1", connection: "c1")], at: t0)
        #expect(queue.isLive(session: "s1", at: at(60)))
        #expect(queue.isLive(instance: "i1", at: at(60)))
        #expect(queue.activeInstances(session: "s1", at: at(60)) == ["i1"])
        queue.hold([], at: at(60))
        #expect(queue.isLive(session: "s1", at: at(60 + AgentCommandQueue.activeWindow)))
        #expect(!queue.isLive(session: "s1", at: at(60 + quiet)))
    }

    @Test func aPollHeldOnAConnectionTheInstanceNoLongerUsesKeepsNothingLive() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.hold([AgentCommandQueue.Holder(instance: "i1", connection: "c1")], at: t0)
        queue.hello(session: "s1", instance: "i1", connection: "c2", at: at(1))
        #expect(!queue.isLive(session: "s1", at: at(1 + quiet)))
    }

    @Test func aSessionIsLiveThroughItsOwnInstancesEvenAfterAnInstanceMovesToAnotherSession() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.hello(session: "s2", instance: "i2", connection: "c2", at: t0)
        queue.hello(session: "s3", instance: "i3", connection: "c3", at: at(30))
        queue.hold([AgentCommandQueue.Holder(instance: "i2", connection: "c2")], at: t0)
        let now = at(31)
        #expect(["s1", "s2", "s3"].filter { queue.isLive(session: $0, at: now) } == ["s2", "s3"])
        queue.hello(session: "s1", instance: "i3", connection: "c3", at: now)
        #expect(["s1", "s2", "s3"].filter { queue.isLive(session: $0, at: now) } == ["s1", "s2"])
        #expect(queue.activeInstances(session: "s3", at: now).isEmpty)
        queue.forget(session: "s1")
        #expect(!queue.isLive(session: "s1", at: now))
        #expect(queue.activeInstances(session: "s1", at: now).isEmpty)
    }

    @Test func onlySessionsWithACommandWaitingToBeCollectedAreWaiting() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.hello(session: "s2", instance: "i2", connection: "c2", at: t0)
        #expect(queue.waitingSessions.isEmpty)
        queue.enqueue(command("r1"), for: "s1", at: t0)
        #expect(queue.waitingSessions == ["s1"])
        _ = queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: t0)
        #expect(queue.waitingSessions.isEmpty)
    }

    enum Waiting: String, CaseIterable {
        case stateWithNoConnector, stateWithOneQuietConnector, stateWithTwoConnectors, submitWithNoConnector
        case stateForAnInstance, stateForAnUnknownInstance, stateForAnInstanceOfAnotherSession, collected, collectedThenRequeued
        case collectedByAHeldPoll, nothing
    }

    private func waiting(_ shape: Waiting) -> (queue: AgentCommandQueue, due: Date?) {
        var queue = AgentCommandQueue()
        let label = AgentCommand.status(id: "c1", expectedSession: "s1", text: "docs")
        let window = AgentCommandQueue.activeWindow
        switch shape {
        case .stateWithNoConnector:
            queue.enqueue(label, for: "s1", at: t0)
            return (queue, nil)
        case .stateWithOneQuietConnector:
            queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
            queue.enqueue(label, for: "s1", at: t0)
            return (queue, nil)
        case .stateWithTwoConnectors:
            queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
            queue.hello(session: "s1", instance: "i2", connection: "c2", at: t0)
            queue.hold([AgentCommandQueue.Holder(instance: "i1", connection: "c1"), AgentCommandQueue.Holder(instance: "i2", connection: "c2")], at: t0)
            queue.enqueue(command("r1"), for: "s1", at: at(1))
            return (queue, at(1 + window * 2))
        case .submitWithNoConnector:
            queue.enqueue(.submit(id: "r1", expectedSession: "s1", text: "x", expiresAt: at(8)), for: "s1", at: t0)
            return (queue, at(8))
        case .stateForAnInstance:
            queue.hello(session: "s1", instance: "i1", connection: "c1", at: at(2))
            queue.enqueue(label, for: "s1", instance: "i1", at: at(2))
            return (queue, at(2 + window))
        case .stateForAnUnknownInstance:
            queue.enqueue(label, for: "s1", instance: "i9", at: at(2))
            return (queue, at(2))
        case .stateForAnInstanceOfAnotherSession:
            queue.hello(session: "s2", instance: "i9", connection: "c9", at: at(2))
            queue.hold([AgentCommandQueue.Holder(instance: "i9", connection: "c9")], at: at(2))
            queue.enqueue(label, for: "s1", instance: "i9", at: at(2))
            return (queue, at(2))
        case .collected:
            queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
            queue.enqueue(command("r1"), for: "s1", at: t0)
            _ = queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(1))
            return (queue, at(1 + AgentCommandQueue.ackTimeout))
        case .collectedThenRequeued:
            queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
            queue.enqueue(command("r1"), for: "s1", at: t0)
            _ = queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(1))
            queue.tick(at: at(2 + AgentCommandQueue.ackTimeout))
            return (queue, at(1 + window))
        case .collectedByAHeldPoll:
            queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
            queue.enqueue(label, for: "s1", at: t0)
            _ = queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(1))
            queue.hold([AgentCommandQueue.Holder(instance: "i1", connection: "c1")], at: at(1))
            queue.tick(at: at(2 + AgentCommandQueue.ackTimeout))
            return (queue, nil)
        case .nothing:
            queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
            return (queue, nil)
        }
    }

    private func changes(_ queue: AgentCommandQueue, at time: Date) -> Bool {
        var copy = queue
        copy.tick(at: time)
        return !copy.undeliverable(at: time).isEmpty || copy.waitingSessions != queue.waitingSessions
    }

    @Test(arguments: Waiting.allCases)
    func theQueueIsDueExactlyWhenWaitingWorkCanChange(_ shape: Waiting) {
        let (queue, due) = waiting(shape)
        let now = at(2 + AgentCommandQueue.ackTimeout)
        let next = queue.nextDue(at: now)
        if let due {
            let found = try? #require(next)
            #expect(abs((found ?? .distantPast).timeIntervalSince(max(due, now))) < 0.01, "\(shape)")
            #expect(changes(queue, at: (found ?? now).addingTimeInterval(0.002)), "\(shape)")
            if (found ?? now) > now { #expect(!changes(queue, at: (found ?? now).addingTimeInterval(-0.002)), "\(shape)") }
        } else {
            #expect(next == nil, "\(shape)")
            #expect(!changes(queue, at: at(3_600)), "\(shape)")
        }
    }

    @Test func aCommandWaitingOnTwoConnectorsIsDueWhenOneGoesQuietLeavingTheOther() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.hello(session: "s1", instance: "i2", connection: "c2", at: t0)
        queue.hold([AgentCommandQueue.Holder(instance: "i1", connection: "c1")], at: t0)
        queue.enqueue(command("r1"), for: "s1", at: at(1))
        let due = queue.nextDue(at: at(1))
        #expect(abs((due ?? .distantFuture).timeIntervalSince(at(AgentCommandQueue.activeWindow))) < 0.01)
        var early = queue
        #expect(early.pollWhole(session: "s1", instance: "i1", connection: "c1", at: (due ?? t0).addingTimeInterval(-0.01)) == [])
        #expect(queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: due ?? t0) == [command("r1")])
    }

    @Test(arguments: [
        (AgentCommand.status(id: "c2", expectedSession: "s1", text: "new"), ["c2", "q1"]),
        (.quiet(id: "c2", expectedSession: "s1"), ["c1", "c2"]),
        (.admit(id: "c2", expectedSession: "s1"), ["c1", "c2"]),
    ])
    func aStateWaitingToBeCollectedIsReplacedByALaterOneOfItsKind(_ later: AgentCommand, _ collected: [String]) {
        var queue = AgentCommandQueue()
        queue.enqueue(.status(id: "c1", expectedSession: "s1", text: "old"), for: "s1", at: t0)
        queue.enqueue(.admit(id: "q1", expectedSession: "s1"), for: "s1", at: t0)
        queue.enqueue(later, for: "s1", at: at(1))
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: at(2))
        let polled = queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(2)) ?? []
        #expect(polled.map(\.id).sorted() == collected)
    }

    @Test func aStateAlreadyCollectedIsNotReplaced() {
        var queue = AgentCommandQueue()
        queue.hello(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.enqueue(.status(id: "c1", expectedSession: "s1", text: "old"), for: "s1", at: t0)
        _ = queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: t0)
        queue.tick(at: at(1 + AgentCommandQueue.ackTimeout))
        queue.enqueue(.status(id: "c2", expectedSession: "s1", text: "new"), for: "s1", at: at(6))
        let polled = queue.pollWhole(session: "s1", instance: "i1", connection: "c1", at: at(6)) ?? []
        #expect(polled.map(\.id) == ["c1", "c2"])
    }

    private static func threadSeconds() -> Double {
        var spec = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &spec)
        return Double(spec.tv_sec) + Double(spec.tv_nsec) / 1e9
    }

    @Test func aBurstOfEnqueuesAcrossAThousandConversationsCostsLittleWorkEachAndWhenTheyComeDue() {
        let count = 1000
        var queue = AgentCommandQueue()
        for n in 0..<count { queue.hello(session: "s\(n)", instance: "i\(n)", connection: "c\(n)", at: t0) }
        let started = Self.threadSeconds()
        var wake: Date?
        for n in 0..<count {
            queue.enqueue(.status(id: "r\(n)", expectedSession: "s\(n)", text: "label"), for: "s\(n)", instance: "i\(n)", at: at(1))
            wake = [wake, queue.nextDue(of: "r\(n)", at: at(1))].compactMap { $0 }.min()
        }
        let full = queue.nextDue(at: at(1))
        #expect(Self.threadSeconds() - started < 1)
        #expect(wake != nil)
        #expect(wake == full)
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    private func randomQueue(_ generator: inout Seeded) -> (AgentCommandQueue, [(session: String, instance: String)]) {
        var queue = AgentCommandQueue()
        let sessions = (0..<5).map { "s\($0)" }
        var pairs: [(session: String, instance: String)] = []
        for (n, session) in sessions.enumerated() {
            for k in 0..<Int.random(in: 1...2, using: &generator) {
                let instance = "i\(n)-\(k)"
                queue.hello(session: session, instance: instance, connection: "c1", at: at(Double.random(in: 0...40, using: &generator)))
                pairs.append((session, instance))
            }
        }
        for n in 0..<Int.random(in: 0...12, using: &generator) {
            let session = sessions.randomElement(using: &generator)!
            let instance = Bool.random(using: &generator) ? pairs.filter { $0.session == session }.randomElement(using: &generator)?.instance : nil
            let expires = Bool.random(using: &generator) ? at(30) : .distantFuture
            let command: AgentCommand = Bool.random(using: &generator)
                ? .status(id: "r\(n)", expectedSession: session, text: "label")
                : .submit(id: "r\(n)", expectedSession: session, text: "x", expiresAt: expires)
            queue.enqueue(command, for: session, instance: instance, at: at(Double(n)))
        }
        if Bool.random(using: &generator), let pair = pairs.randomElement(using: &generator) {
            _ = queue.poll(session: pair.session, instance: pair.instance, connection: "c1", at: at(41))
            queue.tick(at: at(41 + AgentCommandQueue.ackTimeout + 1))
        }
        var asked = pairs.shuffled(using: &generator)
        if let repeated = asked.first { asked.append(repeated) }
        asked.append(("s9", "nobody"))
        asked.append(("s0", pairs.last!.instance))
        return (queue, asked)
    }

    @Test(arguments: 0..<200)
    func oneSharedPollDeliversWhatPollingEachMemberInTurnWould(seed: Int) {
        var generator = Seeded(state: UInt64(seed) &+ 1)
        let (queue, asked) = randomQueue(&generator)
        let now = at(Double.random(in: 30...60, using: &generator))
        var shared = queue
        var oneByOne = queue
        let together = shared.poll(asked, connection: "c1", at: now)
        let inTurn = asked.map { oneByOne.poll(session: $0.session, instance: $0.instance, connection: "c1", at: now) }
        #expect(together == inTurn)
        let acks = Dictionary(grouping: asked.indices.flatMap { index in (together[index] ?? []).map { (asked[index].instance, $0.id) } }, by: \.0)
            .reduce(into: [AgentCommandQueue.Holder: Set<String>]()) { $0[AgentCommandQueue.Holder(instance: $1.key, connection: "c1")] = Set($1.value.map(\.1)) }
        shared.ack(acks)
        for (holder, ids) in acks { for id in ids { oneByOne.ack(id, instance: holder.instance, connection: holder.connection) } }
        let later = now.addingTimeInterval(AgentCommandQueue.ackTimeout + 5)
        shared.tick(at: later)
        oneByOne.tick(at: later)
        #expect(shared.nextDue(at: later) == oneByOne.nextDue(at: later))
        #expect(shared.undeliverable(at: later).map(\.command.id) == oneByOne.undeliverable(at: later).map(\.command.id))
        #expect(shared.poll(asked, connection: "c1", at: later) == asked.map { oneByOne.poll(session: $0.session, instance: $0.instance, connection: "c1", at: later) })
    }

    @Test func oneSharedPollAndItsAcksAcrossThreeThousandConversationsCostLittle() {
        let count = 3000
        var queue = AgentCommandQueue()
        let members = (0..<count).map { (session: "s\($0)", instance: "i\($0)") }
        for member in members { queue.hello(session: member.session, instance: member.instance, connection: "c1", at: t0) }
        for (n, member) in members.enumerated() {
            queue.enqueue(.status(id: "r\(n)", expectedSession: member.session, text: "label"), for: member.session, instance: member.instance, at: t0)
        }
        let started = Self.threadSeconds()
        let found = queue.poll(members, connection: "c1", at: at(1))
        let acks = Dictionary(uniqueKeysWithValues: members.indices.map { (AgentCommandQueue.Holder(instance: members[$0].instance, connection: "c1"), Set(["r\($0)"])) })
        queue.ack(acks)
        #expect(Self.threadSeconds() - started < 1)
        #expect(found.compactMap { $0 }.joined().count == count)
        #expect(queue.isSettled)
    }

    @Test func rereadingWhenEveryWaitingCommandComesDueLooksOnlyAtEachCommandsOwnConversation() {
        let count = 1000
        var queue = AgentCommandQueue()
        for n in 0..<count {
            queue.hello(session: "s\(n)", instance: "i\(n)", connection: "c\(n)", at: t0)
            queue.enqueue(.status(id: "r\(n)", expectedSession: "s\(n)", text: "label"), for: "s\(n)", instance: "i\(n)", at: t0)
        }
        let started = Self.threadSeconds()
        for _ in 0..<100 { _ = queue.nextDue(at: at(1)) }
        #expect(Self.threadSeconds() - started < 1)
    }

    enum DueCase: CaseIterable, Sendable { case nobodyListening, oneInstance, pinnedInstance, twoInstances, alreadyExpired, inactiveInstance }

    @Test(arguments: DueCase.allCases)
    func aCommandsOwnDueTimeIsTheOneTheWholeQueueWouldFindForIt(_ dueCase: DueCase) {
        var queue = AgentCommandQueue()
        var command = self.command("r1")
        var instance: String?
        switch dueCase {
        case .nobodyListening: command = .submit(id: "r1", expectedSession: "s1", text: "x", expiresAt: at(30))
        case .oneInstance: queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
        case .pinnedInstance:
            queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
            instance = "i1"
        case .twoInstances:
            queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
            queue.hello(session: "s1", instance: "i2", connection: "i2", at: at(0.5))
        case .alreadyExpired: command = .submit(id: "r1", expectedSession: "s1", text: "x", expiresAt: t0)
        case .inactiveInstance:
            queue.hello(session: "s1", instance: "i1", connection: "i1", at: t0)
            instance = "i2"
        }
        let now = at(1)
        queue.enqueue(command, for: "s1", instance: instance, at: now)
        #expect(queue.nextDue(of: "r1", at: now) == queue.nextDue(at: now))
    }

}

struct AgentBridgeCodecTests {
    @Test func commandsRoundTripAsJSON() throws {
        let commands: [AgentCommand] = [
            .submit(id: "r1", expectedSession: "s1", text: "/usr/local/bin is missing", expiresAt: Date(timeIntervalSince1970: 1_793_400_008.5)),
            .status(id: "r5", expectedSession: "s1", text: "🎙 keyscribe"),
            .focus(id: "r6", expectedSession: "s1", expiresAt: Date(timeIntervalSince1970: 1_793_400_000.25)),
            .focus(id: "r7", expectedSession: "s1", expiresAt: Date(timeIntervalSince1970: 1_793_400_000.25), definition: "cmux"),
            .front(id: "r8", expectedSession: "s1", expiresAt: .distantFuture),
            .front(id: "r9", expectedSession: "s1", expiresAt: .distantFuture, show: true),
            .rename(id: "r10", expectedSession: "s1", text: "New name", expiresAt: .distantFuture),
            .check(id: "check-r1", expectedSession: "s1", request: "r1", expiresAt: Date(timeIntervalSince1970: 1_793_400_010.5)),
        ]
        let data = try AgentBridgeCodec.encode(commands)
        #expect(try AgentBridgeCodec.decodeCommands(data) == commands)
        #expect(commands.last?.expiresAt == Date(timeIntervalSince1970: 1_793_400_010.5))
    }

    @Test func sharedProcessRepliesUseNativeIdsWithoutTreatingThemAsTheSender() throws {
        let hello = Data(#"{"op":"hello","protocol":3,"agent":"agent","instance":"i","session":"s1","pid":42,"connectorPid":43}"#.utf8)
        guard case .hello(let greeting) = try AgentBridgeCodec.decodeEvent(hello) else { Issue.record("not a hello"); return }
        #expect(greeting.pid == 42)
        #expect(greeting.connectorPid == 43)
        let fronted = try AgentBridgeCodec.decodeEvent(Data(#"{"op":"fronted","request":"r","session":"s2"}"#.utf8))
        #expect(fronted.session == nil)
        #expect(fronted.renamingSession { "agent:\($0)" } == .fronted(request: "r", session: "agent:s2"))
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"fronted","request":"r"}"#.utf8)) == .fronted(request: "r"))
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"renamed","request":"r"}"#.utf8)) == .renamed(request: "r"))
    }

    @Test func malformedSharedProcessMessagesAreRefused() {
        for json in [#"{"op":"fronted"}"#, #"{"op":"renamed"}"#, #"{"op":"fronted","request":"r","session":42}"#,
                     #"{"op":"hello","protocol":3,"agent":"agent","instance":"i","session":"s","pid":42,"connectorPid":"43"}"#] {
            #expect(throws: (any Error).self) { try AgentBridgeCodec.decodeEvent(Data(json.utf8)) }
        }
        for json in [#"[{"op":"front","id":"r","expectedSession":"s"}]"#,
                     #"[{"op":"front","id":"r","expectedSession":"s","expiresAt":10,"show":"yes"}]"#,
                     #"[{"op":"front","id":"r","expectedSession":"s","expiresAt":10,"show":false}]"#,
                     #"[{"op":"rename","id":"r","expectedSession":"s","expiresAt":10}]"#,
                     #"[{"op":"unknown","id":"r","expectedSession":"s","expiresAt":10}]"#] {
            #expect(throws: (any Error).self) { try AgentBridgeCodec.decodeCommands(Data(json.utf8)) }
        }
    }

    @Test func aFocusNamesItsDefinitionOnTheWireOnlyWhenItHasOne() throws {
        let at = Date(timeIntervalSince1970: 1_793_400_000)
        let named = String(decoding: try AgentBridgeCodec.encode([.focus(id: "r1", expectedSession: "s1", expiresAt: at, definition: "cmux")]), as: UTF8.self)
        let plain = String(decoding: try AgentBridgeCodec.encode([.focus(id: "r1", expectedSession: "s1", expiresAt: at)]), as: UTF8.self)
        #expect(named.contains(#""definition":"cmux""#))
        #expect(!plain.contains("definition"))
    }

    @Test func aReceiptCarriesWhenTheAgentHadTheMessageAndWhenItEnteredTheConversation() throws {
        let plain = #"{"op":"submitted","request":"r1","turn":"t1"}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(plain.utf8))
            == .submitted(request: "r1", turn: "t1", report: AgentDeliveryReport(state: .seen, turn: "t1")))
        let timed = #"{"op":"submitted","request":"r1","turn":"t1","handedAt":1793400000250,"seenAt":1793400000500,"altered":true}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(timed.utf8)) == .submitted(request: "r1", turn: "t1", report: AgentDeliveryReport(
            state: .seen, turn: "t1", handedAt: Date(timeIntervalSince1970: 1_793_400_000.25),
            seenAt: Date(timeIntervalSince1970: 1_793_400_000.5), altered: true)))
    }

    @Test func aReceiptSaysWhenTheMessageCarriedTheTextAlreadyInThePromptBox() throws {
        let joined = #"{"op":"submitted","request":"r1","turn":"","withDraft":true}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(joined.utf8))
            == .submitted(request: "r1", turn: "", report: AgentDeliveryReport(state: .seen, withDraft: true)))
    }

    @Test func aShownThreadSaysWhetherItsMessageBoxHasText() throws {
        let typed = #"{"op":"shown","session":"t1","on":true,"draft":true}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(typed.utf8)) == .shown(session: "t1", on: true, draft: true))
        let plain = #"{"op":"shown","session":"t1","on":true}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(plain.utf8)) == .shown(session: "t1", on: true))
    }

    @Test func aPageReportKeepsItsFocusProblemAndPageConversationThroughDecodingAndHostRenaming() throws {
        let wire = Data(#"{"op":"shown","session":"61@/u/project","on":false,"problem":"A dialog covers the composer.","pageConversation":"48"}"#.utf8)
        let event = try AgentBridgeCodec.decodeEvent(wire)
        #expect(event == .shown(session: "61@/u/project", on: false, problem: "A dialog covers the composer.", pageConversation: "48"))
        #expect(event.renamingSession { "ultimate:" + $0 }
                == .shown(session: "ultimate:61@/u/project", on: false, problem: "A dialog covers the composer.", pageConversation: "48"))
    }

    @Test func eachVisibleUnfocusedPageKeepsItsOwnViewUnderItsConversationThroughDecodingAndHostRenaming() throws {
        let wire = Data(#"{"op":"shown","session":"61@/u/p","on":false,"away":[{"pageConversation":"61","view":{"hasFocus":false,"visibility":"visible","active":"TEXTAREA","role":"text box!"}},{"view":{"hasFocus":false,"visibility":"visible","active":"button"}}]}"#.utf8)
        let view = AgentPageView(hasFocus: false, visibility: "visible", active: "textarea", role: "textbox")
        let away = [AgentPageAway(pageConversation: "61", view: view), AgentPageAway(pageConversation: nil, view: AgentPageView(hasFocus: false, visibility: "visible", active: "button"))]
        let event = try AgentBridgeCodec.decodeEvent(wire)
        #expect(event == .shown(session: "61@/u/p", on: false, away: away))
        #expect(event.renamingSession { "ultimate:" + $0 } == .shown(session: "ultimate:61@/u/p", on: false, away: away))
        #expect(view.described == "has focus: no, visibility: visible, focused element: textarea (textbox)")
    }

    @Test func aPageReportKeepsItsSeqAndChoicesAndAMalformedOneStillDecodesTheReport() throws {
        let wire = Data(#"{"op":"shown","session":"61@/u/p","on":false,"problem":"Several boxes.","seq":12,"choices":[93,64,26]}"#.utf8)
        let event = try AgentBridgeCodec.decodeEvent(wire)
        #expect(event == .shown(session: "61@/u/p", on: false, problem: "Several boxes.", seq: 12, choices: [93, 64, 26]))
        #expect(event.renamingSession { "ultimate:" + $0 } == .shown(session: "ultimate:61@/u/p", on: false, problem: "Several boxes.", seq: 12, choices: [93, 64, 26]))
        let odd = Data(#"{"op":"shown","session":"s","on":true,"seq":"twelve","choices":[1,"x",2]}"#.utf8)
        #expect(try AgentBridgeCodec.decodeEvent(odd) == .shown(session: "s", on: true, choices: [1, 2]))
        let many = Data(#"{"op":"shown","session":"s","on":true,"choices":[\#((1...40).map(String.init).joined(separator: ","))]}"#.utf8)
        #expect(try AgentBridgeCodec.decodeEvent(many) == .shown(session: "s", on: true, choices: Array(1...16)))
    }

    @Test func aReportWithoutTheListSaysNothingAboutUnfocusedPagesAndAnEmptyListSaysThereAreNone() throws {
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"shown","session":"s","on":false}"#.utf8)) == .shown(session: "s", on: false))
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"shown","session":"s","on":true,"away":[]}"#.utf8)) == .shown(session: "s", on: true, away: []))
    }

    @Test(arguments: [
        #"{"op":"shown","session":"s","on":false,"away":[{"pageConversation":"61","view":"hidden"}]}"#,
        #"{"op":"shown","session":"s","on":false,"away":[{"pageConversation":"61","view":{"hasFocus":"no","visibility":7}}]}"#,
        #"{"op":"shown","session":"s","on":false,"away":[{"pageConversation":"61"}]}"#,
        #"{"op":"shown","session":"s","on":false,"away":[{"pageConversation":61,"view":{"hasFocus":false}}, 5, "x", {"pageConversation":"61"}]}"#,
    ])
    func anUnfocusedPageWithAMalformedOrMissingViewIsStillUnfocused(_ json: String) throws {
        guard case .shown(_, _, _, _, _, _, _, _, let away, _, _) = try AgentBridgeCodec.decodeEvent(Data(json.utf8)) else {
            Issue.record("not a shown event")
            return
        }
        let last = away?.last
        #expect(last == AgentPageAway(pageConversation: "61", view: .unknown))
        let facts = AgentHistoryFacts.pageView(last?.view)
        #expect(facts.isEmpty, "an unknown view adds no fact")
    }

    @Test func theListOfUnfocusedPagesIsBoundedAndItsConversationsShort() throws {
        let entries = (0..<(AgentBridgeCodec.visibleLimit + 5)).map { _ in #"{"pageConversation":"\#(String(repeating: "9", count: 200))","view":{"hasFocus":false,"visibility":"visible"}}"# }
        let wire = Data(#"{"op":"shown","session":"s","on":false,"away":[\#(entries.joined(separator: ","))]}"#.utf8)
        guard case .shown(_, _, _, _, _, _, _, _, let away?, _, _) = try AgentBridgeCodec.decodeEvent(wire) else {
            Issue.record("no list")
            return
        }
        #expect(away.count == AgentBridgeCodec.visibleLimit)
        #expect(away.allSatisfy { $0.pageConversation?.count == 64 })
    }

    @Test func aReportNamingADisconnectedConversationInFrontKeepsItThroughDecodingAndHostRenaming() throws {
        let wire = Data(#"{"op":"shown","session":"61@/u/project","on":false,"disconnected":"53@/u/project"}"#.utf8)
        let event = try AgentBridgeCodec.decodeEvent(wire)
        #expect(event == .shown(session: "61@/u/project", on: false, disconnected: "53@/u/project"))
        #expect(event.renamingSession { "ultimate:" + $0 }
                == .shown(session: "ultimate:61@/u/project", on: false, disconnected: "ultimate:53@/u/project"))
    }

    @Test func aWindowShowingNoThreadSaysWhetherItShowsABoxThatStartsAConversation() throws {
        let starts = #"{"op":"shown","session":"t1","on":false,"newConversation":true}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(starts.utf8)) == .shown(session: "t1", on: false, newConversation: true))
        #expect(AgentEvent.shown(session: "t1", on: false, newConversation: true).renamingSession { "bb:" + $0 }
            == .shown(session: "bb:t1", on: false, newConversation: true))
    }

    @Test func aDictationThatStartsAConversationTravelsAsItsOwnCommandThroughTheMemberThatCarriesIt() throws {
        let at = Date(timeIntervalSince1970: 1_793_400_000)
        let command = AgentCommand.start(id: "r1", expectedSession: "t1", text: "plan the release", expiresAt: at)
        let wire = String(decoding: try AgentBridgeCodec.encode([command]), as: UTF8.self)
        #expect(wire.contains(#""op":"start""#))
        #expect(try AgentBridgeCodec.decodeCommands(Data(wire.utf8)) == [command])
        #expect(command.id == "r1")
        #expect(command.expiresAt == at)
        #expect(!command.isState)
        #expect(command.renamingSession { "bb:" + $0 } == .start(id: "r1", expectedSession: "bb:t1", text: "plan the release", expiresAt: at))
    }

    @Test func aCheckAnswerSaysWhereTheMessageIsAndAnUnknownStateIsUnknown() throws {
        let handed = #"{"op":"checked","request":"r1","check":"c1","state":"handed","handedAt":1793400000250,"miss":"other"}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(handed.utf8)) == .checked(request: "r1", check: "c1", report: AgentDeliveryReport(
            state: .handed, handedAt: Date(timeIntervalSince1970: 1_793_400_000.25), miss: "other")))
        let refused = #"{"op":"checked","request":"r1","check":"c1","state":"refused","reason":"working"}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(refused.utf8))
            == .checked(request: "r1", check: "c1", report: AgentDeliveryReport(state: .refused, reason: "working")))
        let odd = #"{"op":"checked","request":"r1","check":"c1","state":"sideways"}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(odd.utf8)) == .checked(request: "r1", check: "c1", report: AgentDeliveryReport(state: .unknown)))
    }

    @Test func aTurnStartCarriesTheDigestOfItsPromptOnlyWhenTheConnectorSendsOne() throws {
        let plain = #"{"op":"turnStarted","session":"s1","turn":"t1"}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(plain.utf8)) == .turnStarted(session: "s1", turn: "t1"))
        let digested = #"{"op":"turnStarted","session":"s1","turn":"t1","prompt":"af63dc4c8601ec8c"}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(digested.utf8)) == .turnStarted(session: "s1", turn: "t1", prompt: "af63dc4c8601ec8c"))
        #expect(AgentEvent.turnStarted(session: "s1", turn: "t1", prompt: "p").renamingSession { "claude:" + $0 }
            == .turnStarted(session: "claude:s1", turn: "t1", prompt: "p"))
    }

    @Test func aTurnStartMarkedOpeningIsTheInputOfATurnAlreadyStarted() throws {
        let opening = #"{"op":"turnStarted","session":"s1","turn":"t1","prompt":"af63dc4c8601ec8c","opening":true}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(opening.utf8)) == .turnInput(session: "s1", turn: "t1", prompt: "af63dc4c8601ec8c"))
        let bare = #"{"op":"turnStarted","session":"s1","turn":"t1","opening":true}"#
        #expect(throws: (any Error).self) { try AgentBridgeCodec.decodeEvent(Data(bare.utf8)) }
        #expect(AgentEvent.turnInput(session: "s1", turn: "t1", prompt: "p").renamingSession { "pi:" + $0 }
            == .turnInput(session: "pi:s1", turn: "t1", prompt: "p"))
        #expect(AgentEvent.turnInput(session: "s1", turn: "t1", prompt: "p").session == "s1")
    }

    @Test func aPromptDigestIsFNV1a64OfThePromptAsTheAgentStartedIt() {
        #expect(AgentPromptDigest.of("") == "cbf29ce484222325")
        #expect(AgentPromptDigest.of("a") == "af63dc4c8601ec8c")
        #expect(AgentPromptDigest.of("  a\n") == "af63dc4c8601ec8c")
        #expect(AgentPromptDigest.of("\u{200B}/clear") == AgentPromptDigest.of("/clear"))
        #expect(AgentPromptDigest.of("run the tests") != AgentPromptDigest.of("run the test"))
        #expect(AgentPromptDigest.of("caf\u{E9}") == "48e8823acfa40d89")
    }

    @Test func aCheckAnswerThatDoesNotNameItsCheckIsMalformed() {
        #expect(throws: AgentBridgeCodec.CodecError.malformed) {
            try AgentBridgeCodec.decodeEvent(Data(#"{"op":"checked","request":"r1","state":"seen"}"#.utf8))
        }
    }

    @Test func eventsDecodeFromTheConnectorsWireFormat() throws {
        let json = """
        {"op":"hello","protocol":1,"agent":"claude","agentVersion":"2.1.314","instance":"i1","session":"s1","pid":4242}
        """
        let event = try AgentBridgeCodec.decodeEvent(Data(json.utf8))
        #expect(event == .hello(.init(protocolVersion: 1, agent: "claude", agentVersion: "2.1.314", instance: "i1", session: "s1", pid: 4242)))
    }

    @Test func aConnectorAnnouncesWhatItCanDoAndAnswersAFocus() throws {
        let hello = #"{"op":"hello","protocol":1,"agent":"claude","instance":"i1","session":"s1","pid":0,"features":["focus"]}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(hello.utf8))
            == .hello(.init(protocolVersion: 1, agent: "claude", agentVersion: "", instance: "i1", session: "s1", pid: 0, features: ["focus"])))
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"focused","request":"r6"}"#.utf8)) == .focused(request: "r6"))
        let titled = #"{"op":"hello","protocol":1,"agent":"claude","instance":"i1","session":"s1","pid":0,"title":"Fix focus"}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(titled.utf8))
            == .hello(.init(protocolVersion: 1, agent: "claude", agentVersion: "", instance: "i1", session: "s1", pid: 0, title: "Fix focus")))
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"title","session":"s1","text":"Renamed"}"#.utf8))
            == .title(session: "s1", text: "Renamed"))
    }

    @Test func aConnectorReportsWhatItWaitsForAndWhenItStops() throws {
        let opened = #"{"op":"waiting","session":"s1","waiting":{"kind":"select","title":"Allow?","tool":"bash","detail":"rm -rf build","said":"Cleaning up."}}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(opened.utf8))
            == .waiting(session: "s1", prompt: AgentPrompt(kind: "select", title: "Allow?", tool: "bash", detail: "rm -rf build", said: "Cleaning up.")))
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"waiting","session":"s1","waiting":{}}"#.utf8))
            == .waiting(session: "s1", prompt: AgentPrompt()))
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"waiting","session":"s1"}"#.utf8)) == .waiting(session: "s1", prompt: nil))
        let hello = #"{"op":"hello","protocol":1,"agent":"pi","instance":"i1","session":"s1","pid":0,"waiting":{"title":"Which?"}}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(hello.utf8))
            == .hello(.init(protocolVersion: 1, agent: "pi", agentVersion: "", instance: "i1", session: "s1", pid: 0, waiting: AgentPrompt(title: "Which?"))))
        #expect(AgentEvent.waiting(session: "s1", prompt: nil).renamingSession { "pi:" + $0 } == .waiting(session: "pi:s1", prompt: nil))
    }

    @Test func aConnectorReportsTheTerminalEnvironmentOnlyItsOwnProcessCanRead() throws {
        let hello = #"{"op":"hello","protocol":1,"agent":"claude","instance":"i1","session":"s1","pid":0,"environment":{"ZELLIJ_PANE_ID":"3"}}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(hello.utf8)) == .hello(.init(
            protocolVersion: 1, agent: "claude", agentVersion: "", instance: "i1", session: "s1", pid: 0, environment: ["ZELLIJ_PANE_ID": "3"])))
    }

    @Test func aConnectorWithoutARegistryReportsItsWorkingDirectoryOnHello() throws {
        let hello = #"{"op":"hello","protocol":1,"agent":"pi","instance":"i1","session":"s1","pid":77,"cwd":"/src/api"}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(hello.utf8))
            == .hello(.init(protocolVersion: 1, agent: "pi", agentVersion: "", instance: "i1", session: "s1", pid: 77, cwd: "/src/api")))
        let bare = #"{"op":"hello","protocol":1,"agent":"claude","instance":"i1","session":"s1","pid":0}"#
        guard case .hello(let plain) = try AgentBridgeCodec.decodeEvent(Data(bare.utf8)) else { Issue.record("not a hello"); return }
        #expect(plain.cwd == nil)
    }

    @Test func aHelloCarriesTheVersionOfTheCodeRunningNeverItsSettingsFiles() throws {
        let hello = #"{"op":"hello","protocol":1,"agent":"pi","instance":"i1","session":"s1","pid":0,"version":"v2","codeVersion":"v1"}"#
        guard case .hello(let built) = try AgentBridgeCodec.decodeEvent(Data(hello.utf8)) else { Issue.record("not a hello"); return }
        #expect(built.codeVersion == "v1")
        let legacy = #"{"op":"hello","protocol":1,"agent":"pi","instance":"i1","session":"s1","pid":0,"version":"v2"}"#
        guard case .hello(let old) = try AgentBridgeCodec.decodeEvent(Data(legacy.utf8)) else { Issue.record("not a hello"); return }
        #expect(old.codeVersion == nil)
    }

    @Test func aHelloCarriesTheLabelTheConnectorShowsAndAQuietOneDropsIt() throws {
        let hello = #"{"op":"hello","protocol":1,"agent":"claude","instance":"i1","session":"s1","pid":0,"label":"“api”"}"#
        guard case .hello(let shown) = try AgentBridgeCodec.decodeEvent(Data(hello.utf8)) else { Issue.record("not a hello"); return }
        #expect(shown.label == "\u{201C}api\u{201D}")
        #expect(shown.withoutContent.label == nil)
        let bare = #"{"op":"hello","protocol":1,"agent":"claude","instance":"i1","session":"s1","pid":0}"#
        guard case .hello(let none) = try AgentBridgeCodec.decodeEvent(Data(bare.utf8)) else { Issue.record("not a hello"); return }
        #expect(none.label == nil)
    }

    @Test func aHostsConnectorSaysWhichOfItsConversationsItsWindowShowsAndWhenItStops() throws {
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"shown","session":"s1","on":true}"#.utf8)) == .shown(session: "s1", on: true))
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"shown","session":"s1","on":false}"#.utf8)) == .shown(session: "s1", on: false))
        #expect(throws: AgentBridgeCodec.CodecError.malformed) { try AgentBridgeCodec.decodeEvent(Data(#"{"op":"shown","session":"s1"}"#.utf8)) }
        #expect(AgentEvent.shown(session: "s1", on: true).renamingSession { "bb:" + $0 } == .shown(session: "bb:s1", on: true))
        #expect(AgentEvent.shown(session: "bb:s1", on: false).session == "bb:s1")
    }

    @Test func aConnectorAsksForTheReplyToBeReadAloudAndReportsItsRunningTurnOnHello() throws {
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"notify","session":"s1","turn":"t4","on":true}"#.utf8))
            == .notify(session: "s1", turn: "t4", on: true))
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"notify","session":"s1","on":false}"#.utf8))
            == .notify(session: "s1", turn: "", on: false))
        #expect(throws: AgentBridgeCodec.CodecError.malformed) { try AgentBridgeCodec.decodeEvent(Data(#"{"op":"notify","session":"s1"}"#.utf8)) }
        #expect(AgentEvent.notify(session: "s1", turn: "t4", on: true).renamingSession { "pi:" + $0 } == .notify(session: "pi:s1", turn: "t4", on: true))
        #expect(AgentEvent.notify(session: "pi:s1", turn: "", on: true).session == "pi:s1")
        let hello = #"{"op":"hello","protocol":3,"agent":"pi","instance":"i1","session":"s1","pid":0,"features":["notify"],"turn":"t4"}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(hello.utf8))
            == .hello(.init(protocolVersion: 3, agent: "pi", agentVersion: "", instance: "i1", session: "s1", pid: 0, features: ["notify"], turn: "t4")))
    }

    @Test func everyEventNamesTheSessionItConcernsAndRequestEventsNameNone() throws {
        let hello = AgentEvent.hello(.init(protocolVersion: 1, agent: "pi", agentVersion: "", instance: "i1", session: "pi:s1", pid: 0))
        #expect(hello.session == "pi:s1")
        #expect(AgentEvent.typed(session: "pi:s1").session == "pi:s1")
        #expect(AgentEvent.turnStarted(session: "pi:s1", turn: "t1").session == "pi:s1")
        #expect(AgentEvent.turnComplete(session: "pi:s1", reason: "complete", answer: "").session == "pi:s1")
        #expect(AgentEvent.title(session: "pi:s1", text: "x").session == "pi:s1")
        #expect(AgentEvent.ack(request: "r1").session == nil)
        #expect(AgentEvent.submitted(request: "r1", turn: "t1").session == nil)
        #expect(AgentEvent.refused(request: "r1", reason: "draft").session == nil)
        #expect(AgentEvent.focused(request: "r1").session == nil)
        #expect(AgentEvent.undelivered(request: "r1", reason: "retired", handedOff: false).session == nil)
    }

    @Test func aSubmitCarriesThePromptCountItWasDecidedAgainst() throws {
        let fenced: [AgentCommand] = [.submit(id: "r1", expectedSession: "s1", text: "x", expectedPrompts: 3, expiresAt: .distantFuture)]
        let data = try AgentBridgeCodec.encode(fenced)
        #expect(String(decoding: data, as: UTF8.self).contains(#""expectedPrompts":3"#))
        #expect(try AgentBridgeCodec.decodeCommands(data) == fenced)
        let unfenced = try AgentBridgeCodec.encode([.submit(id: "r1", expectedSession: "s1", text: "x", expiresAt: .distantFuture)])
        #expect(!String(decoding: unfenced, as: UTF8.self).contains("expectedPrompts"))
    }

    @Test func aSubmitCarriesTheImagesItNamesOnlyWhenThereAreSome() throws {
        let attached: [AgentCommand] = [.submit(id: "r1", expectedSession: "s1", text: "see /tmp/a.png", expiresAt: .distantFuture, images: ["/tmp/a.png"])]
        let data = try AgentBridgeCodec.encode(attached)
        #expect(String(decoding: data, as: UTF8.self).contains(#""images":["\/tmp\/a.png"]"#) || String(decoding: data, as: UTF8.self).contains(#""images":["/tmp/a.png"]"#))
        #expect(try AgentBridgeCodec.decodeCommands(data) == attached)
        let plain = try AgentBridgeCodec.encode([.submit(id: "r1", expectedSession: "s1", text: "x", expiresAt: .distantFuture)])
        #expect(!String(decoding: plain, as: UTF8.self).contains("images"))
        let renamed = attached[0].renamingSession { "pi:" + $0 }
        #expect(renamed == .submit(id: "r1", expectedSession: "pi:s1", text: "see /tmp/a.png", expiresAt: .distantFuture, images: ["/tmp/a.png"]))
    }

    @Test func aSubmitForThePromptBoxSaysSoOnlyWhenItIs() throws {
        let boxed: [AgentCommand] = [.submit(id: "r1", expectedSession: "s1", text: "x", expiresAt: .distantFuture, box: true)]
        let data = try AgentBridgeCodec.encode(boxed)
        #expect(String(decoding: data, as: UTF8.self).contains(#""box":true"#))
        #expect(try AgentBridgeCodec.decodeCommands(data) == boxed)
        let plain = try AgentBridgeCodec.encode([.submit(id: "r1", expectedSession: "s1", text: "x", expiresAt: .distantFuture)])
        #expect(!String(decoding: plain, as: UTF8.self).contains("box"))
        #expect(try AgentBridgeCodec.decodeCommands(plain) == [.submit(id: "r1", expectedSession: "s1", text: "x", expiresAt: .distantFuture)])
        #expect(boxed[0].renamingSession { "claude:" + $0 }
            == .submit(id: "r1", expectedSession: "claude:s1", text: "x", expiresAt: .distantFuture, box: true))
    }

    @Test func aSubmitMayJoinADraftOnlyWhenItSaysSo() throws {
        let merging: [AgentCommand] = [.submit(id: "r1", expectedSession: "s1", text: "x", expiresAt: .distantFuture, merge: true)]
        let data = try AgentBridgeCodec.encode(merging)
        #expect(String(decoding: data, as: UTF8.self).contains(#""merge":true"#))
        #expect(try AgentBridgeCodec.decodeCommands(data) == merging)
        let plain = try AgentBridgeCodec.encode([.submit(id: "r1", expectedSession: "s1", text: "x", expiresAt: .distantFuture)])
        #expect(!String(decoding: plain, as: UTF8.self).contains("merge"))
        #expect(merging[0].renamingSession { "claude:" + $0 }
            == .submit(id: "r1", expectedSession: "claude:s1", text: "x", expiresAt: .distantFuture, merge: true))
    }

    @Test func aCheckSaysWhetherTheFilledPromptBoxIsReadyForReturn() throws {
        let ready = #"{"op":"checked","request":"r1","check":"c1","state":"refused","reason":"filled","promptBox":"ready"}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(ready.utf8))
            == .checked(request: "r1", check: "c1", report: AgentDeliveryReport(state: .refused, reason: "filled", promptBox: "ready")))
        let none = #"{"op":"checked","request":"r1","check":"c1","state":"seen"}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(none.utf8)) == .checked(request: "r1", check: "c1", report: AgentDeliveryReport(state: .seen)))
    }

    @Test func aDictationTheRunningTurnTookInIsReportedWithThatTurnAndItsPrompt() throws {
        let json = #"{"op":"absorbed","session":"s1","turn":"t1","prompt":"abc"}"#
        let event = try AgentBridgeCodec.decodeEvent(Data(json.utf8))
        #expect(event == .absorbed(session: "s1", turn: "t1", prompt: "abc"))
        #expect(event.session == "s1")
        #expect(event.renamingSession { "claude:" + $0 } == .absorbed(session: "claude:s1", turn: "t1", prompt: "abc"))
        #expect(throws: (any Error).self) { try AgentBridgeCodec.decodeEvent(Data(#"{"op":"absorbed","session":"s1","turn":"t1"}"#.utf8)) }
        let named = try AgentBridgeCodec.decodeEvent(Data(#"{"op":"absorbed","session":"s1","turn":"t1","prompt":"abc","request":"r7"}"#.utf8))
        #expect(named == .absorbed(session: "s1", turn: "t1", prompt: "abc", request: "r7"))
    }

    @Test func aSubmitWithoutADeadlineIsMalformed() {
        let undated = #"[{"op":"submit","id":"r1","expectedSession":"s1","text":"x"}]"#
        #expect(throws: (any Error).self) { try AgentBridgeCodec.decodeCommands(Data(undated.utf8)) }
    }

    @Test func helloAndTypedReportTheUsersPromptCount() throws {
        let hello = #"{"op":"hello","protocol":1,"agent":"claude","instance":"i1","session":"s1","pid":0,"prompts":4}"#
        #expect(try AgentBridgeCodec.decodeEvent(Data(hello.utf8))
            == .hello(.init(protocolVersion: 1, agent: "claude", agentVersion: "", instance: "i1", session: "s1", pid: 0, prompts: 4)))
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"typed","session":"s1","prompts":5}"#.utf8)) == .typed(session: "s1", prompts: 5))
    }

    @Test func helloReportsItsTurnAndWhetherItResumesAfterAGap() throws {
        let fresh = #"{"op":"hello","protocol":1,"agent":"claude","instance":"i1","session":"s1","pid":0,"features":["readiness"],"idle":true,"gap":false}"#
        guard case .hello(let hello) = try AgentBridgeCodec.decodeEvent(Data(fresh.utf8)) else { Issue.record("not a hello"); return }
        #expect(hello.knownIdle)
        #expect(hello.gap == false)
        #expect(!hello.resumesAfterGap)

        let gap = #"{"op":"hello","protocol":1,"agent":"claude","instance":"i1","session":"s1","pid":0,"features":["readiness"],"gap":true}"#
        guard case .hello(let resumed) = try AgentBridgeCodec.decodeEvent(Data(gap.utf8)) else { Issue.record("not a hello"); return }
        #expect(resumed.resumesAfterGap)
        #expect(!resumed.knownIdle)
    }

    @Test func aConnectorWithoutReadinessAlwaysResumesAfterAGap() throws {
        let old = #"{"op":"hello","protocol":1,"agent":"claude","instance":"i1","session":"s1","pid":0,"features":["focus"],"idle":true,"gap":false}"#
        guard case .hello(let hello) = try AgentBridgeCodec.decodeEvent(Data(old.utf8)) else { Issue.record("not a hello"); return }
        #expect(hello.resumesAfterGap)
        #expect(!hello.knownIdle)
    }

    @Test func helloAndEveryEventNameTheConnectionTheyBelongTo() throws {
        let hello = #"{"op":"hello","protocol":2,"agent":"claude","instance":"i1","session":"s1","pid":0,"connection":"c1"}"#
        guard case .hello(let decoded) = try AgentBridgeCodec.decodeEvent(Data(hello.utf8)) else { Issue.record("not a hello"); return }
        #expect(decoded.connection == "c1")
        let typed = Data(#"{"op":"typed","session":"s1","instance":"i1","connection":"c1"}"#.utf8)
        let frame = try AgentBridgeCodec.decodeFrame(typed)
        #expect(frame.event == .typed(session: "s1"))
        #expect(frame.envelope == .init(instance: "i1", connection: "c1"))
        #expect(try AgentBridgeCodec.decodeFrame(Data(#"{"op":"ack","request":"r1"}"#.utf8)).envelope == .init(instance: nil, connection: nil))
    }

    @Test func aCompletionWithoutAnAnswerStillDecodes() throws {
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"turnComplete","session":"s1","reason":"answer"}"#.utf8))
            == .turnComplete(session: "s1", reason: "answer", answer: ""))
    }

    @Test func aConnectorsTurnEndCarriesNoTurnIdOverTheWire() throws {
        #expect(try AgentBridgeCodec.decodeEvent(Data(#"{"op":"turnComplete","session":"s1","reason":"answer","answer":"Done.","turn":"x"}"#.utf8))
            == .turnComplete(session: "s1", reason: "answer", answer: "Done.", turn: nil))
    }

    @Test func unknownOpsAndOversizeFramesAreRejected() {
        #expect(throws: AgentBridgeCodec.CodecError.unknownOp("explode")) {
            try AgentBridgeCodec.decodeEvent(Data(#"{"op":"explode"}"#.utf8))
        }
        let huge = Data(repeating: 0x20, count: AgentBridgeCodec.maxFrameBytes + 1)
        #expect(throws: AgentBridgeCodec.CodecError.tooLarge) { try AgentBridgeCodec.decodeEvent(huge) }
    }

    @Test(arguments: [
        (#"{"op":"ack","request":"r1"}"#, AgentEvent.ack(request: "r1")),
        (#"{"op":"submitted","request":"r1","turn":"t9"}"#, .submitted(request: "r1", turn: "t9", report: AgentDeliveryReport(state: .seen, turn: "t9"))),
        (#"{"op":"refused","request":"r1","reason":"stopLocked"}"#, .refused(request: "r1", reason: "stopLocked")),
        (#"{"op":"refused","request":"r1","reason":"filled","detail":" Enter a prompt or attach a file. "}"#,
         .refused(request: "r1", reason: "filled", detail: "Enter a prompt or attach a file.")),
        (#"{"op":"refused","request":"r1","reason":"filled","detail":"  "}"#, .refused(request: "r1", reason: "filled")),
        (#"{"op":"typed","session":"s1"}"#, .typed(session: "s1")),
        (#"{"op":"turnStarted","session":"s1","turn":"t7"}"#, .turnStarted(session: "s1", turn: "t7")),
        (#"{"op":"turnComplete","session":"s1","reason":"answer","answer":"done"}"#, .turnComplete(session: "s1", reason: "answer", answer: "done")),
        (#"{"op":"turnComplete","session":"s1","reason":"answer","answer":"done","from":"agent","prompt":"0123456789abcdef"}"#,
         .turnComplete(session: "s1", reason: "answer", answer: "done", after: AgentTurnInput(from: .agent, prompt: "0123456789abcdef"))),
        (#"{"op":"turnComplete","session":"s1","reason":"answer","answer":"done","accepted":[{"digest":"aaaaaaaaaaaaaaaa","at":5000},{"digest":"bbbbbbbbbbbbbbbb"}]}"#,
         .turnComplete(session: "s1", reason: "answer", answer: "done",
                       after: AgentTurnInput(from: nil, prompt: nil, accepted: [
                           .init(digest: "aaaaaaaaaaaaaaaa", at: Date(timeIntervalSince1970: 5)), .init(digest: "bbbbbbbbbbbbbbbb", at: nil),
                       ]))),
        (#"{"op":"turnComplete","session":"s1","reason":"answer","answer":"done","accepted":[{"digest":"aaaaaaaaaaaaaaaa","host":true},{"digest":"bbbbbbbbbbbbbbbb","host":false}]}"#,
         .turnComplete(session: "s1", reason: "answer", answer: "done",
                       after: AgentTurnInput(from: nil, prompt: nil, accepted: [
                           .init(digest: "aaaaaaaaaaaaaaaa", at: nil, fromHost: true), .init(digest: "bbbbbbbbbbbbbbbb", at: nil),
                       ]))),
        (#"{"op":"turnComplete","session":"s1","reason":"answer","answer":"done","accepted":[]}"#,
         .turnComplete(session: "s1", reason: "answer", answer: "done", after: AgentTurnInput(from: nil, prompt: nil, accepted: []))),
        (#"{"op":"turnComplete","session":"s1","reason":"answer","answer":"done","from":"user"}"#,
         .turnComplete(session: "s1", reason: "answer", answer: "done")),
        (#"{"op":"turnComplete","session":"s1","reason":"answer","answer":"done","from":"martian","prompt":"0123456789abcdef"}"#,
         .turnComplete(session: "s1", reason: "answer", answer: "done", after: AgentTurnInput(from: nil, prompt: "0123456789abcdef"))),
    ])
    func eachEventShapeDecodes(json: String, expected: AgentEvent) throws {
        #expect(try AgentBridgeCodec.decodeEvent(Data(json.utf8)) == expected)
    }

    @Test func aRefusalsDetailIsCutToItsBound() throws {
        let long = String(repeating: "x", count: AgentBridgeCodec.refusalDetailLimit + 50)
        let event = try AgentBridgeCodec.decodeEvent(Data(#"{"op":"refused","request":"r1","reason":"filled","detail":"\#(long)"}"#.utf8))
        #expect(event == .refused(request: "r1", reason: "filled", detail: String(long.prefix(AgentBridgeCodec.refusalDetailLimit))))
    }

}

extension AgentCommandQueue {
    mutating func pollWhole(session: String, instance: String, connection: String, at now: Date) -> [AgentCommand]? {
        let found = poll(session: session, instance: instance, connection: connection, at: now)
        written([Holder(instance: instance, connection: connection): Set(found?.map(\.id) ?? [])], at: now)
        return found
    }
}
