import Foundation
import Testing
@testable import KeyScribeApp

@MainActor
struct AgentPlaceTrackerAppsTests {
    final class Reader: AgentPlaceReading, AgentHostAppReading, @unchecked Sendable {
        let lock = NSLock()
        var found: [String: String] = [:]
        var holds = false
        let gate = AsyncStream<Void>.makeStream()
        let entered = AsyncStream<Void>.makeStream()
        func read(_ queries: [AgentPlaceQuery]) async -> [String: AgentPlaceAnswer] { await readWithApps(queries).answers }
        func readWithApps(_ queries: [AgentPlaceQuery]) async -> (answers: [String: AgentPlaceAnswer], apps: [String: String]) {
            if lock.withLock({ holds }) {
                entered.continuation.yield()
                for await _ in gate.stream { break }
            }
            let found = lock.withLock { self.found }
            return (Dictionary(uniqueKeysWithValues: queries.map { ($0.id, AgentPlaceAnswer.absent) }),
                    found.filter { app in queries.contains { $0.id == app.key } })
        }
    }

    private static func query(_ id: String, _ pid: Int) -> AgentPlaceQuery {
        AgentPlaceQuery(id: id, agent: "claude", native: id, pid: pid)
    }

    private func settle(_ tracker: AgentPlaceTracker) async {
        while let reading = tracker.reading { await reading.value }
    }

    @Test func eachReadReplacesTheAppsItAskedForKeepsTheOthersAndDropsWhatIsNoLongerListed() async {
        let reader = Reader()
        reader.found = ["a": "com.apple.Terminal", "b": "com.apple.Safari"]
        var listed = [Self.query("a", 1), Self.query("b", 2)]
        var changes = 0
        let tracker = AgentPlaceTracker(reader: reader, hasIcon: { _ in true }) { listed }
        tracker.onChange = { changes += 1 }
        tracker.request()
        await settle(tracker)
        #expect(tracker.apps == ["a": "com.apple.Terminal", "b": "com.apple.Safari"])
        #expect(changes == 1)

        reader.found = ["b": "com.apple.Safari"]
        tracker.request()
        await settle(tracker)
        #expect(tracker.apps == ["b": "com.apple.Safari"])

        reader.found = ["a": "com.apple.TextEdit", "b": "com.apple.Notes"]
        listed = [Self.query("a", 3), Self.query("b", 2)]
        tracker.notice()
        await settle(tracker)
        #expect(tracker.apps == ["a": "com.apple.TextEdit", "b": "com.apple.Safari"])

        listed = [Self.query("a", 3)]
        tracker.notice()
        tracker.request()
        await settle(tracker)
        #expect(tracker.apps == ["a": "com.apple.TextEdit"])
    }

    @Test func theAppsArriveWithThePlacesInOneReadSoNothingWaitsOnASecondPass() async {
        let reader = Reader()
        reader.found = ["a": "com.apple.Terminal"]
        let tracker = AgentPlaceTracker(reader: reader, hasIcon: { _ in true }) { [Self.query("a", 1)] }
        tracker.request()
        await settle(tracker)
        #expect(tracker.unattempted(["a"]).isEmpty)
        #expect(tracker.apps == ["a": "com.apple.Terminal"])
    }

    @Test(arguments: [false, true])
    func anAppReadForAProcessOrEnvironmentThatChangedDuringTheReadIsNotKept(changesEnvironment: Bool) async {
        let reader = Reader()
        reader.found = ["a": "com.apple.Terminal"]
        reader.holds = true
        var listed = [Self.query("a", 1)]
        let tracker = AgentPlaceTracker(reader: reader, hasIcon: { _ in true }) { listed }
        tracker.request()
        let reading = tracker.reading
        for await _ in reader.entered.stream { break }
        listed = changesEnvironment
            ? [AgentPlaceQuery(id: "a", agent: "claude", native: "a", pid: 1, environment: ["TERM_SESSION": "2"])]
            : [Self.query("a", 2)]
        reader.lock.withLock { reader.holds = false }
        reader.gate.continuation.yield()
        await reading?.value
        #expect(tracker.apps["a"] == nil)
    }

    @Test func anAppWithNoIconIsNotKeptSoTheHUDNeverMakesRoomForAnIconItCannotDraw() async {
        let reader = Reader()
        reader.found = ["a": "com.example.gone", "b": "com.apple.Terminal"]
        let tracker = AgentPlaceTracker(reader: reader, hasIcon: { $0 != "com.example.gone" }) { [Self.query("a", 1), Self.query("b", 2)] }
        tracker.request()
        await settle(tracker)
        #expect(tracker.apps == ["b": "com.apple.Terminal"])
    }

    @Test func aStoppedTrackerKeepsNothingFromAReadThatWasStillRunning() async {
        let reader = Reader()
        reader.found = ["a": "com.apple.Terminal"]
        reader.holds = true
        let tracker = AgentPlaceTracker(reader: reader, hasIcon: { _ in true }) { [Self.query("a", 1)] }
        tracker.request()
        let reading = tracker.reading
        for await _ in reader.entered.stream { break }
        tracker.stop()
        reader.gate.continuation.yield()
        await reading?.value
        #expect(tracker.apps.isEmpty)
        tracker.request()
        #expect(tracker.reading == nil)
    }
}
