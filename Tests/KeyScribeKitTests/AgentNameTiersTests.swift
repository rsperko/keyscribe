import Foundation
import Testing
@testable import KeyScribeKit

struct AgentNameTiersTests {
    let now = Date(timeIntervalSince1970: 1_000_000_000)

    private func resolve(
        _ text: String, _ names: [String: String], focused: String? = nil, _ tierOf: [String: AgentNameTier]
    ) -> AgentRecipient.Resolution {
        AgentRecipient.resolve(
            AgentAddress.parse(text, names: Array(names.keys)), focused: focused, rows: names.values.sorted(), names: names,
            closeness: { tierOf[$0] ?? .rest })
    }

    @Test(arguments: AgentNameTier.allCases)
    func aPartOfANameSeveralConversationsShareGoesToTheClosestThenTheFirstAlphabetically(closer: AgentNameTier) {
        let names = ["reviews alpha": "a", "reviews beta": "b", "reviews gamma": "c"]
        let tiers: [String: AgentNameTier] = ["a": .rest, "b": closer, "c": closer]
        #expect(resolve("tell reviews to merge", names, tiers) == .deliver(id: closer == .rest ? "a" : "b", body: "to merge", source: .spoken))
    }

    @Test func theConversationInFrontIsClosestOfAll() {
        let names = ["web blue": "a", "api blue": "b"]
        #expect(resolve("tell blue, run the tests.", names, focused: "a", ["b": .likely]) == .deliver(id: "a", body: "run the tests.", source: .spoken))
        #expect(resolve("tell blue, run the tests.", names, focused: nil, ["a": .likely]) == .deliver(id: "a", body: "run the tests.", source: .spoken))
        #expect(resolve("tell blue, run the tests.", names, focused: nil, [:]) == .deliver(id: "b", body: "run the tests.", source: .spoken))
    }

    @Test func theConversationInFrontBeatsOneThatIsOnlyOnScreen() {
        let names = ["reviews alpha": "a", "reviews zeta": "z"]
        #expect(resolve("tell reviews, merge it", names, focused: "z", ["a": .shown]) == .deliver(id: "z", body: "merge it", source: .spoken))
    }

    @Test func aTieWithNoBreakNamesTheConversationItWouldHaveGoneTo() {
        let names = ["reviews alpha": "a", "reviews beta": "b"]
        let resolution = resolve("tell the reviews run the tests", names, ["b": .likely])
        guard case .ask(_, .noBreak(let said)) = resolution else { Issue.record("\(resolution)"); return }
        #expect(said == "reviews beta")
    }

    @Test func aWholeNameOrALongerOneSaidInFullIsNeverTradedForACloserConversation() {
        let names = ["keyscribe": "a", "keyscribe blue": "b"]
        #expect(resolve("tell keyscribe to run the tests", names, focused: "b", ["b": .shown]) == .deliver(id: "a", body: "to run the tests", source: .spoken))
        #expect(resolve("tell keyscribe blue to run the tests", names, focused: "a", ["a": .shown]) == .deliver(id: "b", body: "to run the tests", source: .spoken))
    }

    @Test func aPlaceLabelSeveralConversationsShareStillAsks() {
        let names = ["api": "a", "docs": "b"]
        let shared = ["work": AgentRecipient.SharedName(names: ["api", "docs"])]
        let address = AgentAddress.parse("tell work to merge", names: ["api", "docs", "work"])
        let resolution = AgentRecipient.resolve(address, focused: nil, rows: ["a", "b"], names: names, shared: shared, closeness: { $0 == "a" ? .shown : .rest })
        #expect(resolution == .ask(body: "to merge", reason: .sharedName("work", matches: ["api", "docs"], tellApartIn: nil)))
    }

    @Test func aPartNameAloneNamesTheConversationItWouldHaveGoneTo() {
        let names = ["reviews alpha": "a", "reviews beta": "b"]
        #expect(resolve("tell reviews", names, ["b": .likely]) == .ask(body: "", reason: .nameOnly("reviews beta")))
    }

    @Test func checkingOnAPartNameReachesTheSameConversationASendDoes() {
        let names = ["reviews alpha": "a", "reviews beta": "b"]
        let address = AgentAddress.parse("tell reviews to merge", names: Array(names.keys))
        let sent = AgentRecipient.resolve(address, focused: nil, rows: ["a", "b"], names: names, closeness: { $0 == "b" ? .likely : .rest })
        let checked = AgentRecipient.conversation(address, focused: nil, rows: ["a", "b"], names: names, closeness: { $0 == "b" ? .likely : .rest })
        #expect(sent.recipient == "b")
        #expect(checked.recipient == "b")
    }

    @Test func onlyATieNeedsTheConversationInFrontBeforeItResolves() {
        #expect(AgentRecipient.needsFront(AgentAddress.parse("tell reviews to merge", names: ["reviews alpha", "reviews beta"])))
        #expect(AgentRecipient.needsFront(.open(.ambiguous(spoken: "reviews", names: ["reviews alpha", "reviews beta"], body: ""))))
        #expect(!AgentRecipient.needsFront(AgentAddress.parse("tell reviews alpha to merge", names: ["reviews alpha", "reviews beta"])))
        #expect(AgentRecipient.needsFront(AgentAddress.parse("run the tests", names: ["reviews alpha"])))
        #expect(AgentRecipient.needsFront(.unbroken(.name("backend", body: "run the tests"), unaddressed: "tell the backend run the tests")))
    }

    enum Used: CaseIterable, Sendable { case never, lately, longAgo }
    enum Dictated: CaseIterable, Sendable { case never, lately, longAgo }
    enum Moved: CaseIterable, Sendable { case stays, carried }

    nonisolated static let grid = Used.allCases.flatMap { used in
        Dictated.allCases.flatMap { dictated in Moved.allCases.map { (used, dictated, $0) } }
    }

    @Test(arguments: grid)
    func aConversationIsLikelyOnlyWhileTheUserLatelyUsedOrDictatedToItWhereverItsIdMoves(used: Used, dictated: Dictated, moved: Moved) {
        var recency = AgentRecency()
        switch used {
        case .never: break
        case .lately: recency.used("a", at: now)
        case .longAgo: recency.used("a", at: now.addingTimeInterval(-AgentRecency.usedLately - 1))
        }
        switch dictated {
        case .never: break
        case .lately: recency.dictated(to: "a", at: now)
        case .longAgo: recency.dictated(to: "a", at: now.addingTimeInterval(-AgentRecency.dictatedLately - 1))
        }
        let id = moved == .carried ? "b" : "a"
        if moved == .carried { recency.carry(from: "a", to: "b") }
        let expected: AgentNameTier = used == .lately || dictated == .lately ? .likely : .rest
        #expect(recency.tier(of: id, prominence: [], now: now) == expected)
        if moved == .carried { #expect(recency.tier(of: "a", prominence: [], now: now) == .rest) }
    }

    @Test func aConversationThatOnlyAppearedIsNotCloseButOneTheUserUsedIsForADayAndADictationForAFewDays() {
        var recency = AgentRecency()
        recency.used("used", at: now)
        recency.dictated(to: "dictated", at: now)
        #expect(recency.tier(of: "seen", prominence: [], now: now) == .rest)
        #expect(recency.tier(of: "used", prominence: [], now: now) == .likely)
        let tomorrow = now.addingTimeInterval(AgentRecency.usedLately)
        #expect(recency.tier(of: "used", prominence: [], now: tomorrow) == .rest)
        #expect(recency.tier(of: "dictated", prominence: [], now: tomorrow) == .likely)
        #expect(recency.tier(of: "dictated", prominence: [], now: now.addingTimeInterval(AgentRecency.dictatedLately)) == .rest)
        #expect(recency.tier(of: "x", prominence: .standing, now: now) == .likely)
    }

    @Test func stampsPastTheirWindowAreDroppedWhenTheRecencyChanges() {
        var recency = AgentRecency()
        recency.dictated(to: "old", at: now.addingTimeInterval(-AgentRecency.dictatedLately - 1))
        recency.used("old", at: now.addingTimeInterval(-AgentRecency.usedLately - 1))
        recency.used("new", at: now)
        #expect(recency.dictated.isEmpty)
        #expect(recency.used.keys.sorted() == ["new"])
    }

    @Test(arguments: [false, true])
    func historysDictationsSeedOnceAndNeverOverwriteANewerLiveOne(liveFirst: Bool) {
        var recency = AgentRecency()
        #expect(!recency.historySeeded)
        if liveFirst { recency.dictated(to: "a", at: now) }
        let old = now.addingTimeInterval(-AgentRecency.dictatedLately - 1)
        recency.seed(dictations: ["a": now.addingTimeInterval(-60), "b": now.addingTimeInterval(-30), "c": old], at: now)
        #expect(recency.historySeeded)
        #expect(recency.dictated == ["a": liveFirst ? now : now.addingTimeInterval(-60), "b": now.addingTimeInterval(-30)])
    }

    @Test func aRecencySavedByTheFirstSchemaStillDecodes() throws {
        let json = Data(#"{"first_seen":{"a":1},"dictated":{"a":2},"gone_since":{}}"#.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let recency = try decoder.decode(AgentRecency.self, from: json)
        #expect(recency.dictated == ["a": Date(timeIntervalSince1970: 2)])
        #expect(recency.used.isEmpty)
        #expect(!recency.historySeeded)
    }
}
