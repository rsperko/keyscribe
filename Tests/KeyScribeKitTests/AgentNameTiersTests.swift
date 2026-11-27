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

    enum Seen: CaseIterable, Sendable { case atLaunch, later }
    enum Away: CaseIterable, Sendable { case never, briefly, pastTheLimit }
    enum Dictated: CaseIterable, Sendable { case never, lately, longAgo }

    nonisolated static let grid = Seen.allCases.flatMap { seen in
        Away.allCases.flatMap { away in Dictated.allCases.map { (seen, away, $0) } }
    }

    @Test(arguments: grid)
    func aConversationIsNewOnlyWhenItFirstAppearsAfterLaunchAndAwayTimeNeverMakesItNewAgain(seen: Seen, away: Away, dictated: Dictated) {
        var recency = AgentRecency()
        var at = now
        _ = recency.notice(listed: ["a"], at: at, known: { _ in seen == .later })
        switch dictated {
        case .never: break
        case .lately: recency.dictated(to: "a", at: at)
        case .longAgo: recency.dictated(to: "a", at: at.addingTimeInterval(-AgentRecency.dictatedLately - 1))
        }
        switch away {
        case .never: at = at.addingTimeInterval(60)
        case .briefly:
            _ = recency.notice(listed: [], at: at.addingTimeInterval(30), known: { _ in true })
            at = at.addingTimeInterval(60)
        case .pastTheLimit:
            _ = recency.notice(listed: [], at: at.addingTimeInterval(30), known: { _ in true })
            at = at.addingTimeInterval(30 + AgentRecency.forgottenAfter)
            _ = recency.notice(listed: [], at: at, known: { _ in true })
        }
        _ = recency.notice(listed: ["a"], at: at, known: { _ in true })
        let expected: AgentNameTier = switch (seen, away, dictated) {
        case (_, .pastTheLimit, _): .likely
        case (_, _, .lately): .likely
        case (_, _, .longAgo): .rest
        case (.later, _, .never): .likely
        case (.atLaunch, _, .never): .rest
        }
        #expect(recency.tier(of: "a", prominence: [], now: at) == expected)
        #expect(recency.goneSince["a"] == nil)
    }

    @Test func aNewConversationAgesOutAfterADayAndADictationAfterAFewDays() {
        var recency = AgentRecency()
        _ = recency.notice(listed: ["new", "used"], at: now, known: { _ in true })
        recency.dictated(to: "used", at: now)
        let tomorrow = now.addingTimeInterval(AgentRecency.newFor)
        #expect(recency.tier(of: "new", prominence: [], now: tomorrow) == .rest)
        #expect(recency.tier(of: "used", prominence: [], now: tomorrow) == .likely)
        #expect(recency.tier(of: "used", prominence: [], now: now.addingTimeInterval(AgentRecency.dictatedLately)) == .rest)
        #expect(recency.tier(of: "x", prominence: .standing, now: now) == .likely)
    }

    @Test func noticingTheSameListingAgainChangesNothing() {
        var recency = AgentRecency()
        let first = recency.notice(listed: ["a"], at: now, known: { _ in true })
        let again = recency.notice(listed: ["a"], at: now.addingTimeInterval(5), known: { _ in true })
        let away = recency.notice(listed: [], at: now.addingTimeInterval(6), known: { _ in true })
        let stillAway = recency.notice(listed: [], at: now.addingTimeInterval(7), known: { _ in true })
        #expect(first && !again && away && !stillAway)
    }
}
