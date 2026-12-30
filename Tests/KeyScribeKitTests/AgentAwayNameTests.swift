import Foundation
import Testing
@testable import KeyScribeKit

struct AgentAwayNameTests {
    private static let kinds = ["ultimate", "pi-roam", "claude", "pi", "omp", "bb", "codex", "opencode"]
    private let chat = "pi-roam:chat@/p"

    private func session(_ agent: String, _ native: String, _ name: String?, at start: Int = 1) -> AgentSession {
        let hosted = agent != "claude"
        return AgentSession(
            agent: agent, id: native, pid: hosted ? nil : 10, cwd: "/src/kestrel", explicitName: name, state: .idle, startedAt: start,
            host: hosted ? AgentHostLocation(host: agent, instance: "/p", native: native) : nil)
    }

    private var open: AgentSession { session("pi-roam", "chat@/p", "Planner") }

    private func relaunch(_ directory: AgentDirectory) throws -> AgentDirectory {
        let saved = try JSONEncoder().encode(directory.remembered)
        return AgentDirectory(chosen: directory.chosenNames, remembered: try JSONDecoder().decode([String: RememberedName].self, from: saved))
    }

    private func reached(_ name: String, in directory: AgentDirectory) -> String? {
        directory.conversation(handle: name)?.id ?? directory.formerNames[name]
    }

    @Test(arguments: kinds)
    func anOpenConversationHasItsOwnNameThoughOneThatIsAwayWasGivenIt(_ agent: String) {
        var directory = AgentDirectory(chosen: ["\(agent):old": "planner"])
        directory.update(entries: [open], live: [])
        #expect(directory.handles == ["planner"])
        #expect(directory.chosenNames == ["\(agent):old": "planner"])
    }

    @Test(arguments: [["old", "chat"], ["chat", "old"], ["both"]], [false, true])
    func aNameTheUserGaveWinsWhicheverIsListedFirst(_ order: [String], _ restarted: Bool) throws {
        var directory = AgentDirectory(chosen: ["claude:old": "planner"])
        let old = session("claude", "old", "Fix the build")
        var listed: [AgentSession] = []
        for step in order {
            if step != "old" { listed.append(open) }
            if step != "chat" { listed.append(old) }
            directory.update(entries: listed, live: [])
        }
        if restarted {
            directory = try relaunch(directory)
            directory.update(entries: listed, live: [])
        }
        #expect(directory.conversation(handle: "planner")?.id == "claude:old")
        #expect(directory.conversation(handle: "planner blue")?.id == chat)
        directory.update(entries: [open], live: [])
        #expect(directory.handles == ["planner blue"])
        #expect(directory.chosenNames == ["claude:old": "planner"])
    }

    @Test func whileTheOtherIsAwayThePlainNameStillReachesAConversationThatGaveItUp() {
        var directory = AgentDirectory(chosen: ["claude:old": "planner"])
        directory.update(entries: [open], live: [])
        directory.update(entries: [open, session("claude", "old", nil)], live: [])
        #expect(reached("planner", in: directory) == "claude:old")
        directory.update(entries: [open], live: [])
        #expect(reached("planner", in: directory) == chat)
    }

    @Test func anAddedWordGoesWithTheNextStartOnceItsReasonIsGoneAndTheLongerNameStillReaches() throws {
        let saved = RememberedName(name: "planner blue", pid: nil, startedAt: 1, native: "planner", agent: "pi-roam")
        var directory = AgentDirectory(chosen: ["ultimate:old": "planner"], remembered: [chat: saved])
        directory.update(entries: [session("pi-roam", "chat@/p", "Planner", at: 2)], live: [])
        #expect(directory.handles == ["planner"])
        #expect(reached("planner blue", in: directory) == chat)
        directory = try relaunch(directory)
        directory.update(entries: [session("pi-roam", "chat@/p", "Planner", at: 3)], live: [])
        #expect(reached("planner blue", in: directory) == chat)
        directory.update(entries: [open, session("pi-roam", "new@/p", "Planner")], live: [])
        #expect(directory.conversation(handle: "planner green")?.id == "pi-roam:new@/p")
        #expect(reached("planner blue", in: directory) == chat)
    }

    @Test func anAddedWordStaysWhileTheAppRunsAndWhileTheOtherIsOpenOrMayBe() throws {
        let other = session("claude", "other", "Planner")
        var directory = AgentDirectory()
        directory.update(entries: [other], live: [])
        directory.update(entries: [other, open], live: [])
        let both = directory
        directory.update(entries: [open], live: [])
        #expect(directory.handles == ["planner blue"])
        directory = try relaunch(both)
        directory.update(entries: [open], live: [], running: { _ in true })
        #expect(directory.handles == ["planner blue"])
        directory = try relaunch(both)
        directory.update(entries: [open, other], live: [])
        #expect(directory.conversation(handle: "planner")?.id == "claude:other")
        directory = try relaunch(both)
        directory.update(entries: [open], live: [])
        #expect(directory.handles == ["planner"])
    }

    @Test func aNameGivenToOneThatIsAwayCanBeGivenToAnOpenOneAndTheOldOneGetsAWordWhenItReturns() throws {
        var directory = AgentDirectory(chosen: ["claude:old": "planner"])
        let other = session("pi-roam", "chat@/p", "Notes")
        let old = session("claude", "old", nil)
        directory.update(entries: [other], live: [])
        #expect(directory.renameProblem(chat, to: "Planner") == nil)
        try directory.rename(chat, to: "Planner")
        #expect(directory.chosenNames == ["claude:old": "planner", chat: "planner"])
        directory.update(entries: [old, other], live: [])
        #expect(directory.conversation(handle: "planner")?.id == chat)
        #expect(directory.chosenNames == ["claude:old": "planner blue", chat: "planner"])
        directory = try relaunch(directory)
        directory.update(entries: [old], live: [])
        directory.update(entries: [old, other], live: [])
        #expect(directory.conversation(handle: "planner")?.id == chat)
        #expect(directory.conversation(handle: "planner blue")?.id == "claude:old")
    }

    @Test func whenBothAreListedAtOnceAfterARestartTheOneNamedLastKeepsTheName() throws {
        var directory = AgentDirectory(chosen: ["claude:old": "planner"])
        let other = session("pi-roam", "chat@/p", "Notes")
        directory.update(entries: [other], live: [])
        try directory.rename(chat, to: "planner")
        directory = try relaunch(directory)
        directory.update(entries: [session("claude", "old", nil), other], live: [])
        #expect(directory.conversation(handle: "planner")?.id == chat)
    }

    @Test func aHostThatIsTurnedOffKeepsItsNamesButHoldsNone() throws {
        let other = session("ultimate", "t@/u", "Planner")
        var directory = AgentDirectory()
        directory.update(entries: [other], live: [])
        directory.update(entries: [open], live: [], running: { _ in true }, closedAgents: ["ultimate"])
        #expect(directory.handles == ["planner"])
        #expect(directory.remembered["ultimate:t@/u"]?.name == "planner")
        #expect(directory.renameProblem(chat, to: "planner") == nil)
        directory.update(entries: [open, other], live: [], running: { _ in true })
        #expect(directory.conversation(handle: "planner")?.id == chat)
        #expect(directory.conversation(handle: "planner blue")?.id == "ultimate:t@/u")
    }

    @Test func aNameTheUserGaveMovesWithItsConversationThoughAnotherTookItMeanwhile() throws {
        var directory = AgentDirectory(chosen: ["claude:s1": "planner"])
        let hosted = session("bb", "t1@/i", nil)
        directory.update(entries: [open, hosted], live: [])
        #expect(directory.conversation(handle: "planner")?.id == chat)
        let moved = directory.carryChosenName(from: "claude:s1", to: "bb:t1@/i", previous: [])
        #expect(moved)
        #expect(directory.conversation(handle: "planner")?.id == "bb:t1@/i")
        #expect(directory.conversation(handle: "planner blue")?.id == chat)
        #expect(directory.chosenNames == ["bb:t1@/i": "planner"])
    }

    enum Presence: String, CaseIterable { case together, holderFirst, otherFirst }

    @Test(arguments: Presence.allCases, ["claude", "zeta"])
    func theOneThatHadANameGivenTwiceKeepsItWhicheverIsListedFirstAfterARestart(_ order: Presence, _ rival: String) throws {
        var directory = AgentDirectory(chosen: ["\(rival):old": "planner"])
        let holder = session("pi-roam", "chat@/p", "Planner")
        let old = session(rival, "old", nil)
        directory.update(entries: [holder], live: [])
        try directory.rename(chat, to: "planner")
        directory = try relaunch(directory)
        #expect(directory.remembered[chat]?.previous.isEmpty == true)
        switch order {
        case .together: break
        case .holderFirst: directory.update(entries: [holder], live: [], running: { _ in true })
        case .otherFirst: directory.update(entries: [old], live: [], running: { _ in true })
        }
        directory.update(entries: [old, holder], live: [], running: { _ in true })
        #expect(directory.conversation(handle: "planner")?.id == chat)
        #expect(directory.chosenNames == [chat: "planner", "\(rival):old": "planner blue"])
    }

    @Test func aGivenNameIsHeldWhileItsConversationMayBeOpen() throws {
        var directory = AgentDirectory()
        let named = session("bb", "t1@/i", nil)
        directory.update(entries: [named], live: [])
        try directory.rename("bb:t1@/i", to: "planner")
        directory.update(entries: [named, open], live: [])
        directory = try relaunch(directory)
        directory.update(entries: [open], live: [], running: { _ in true })
        #expect(directory.handles == ["planner blue"])
        #expect(directory.formerNames["planner"] == nil)
        #expect(directory.renameProblem(chat, to: "planner") == .taken)
        directory.update(entries: [open, named], live: [])
        #expect(directory.conversation(handle: "planner")?.id == "bb:t1@/i")
    }

    @Test func aConversationKeepsTheNameItHadThoughTheFileHasItForAnotherOneToo() throws {
        let other = session("bb", "t1@/i", "Planner")
        var directory = AgentDirectory()
        directory.update(entries: [other], live: [])
        directory.update(entries: [open], live: [], running: { _ in true }, closedAgents: ["bb"])
        directory = try relaunch(directory)
        directory.update(entries: [open], live: [], running: { _ in true })
        #expect(directory.conversation(handle: "planner")?.id == chat)
        directory.update(entries: [open, other], live: [], running: { _ in true })
        #expect(directory.conversation(handle: "planner")?.id == chat)
    }

    @Test func anAddedWordStaysWhenOneScanMissesItsConversation() {
        let other = session("claude", "other", "Planner")
        var directory = AgentDirectory()
        directory.update(entries: [other], live: [])
        directory.update(entries: [other, open], live: [])
        directory.update(entries: [], live: [], running: { $0.agent == "pi-roam" })
        directory.update(entries: [open], live: [], running: { _ in false })
        #expect(directory.handles == ["planner blue"])
    }

    @Test func anAddedWordStaysWhenAnUntitledConversationListedLaterHasThePlainName() throws {
        let folder = AgentSession(agent: "claude", id: "f", pid: 10, cwd: "/src/planner", state: .idle, startedAt: 1)
        var directory = AgentDirectory()
        directory.update(entries: [folder], live: [])
        directory.update(entries: [open, folder], live: [])
        directory = try relaunch(directory)
        directory.update(entries: [open, folder], live: [])
        #expect(directory.conversation(handle: "planner")?.id == "claude:f")
        #expect(directory.conversation(handle: "planner blue")?.id == chat)
    }

    @Test func aGivenNameThatMovesGetsAWordWhenItWasGivenToAnotherMeanwhile() throws {
        var directory = AgentDirectory(chosen: ["claude:s1": "planner"])
        let hosted = session("bb", "t1@/i", nil)
        directory.update(entries: [open, hosted], live: [])
        try directory.rename(chat, to: "planner")
        let moved = directory.carryChosenName(from: "claude:s1", to: "bb:t1@/i", previous: ["hawk"])
        #expect(moved)
        #expect(directory.chosenNames == [chat: "planner", "bb:t1@/i": "planner blue"])
        #expect(directory.previousNames(of: "bb:t1@/i") == ["hawk"])
    }

    @Test func theDefaultNameOfferedIsTheOneGiven() throws {
        let saved = RememberedName(name: "planner blue", pid: nil, startedAt: 1, native: "planner", agent: "pi-roam")
        let named = session("claude", "n", "Planner")
        var directory = AgentDirectory(chosen: ["claude:n": "notes"], remembered: [chat: saved])
        directory.update(entries: [open], live: [])
        directory.update(entries: [open, named], live: [])
        let offered = directory.defaultName(for: "claude:n")?.name
        directory.useDefaultName("claude:n")
        directory.update(entries: [open, named], live: [])
        #expect(directory.listed(id: "claude:n")?.handle == offered)
        #expect(offered == "planner green")
    }
}
