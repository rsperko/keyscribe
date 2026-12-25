import Foundation
import Testing
@testable import KeyScribeKit

struct AgentRosterTests {
    private func conversation(
        _ id: String, _ handle: String, cwd: String = "/src/keyscribe", state: AgentLiveState = .idle, live: Bool = true,
        agent: String = "claude", title: String? = nil, startedAt: Date? = nil
    ) -> AgentConversation {
        AgentConversation(
            id: id, agent: agent, pid: 1, cwd: cwd, handle: handle, state: state, connectorLive: live, title: title, startedAt: startedAt)
    }

    @Test func eachRowCarriesTheAppItsConversationRunsInWhenKnown() {
        let conversations = [
            AgentConversation(id: "a", agent: "claude", pid: 1, cwd: "/p", handle: "api", state: .idle, connectorLive: true),
            AgentConversation(id: "b", agent: "claude", pid: 2, cwd: "/p", handle: "web", state: .idle, connectorLive: true),
        ]
        let roster = AgentRoster(frozen: conversations, live: conversations, focused: "a", apps: ["a": "com.mitchellh.ghostty"])
        #expect(roster.rows.map(\.app) == ["com.mitchellh.ghostty", nil])
    }

    @Test func aRowIsMarkedOnlyWhenTheListMixesAgentsOrHosts() {
        let terminal = "com.apple.Terminal"
        let browser = "com.apple.Safari"
        let hostCases: [[String?]] = [
            [], [nil], [terminal], [terminal, terminal], [terminal, browser], [terminal, nil], [nil, terminal], [nil, nil],
        ]
        for mixedAgents in [false, true] {
            for hosts in hostCases {
                let conversations = hosts.indices.map { index in
                    conversation("\(index)", "conversation \(index)", agent: mixedAgents && index > 0 ? "codex" : "claude")
                }
                let apps = Dictionary(uniqueKeysWithValues: hosts.enumerated().compactMap { index, host in
                    host.map { ("\(index)", $0) }
                })
                let roster = AgentRoster(frozen: conversations, live: conversations, focused: "0", apps: apps)
                let mixedHosts = Set(hosts).count > 1
                let expected: [AgentRoster.Mark?] = conversations.indices.map { index in
                    if mixedAgents && hosts.count > 1 {
                        let agent = conversations[index].agent
                        return .agent(name: agent.capitalized, id: agent, letters: String(agent.prefix(2)).capitalized)
                    }
                    return mixedHosts ? hosts[index].map(AgentRoster.Mark.host) : nil
                }
                #expect(roster.rows.map(\.mark) == expected, "\(hosts) mixedAgents: \(mixedAgents)")
                #expect(roster.rows.map(\.app) == hosts)
            }
        }
    }

    @Test func anAgentThatDefinesASymbolIsMarkedWithItOnlyWhenTheListMixesAgents() {
        let symbol = AgentSymbol(glyph: "\u{03C0}", colors: ["#FF4FD8", "#6B5CFF"])
        let mixed = [conversation("0", "c0", agent: "omp"), conversation("1", "c1", agent: "claude")]
        let roster = AgentRoster(frozen: mixed, live: mixed, focused: nil, agentNames: ["omp": "omp"], agentSymbols: ["omp": symbol])
        #expect(roster.rows.map(\.mark?.symbol) == [symbol, nil])
        #expect(roster.rows.map(\.mark?.letters) == ["O", "C"])
        let alone = [conversation("0", "c0", agent: "omp"), conversation("1", "c1", agent: "omp")]
        #expect(AgentRoster(frozen: alone, live: alone, focused: nil, agentSymbols: ["omp": symbol]).rows.allSatisfy { $0.mark == nil })
    }

    @Test func extensionAgentsHaveDistinctArtwork() throws {
        let pi = try #require(AgentKind.pi.symbol)
        let omp = try #require(AgentKind.omp.symbol)
        #expect(pi.artwork == "pi")
        #expect(omp.artwork == "omp")
        #expect(AgentKind.copilot.symbol?.artwork == "copilot")
        #expect(AgentKind.claude.symbol?.artwork == "claude")
    }

    @Test func compactRowsHideOnlyReadyAndKeepTheFullDirectoryOnHover() {
        let frozen = [
            conversation("a", "reviews", cwd: "/src/backend", state: .idle),
            conversation("b", "tests", state: .working),
            conversation("c", "docs", state: .waitingApproval),
        ]
        let roster = AgentRoster(frozen: frozen, live: Array(frozen.prefix(2)), focused: "a")
        #expect(roster.rows.map(\.visibleState) == [nil, "Working", "Ended"])
        #expect(roster.rows[0].tooltip == "reviews\n/src/backend")
        #expect(roster.rows[0].detail == "backend")
        #expect(roster.rows[0].state == "Ready")
        let waiting = AgentRoster(frozen: frozen, live: frozen, focused: nil)
        #expect(waiting.rows[2].visibleState == "Waiting for approval")
    }

    @Test func anAgentMarkIsTheShortestPrefixOfItsNameThatNoOtherAgentInTheListShares() {
        func letters(_ agents: [(String, String)]) -> [String?] {
            let conversations = agents.enumerated().map { index, agent in conversation("\(index)", "c\(index)", agent: agent.0) }
            let names = Dictionary(agents.map { ($0.0, $0.1) }, uniquingKeysWith: { first, _ in first })
            return AgentRoster(frozen: conversations, live: conversations, focused: nil, agentNames: names).rows.map(\.mark?.letters)
        }
        #expect(letters([("claude", "Claude Code"), ("omp", "omp")]) == ["C", "O"])
        #expect(letters([("claude", "Claude Code"), ("codex", "Codex")]) == ["Cl", "Co"])
        #expect(letters([("claude", "Claude Code"), ("codex", "Codex"), ("claude", "Claude Code")]) == ["Cl", "Co", "Cl"])
        #expect(letters([("pi", "pi"), ("omp", "omp")]) == ["P", "O"])
        let mark = AgentRoster(frozen: [conversation("0", "c0"), conversation("1", "c1", agent: "codex")],
                               live: [], focused: nil).rows.first?.mark
        #expect(mark?.tint == AgentRoster.Mark.agent(name: "Claude", id: "claude", letters: "C").tint)
        #expect(AgentRoster.Mark.host("com.apple.Terminal").letters == nil)
    }

    @Test func theRecordingDetailKeepsAProjectThatDiffersFromTheName() {
        let frozen = [conversation("a", "reviews", cwd: "/src/backend")]
        #expect(AgentRoster(frozen: frozen, live: frozen, focused: nil).rows.map(\.detail) == ["backend"])
    }

    @Test func theRecordingListPutsWaitingThenRecentlyUsedThenTheRestAlphabetically() {
        let at = { (seconds: Double) in Date(timeIntervalSince1970: seconds) }
        let directory = [
            conversation("a", "alpha"),
            conversation("b", "bravo", state: .waitingApproval),
            conversation("c", "charlie"),
            conversation("d", "delta", state: .waitingQuestion),
            conversation("e", "echo", state: .userDialog),
            conversation("f", "foxtrot"),
            conversation("g", "golf", state: .working),
            conversation("h", "hotel"),
        ]
        let used = ["b": at(10), "d": at(30), "c": at(20), "f": at(40), "h": at(50)]
        let ordered = AgentRoster.recordingOrder(directory, lastUsed: used)
        #expect(ordered.map(\.id) == ["d", "b", "e", "h", "f", "c", "a", "g"])
    }

    @Test func aSessionStartedSinceTheLastUseRanksAsTheMostRecentOne() {
        let at = { (seconds: Double) in Date(timeIntervalSince1970: seconds) }
        let directory = [
            conversation("a", "alpha", startedAt: at(5)),
            conversation("b", "bravo", startedAt: at(25)),
            conversation("c", "charlie", startedAt: at(15)),
            conversation("d", "delta", state: .waitingApproval, startedAt: at(35)),
            conversation("e", "echo", state: .waitingQuestion, startedAt: at(5)),
        ]
        let used = ["a": at(20), "c": at(30), "e": at(10)]
        let ordered = AgentRoster.recordingOrder(directory, lastUsed: used)
        #expect(ordered.map(\.id) == ["d", "e", "c", "b", "a"])
    }

    @Test func withNothingUsedTheRecordingListIsWaitingThenAlphabetical() {
        let directory = [conversation("a", "alpha"), conversation("b", "bravo", state: .waitingQuestion), conversation("c", "charlie")]
        #expect(AgentRoster.recordingOrder(directory, lastUsed: [:]).map(\.id) == ["b", "a", "c"])
    }

    @Test func rowsAreNumberedInTheirFrozenOrderAndNameTheirProject() {
        let frozen = [conversation("a", "keyscribe"), conversation("b", "chatplay", cwd: "/src/chatplay")]
        let roster = AgentRoster(frozen: frozen, live: frozen, focused: nil)
        #expect(roster.rows.map(\.number) == [1, 2])
        #expect(roster.rows.map(\.name) == ["keyscribe", "chatplay"])
        #expect(roster.rows.map(\.detail) == ["", ""])
        #expect(roster.targetName == nil)
        #expect(roster.rows.allSatisfy { !$0.target })
    }

    @Test func recordingMetadataKeepsTheProjectAndLeavesGeneratedTitlesToDetails() {
        let frozen = [
            conversation("a", "keyscribe", title: "Fix terminal focus after reconnect"),
            conversation("b", "chatplay", cwd: "/src/chatplay", title: "chatplay"),
        ]
        let roster = AgentRoster(frozen: frozen, live: frozen, focused: nil)
        #expect(roster.rows.map(\.detail) == ["", ""])
    }

    @Test func theAgentIsNamedOnlyWhenTheListMixesAgents() {
        let frozen = [conversation("a", "keyscribe"), conversation("b", "backend", cwd: "/src/backend", agent: "codex")]
        let roster = AgentRoster(frozen: frozen, live: frozen, focused: nil)
        #expect(roster.rows.map(\.detail) == ["", ""])
        #expect(roster.rows.map(\.mark) == [.agent(name: "Claude", id: "claude", letters: "Cl"), .agent(name: "Codex", id: "codex", letters: "Co")])
    }

    @Test func theAgentIsNamedAsItNamesItselfWhenItsNameIsKnown() {
        let frozen = [conversation("a", "keyscribe"), conversation("b", "backend", cwd: "/src/backend", agent: "omp")]
        let roster = AgentRoster(frozen: frozen, live: frozen, focused: nil, agentNames: ["claude": "Claude Code", "omp": "omp"])
        #expect(roster.rows.map(\.mark) == [.agent(name: "Claude Code", id: "claude", letters: "C"), .agent(name: "omp", id: "omp", letters: "O")])
    }

    @Test func statesUpdateInPlaceWithoutRenumberingAndNewSessionsStayOut() {
        let frozen = [conversation("a", "keyscribe"), conversation("b", "chatplay")]
        let live = [conversation("c", "aardvark"), conversation("b", "chatplay", state: .working), conversation("a", "keyscribe")]
        let roster = AgentRoster(frozen: frozen, live: live, focused: nil)
        #expect(roster.rows.map(\.id) == ["a", "b"])
        #expect(roster.rows.map(\.state) == ["Ready", "Working"])
    }

    @Test func aConversationThatEndedKeepsItsRowAndNameButCannotReceive() {
        let frozen = [conversation("a", "keyscribe"), conversation("b", "chatplay")]
        let roster = AgentRoster(frozen: frozen, live: [conversation("b", "chatplay")], focused: "a")
        #expect(roster.rows[0] == .init(id: "a", number: 1, name: "keyscribe", detail: "", state: "Ended", available: false, target: true, directory: "/src/keyscribe"))
        #expect(roster.rows[1].number == 2)
        #expect(roster.targetName == "keyscribe")
    }

    @Test func theConversationInFrontIsMarked() {
        let frozen = [conversation("a", "keyscribe"), conversation("b", "chatplay")]
        let roster = AgentRoster(frozen: frozen, live: frozen, focused: "b")
        #expect(roster.rows.map(\.target) == [false, true])
        #expect(roster.targetName == "chatplay")
    }

    @Test func aConversationInFrontOutsideTheListHighlightsNothing() {
        let frozen = [conversation("a", "keyscribe")]
        let roster = AgentRoster(frozen: frozen, live: frozen, focused: "z")
        #expect(roster.targetName == nil)
        #expect(roster.rows.allSatisfy { !$0.target })
    }

    @Test func aNewConversationInFrontIsTheTargetAndHighlightsNoRow() {
        let frozen = [conversation("a", "keyscribe")]
        let roster = AgentRoster(frozen: frozen, live: frozen, focused: nil, starting: "a new bb conversation")
        #expect(roster.targetName == "a new bb conversation")
        #expect(roster.rows.allSatisfy { !$0.target })
    }

    @Test func anOpenDialogIsLabelledByThePromptsKindWhenItIsKnown() {
        let dialog = conversation("a", "k", state: .userDialog)
        #expect(AgentRoster.stateLabel(dialog, prompt: AgentPrompt(kind: "confirm")) == "Waiting for approval")
        #expect(AgentRoster.stateLabel(dialog, prompt: AgentPrompt(kind: "select")) == "Waiting for an answer")
        #expect(AgentRoster.stateLabel(dialog, prompt: AgentPrompt(kind: "custom")) == "Dialog open")
        #expect(AgentRoster.stateLabel(conversation("a", "k", state: .waitingQuestion), prompt: AgentPrompt(kind: "confirm")) == "Waiting for an answer")
        let roster = AgentRoster(frozen: [dialog], live: [dialog], focused: nil, prompts: ["a": AgentPrompt(kind: "confirm")])
        #expect(roster.rows.first?.state == "Waiting for approval")
    }

    @Test func stateLabelsSayWhetherItCanReceiveBeforeWhatItIsDoing() {
        #expect(AgentRoster.stateLabel(conversation("a", "k", state: .working, live: false)) == "Not connected")
        #expect(AgentRoster.stateLabel(conversation("a", "k", state: .idle)) == "Ready")
        #expect(AgentRoster.stateLabel(conversation("a", "k", state: .waitingApproval)) == "Waiting for approval")
        #expect(AgentRoster.stateLabel(conversation("a", "k", state: .waitingQuestion)) == "Waiting for an answer")
        #expect(AgentRoster.stateLabel(conversation("a", "k", state: .userDialog)) == "Dialog open")
        #expect(AgentRoster.stateLabel(conversation("a", "k", state: .disconnected)) == "Disconnected")
        #expect(AgentRoster.isAvailable(conversation("a", "k", state: .working)))
        #expect(!AgentRoster.isAvailable(conversation("a", "k", state: .disconnected)))
        #expect(!AgentRoster.isAvailable(conversation("a", "k", live: false)))
    }

    @Test func aDisconnectedConversationInFrontIsNamedAsDisconnectedNotLeftBlank() {
        let listed = AgentConversation(id: "a", agent: "claude", pid: 1, cwd: "/src/api", handle: "api", state: .idle, connectorLive: true)
        let away = AgentConversation(id: "b", agent: "claude", pid: 2, cwd: "/src/api", handle: "api blue", state: .idle, connectorLive: false)
        let roster = AgentRoster(frozen: [listed], live: [listed], focused: "b", disconnected: [away])
        #expect(roster.targetName == "api blue, disconnected")
        #expect(roster.rows.allSatisfy { !$0.target })
    }
}
