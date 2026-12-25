import Foundation
import KeyScribeKit
import Testing

struct OpencodeEventsTests {
    func event(_ type: String, id: String = "evt_1", _ data: String) -> Data {
        Data(#"{"id":"\#(id)","created":1,"type":"\#(type)","location":{"directory":"/w"},"data":\#(data)}"#.utf8)
    }

    func key(_ native: String) -> String { "opencode:" + native }

    @Test func theStreamClassifierKeepsTurnEventsButDropsDeltasAndToolOutput() {
        for type in ["session.execution.started", "session.text.ended", "session.inbox.delivered"] {
            #expect(OpencodeEvent(Data(#"{"type":"\#(type)","data":{}}"#.utf8)) != nil)
        }
        for type in ["session.text.delta", "session.tool.delta", "session.reasoning.delta", "server.heartbeat"] {
            #expect(OpencodeEvent(Data(#"{"type":"\#(type)","data":{}}"#.utf8)) == nil)
        }
    }

    @Test func anExecutionStartingStartsATurnNamedByItsEvent() {
        var turns = OpencodeTurns()
        #expect(turns.apply(event("session.execution.started", id: "evt_9", #"{"sessionID":"ses_a"}"#), key: key) == [
            .event(.turnStarted(session: "opencode:ses_a", turn: "evt_9")),
        ])
    }

    @Test func aSucceededExecutionCompletesWithTheLastTextItEnded() {
        var turns = OpencodeTurns()
        _ = turns.apply(event("session.execution.started", id: "evt_t", #"{"sessionID":"ses_a"}"#), key: key)
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_a","assistantMessageID":"m1","ordinal":0,"text":"Looking."}"#), key: key)
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_a","assistantMessageID":"m2","ordinal":0,"text":"done banana"}"#), key: key)
        #expect(turns.apply(event("session.execution.succeeded", #"{"sessionID":"ses_a"}"#), key: key) == [
            .event(.turnComplete(session: "opencode:ses_a", reason: "complete", answer: "done banana", turn: "evt_t")),
        ])
    }

    @Test func textFromAnotherSessionIsNotThisSessionsAnswer() {
        var turns = OpencodeTurns()
        _ = turns.apply(event("session.execution.started", id: "evt_a", #"{"sessionID":"ses_a"}"#), key: key)
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_b","text":"other"}"#), key: key)
        #expect(turns.apply(event("session.execution.succeeded", #"{"sessionID":"ses_a"}"#), key: key) == [
            .event(.turnComplete(session: "opencode:ses_a", reason: "complete", answer: "", turn: "evt_a")),
        ])
    }

    @Test func aDifferentExecutionStartAbortsTheTurnWhoseEndWasMissed() {
        var turns = OpencodeTurns()
        let session = #"{"sessionID":"ses_a"}"#
        _ = turns.apply(event("session.execution.started", id: "evt_old", session), key: key)
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_a","text":"old text"}"#), key: key)
        #expect(turns.apply(event("session.execution.started", id: "evt_new", session), key: key) == [
            .event(.turnComplete(session: "opencode:ses_a", reason: "disconnected", answer: "", turn: "evt_old")),
            .event(.turnStarted(session: "opencode:ses_a", turn: "evt_new")),
        ])
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_a","text":"new text"}"#), key: key)
        #expect(turns.apply(event("session.execution.started", id: "evt_new", session), key: key) == [])
        #expect(turns.apply(event("session.execution.succeeded", session), key: key) == [
            .event(.turnComplete(session: "opencode:ses_a", reason: "complete", answer: "new text", turn: "evt_new")),
        ])
    }

    @Test func aDuplicateOrUnknownExecutionEndDoesNotCompleteAReply() {
        var turns = OpencodeTurns()
        let session = #"{"sessionID":"ses_a"}"#
        _ = turns.apply(event("session.execution.started", id: "evt_t", session), key: key)
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_a","text":"first"}"#), key: key)
        #expect(turns.apply(event("session.execution.succeeded", session), key: key) == [
            .event(.turnComplete(session: "opencode:ses_a", reason: "complete", answer: "first", turn: "evt_t")),
        ])
        for suffix in ["succeeded", "interrupted", "failed"] {
            #expect(!turns.apply(event("session.execution.\(suffix)", session), key: key).contains {
                if case .event(.turnComplete) = $0 { return true }
                return false
            })
        }
    }

    @Test func aLongAnswerIsCutToItsOpeningAndEnding() {
        var turns = OpencodeTurns()
        _ = turns.apply(event("session.execution.started", #"{"sessionID":"ses_a"}"#), key: key)
        let long = String(repeating: "a", count: 5000) + String(repeating: "\u{1F600}", count: 5000) + String(repeating: "c", count: 5000)
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_a","text":"\#(long)"}"#), key: key)
        guard case .event(.turnComplete(_, _, let answer, _, _)) = turns.apply(event("session.execution.succeeded", #"{"sessionID":"ses_a"}"#), key: key).first
        else { Issue.record("no completion"); return }
        #expect(answer.count == OpencodeTurns.answerLimit)
        #expect(answer.hasPrefix(String(repeating: "a", count: 100)))
        #expect(answer.hasSuffix(String(repeating: "c", count: 100)))
        #expect(answer.contains("[\u{2026}]"))
    }

    @Test(arguments: [("interrupted", "aborted"), ("failed", "error")])
    func anInterruptedOrFailedExecutionEndsTheTurnWithoutAnAnswer(eventName: String, reason: String) {
        var turns = OpencodeTurns()
        _ = turns.apply(event("session.execution.started", id: "evt_t", #"{"sessionID":"ses_a"}"#), key: key)
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_a","text":"half"}"#), key: key)
        #expect(turns.apply(event("session.execution.\(eventName)", #"{"sessionID":"ses_a"}"#), key: key) == [
            .event(.turnComplete(session: "opencode:ses_a", reason: reason, answer: "", turn: "evt_t")),
        ])
    }

    @Test func aPermissionRequestWaitsForApprovalOfItsActionAndResources() {
        var turns = OpencodeTurns()
        let asked = #"{"id":"per_1","sessionID":"ses_a","action":"bash","resources":["rm -rf build","ls"]}"#
        #expect(turns.apply(event("permission.asked", asked), key: key) == [
            .event(.waiting(session: "opencode:ses_a", prompt: AgentPrompt(kind: "confirm", tool: "bash", detail: "rm -rf build\nls"))),
        ])
        #expect(turns.asking("ses_a") == AgentPrompt(kind: "confirm", tool: "bash", detail: "rm -rf build\nls"))
        #expect(turns.apply(event("permission.replied", #"{"sessionID":"ses_a","requestID":"per_1","reply":"once"}"#), key: key) == [
            .event(.waiting(session: "opencode:ses_a", prompt: nil)),
        ])
        #expect(turns.asking("ses_a") == nil)
    }

    @Test func aFormAsksTheQuestionInItsTitle() {
        var turns = OpencodeTurns()
        let created = #"{"form":{"id":"frm_1","sessionID":"ses_a","title":"Pick one","fields":[{"key":"c","type":"string"}]}}"#
        #expect(turns.apply(event("form.created", created), key: key) == [
            .event(.waiting(session: "opencode:ses_a", prompt: AgentPrompt(kind: "select", title: "Pick one"))),
        ])
        #expect(turns.apply(event("form.cancelled", #"{"id":"frm_1","sessionID":"ses_a"}"#), key: key) == [
            .event(.waiting(session: "opencode:ses_a", prompt: nil)),
        ])
    }

    @Test func theAgentsQuestionToolAsksItsFirstQuestionNotTheFormsGenericTitle() {
        var turns = OpencodeTurns()
        let created = #"""
            {"form":{"id":"frm_q","sessionID":"ses_a","title":"Questions","metadata":{"kind":"question"},
             "fields":[{"key":"q0","title":"Color preference","description":"Do you prefer red or blue?","type":"string"},
                       {"key":"q1","title":"Second","type":"string"}]}}
            """#
        #expect(turns.apply(event("form.created", created), key: key) == [
            .event(.waiting(session: "opencode:ses_a", prompt: AgentPrompt(kind: "select", title: "Do you prefer red or blue?"))),
        ])
        let untitled = #"{"form":{"id":"frm_r","sessionID":"ses_b","title":"Questions","metadata":{"kind":"question"},"fields":[{"key":"q0","title":"Color","type":"string"}]}}"#
        #expect(turns.apply(event("form.created", untitled), key: key) == [
            .event(.waiting(session: "opencode:ses_b", prompt: AgentPrompt(kind: "select", title: "Color"))),
        ])
    }

    @Test func answeringOneOfTwoOpenRequestsKeepsTheSessionWaitingOnTheOther() {
        var turns = OpencodeTurns()
        _ = turns.apply(event("permission.asked", #"{"id":"per_1","sessionID":"ses_a","action":"bash","resources":[]}"#), key: key)
        _ = turns.apply(event("form.created", #"{"form":{"id":"frm_1","sessionID":"ses_a","title":"Q","fields":[]}}"#), key: key)
        #expect(turns.apply(event("permission.replied", #"{"sessionID":"ses_a","requestID":"per_1","reply":"once"}"#), key: key) == [
            .event(.waiting(session: "opencode:ses_a", prompt: AgentPrompt(kind: "select", title: "Q"))),
        ])
    }

    @Test func aPromptCarriesTheLastTextItsTurnEndedBeforeAsking() {
        var turns = OpencodeTurns()
        _ = turns.apply(event("session.execution.started", id: "evt_t", #"{"sessionID":"ses_a"}"#), key: key)
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_a","text":"Looking."}"#), key: key)
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_a","text":" I will clear the build folder. "}"#), key: key)
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_b","text":"other"}"#), key: key)
        let approval = AgentPrompt(kind: "confirm", tool: "bash", detail: "rm -rf build", said: "I will clear the build folder.")
        #expect(turns.apply(event("permission.asked", #"{"id":"per_1","sessionID":"ses_a","action":"bash","resources":["rm -rf build"]}"#), key: key) == [
            .event(.waiting(session: "opencode:ses_a", prompt: approval)),
        ])
        #expect(turns.asking("ses_a") == approval)
        #expect(turns.apply(event("form.created", #"{"form":{"id":"frm_1","sessionID":"ses_a","title":"Which?","fields":[]}}"#), key: key) == [
            .event(.waiting(session: "opencode:ses_a", prompt: AgentPrompt(kind: "select", title: "Which?", said: "I will clear the build folder."))),
        ])
    }

    @Test func aPromptSaysNothingFromAnEarlierTurnOrBeforeAnyText() {
        var turns = OpencodeTurns()
        _ = turns.apply(event("session.execution.started", id: "evt_1", #"{"sessionID":"ses_a"}"#), key: key)
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_a","text":"first turn"}"#), key: key)
        _ = turns.apply(event("session.execution.succeeded", #"{"sessionID":"ses_a"}"#), key: key)
        _ = turns.apply(event("session.execution.started", id: "evt_2", #"{"sessionID":"ses_a"}"#), key: key)
        #expect(turns.apply(event("permission.asked", #"{"id":"per_1","sessionID":"ses_a","action":"bash","resources":[]}"#), key: key) == [
            .event(.waiting(session: "opencode:ses_a", prompt: AgentPrompt(kind: "confirm", tool: "bash"))),
        ])
    }

    @Test func whatAPromptSaysIsCutToTheDetailLimit() {
        var turns = OpencodeTurns()
        let long = String(repeating: "a", count: OpencodeTurns.detailLimit + 50)
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_a","text":"\#(long)"}"#), key: key)
        _ = turns.apply(event("permission.asked", #"{"id":"per_1","sessionID":"ses_a","action":"bash","resources":[]}"#), key: key)
        #expect(turns.asking("ses_a")?.said?.count == OpencodeTurns.detailLimit)
    }

    @Test func endingATurnClearsWhatItWasAsking() {
        var turns = OpencodeTurns()
        _ = turns.apply(event("permission.asked", #"{"id":"per_1","sessionID":"ses_a","action":"bash","resources":[]}"#), key: key)
        _ = turns.apply(event("session.execution.interrupted", #"{"sessionID":"ses_a"}"#), key: key)
        #expect(turns.asking("ses_a") == nil)
    }

    func enqueued(_ inbox: String, _ text: String, session: String = "ses_a") -> Data {
        event("session.inbox.enqueued", #"{"sessionID":"\#(session)","inboxID":"\#(inbox)","item":{"type":"user","payload":{"text":"\#(text)"},"delivery":"steer"}}"#)
    }

    func delivered(_ inbox: String, session: String = "ses_a") -> Data {
        event("session.inbox.delivered", #"{"sessionID":"\#(session)","inboxID":"\#(inbox)"}"#)
    }

    @Test func ourMessageTheTurnTakesInNamesThatTurnByTheMessage() {
        var turns = OpencodeTurns()
        _ = turns.apply(enqueued("msg_keyscribe_r1", "fix the build"), key: key)
        _ = turns.apply(event("session.execution.started", id: "evt_t", #"{"sessionID":"ses_a"}"#), key: key)
        #expect(turns.apply(delivered("msg_keyscribe_r1"), key: key) == [.delivered(session: "ses_a", message: "msg_keyscribe_r1", turn: "evt_t")])
    }

    @Test func ourMessageSteeredIntoTheRunningTurnNamesThatSameTurn() {
        var turns = OpencodeTurns()
        _ = turns.apply(event("session.execution.started", id: "evt_t", #"{"sessionID":"ses_a"}"#), key: key)
        _ = turns.apply(enqueued("msg_keyscribe_r2", "also add tests"), key: key)
        #expect(turns.apply(delivered("msg_keyscribe_r2"), key: key) == [.delivered(session: "ses_a", message: "msg_keyscribe_r2", turn: "evt_t")])
    }

    @Test func aTypedPromptTheTurnTakesInNamesThatTurnByItsDigest() {
        var turns = OpencodeTurns()
        _ = turns.apply(enqueued("msg_1f48typed", "fix the build"), key: key)
        _ = turns.apply(event("session.execution.started", id: "evt_t", #"{"sessionID":"ses_a"}"#), key: key)
        #expect(turns.apply(delivered("msg_1f48typed"), key: key) == [
            .event(.turnStarted(session: "opencode:ses_a", turn: "evt_t", prompt: AgentPromptDigest.of("fix the build"))),
        ])
    }

    @Test func aPromptKeyScribeDidNotSendIsTheUsersTyping() {
        var turns = OpencodeTurns()
        #expect(turns.apply(enqueued("msg_1f48d8224001", "typed here"), key: key) == [.event(.typed(session: "opencode:ses_a"))])
        #expect(turns.apply(enqueued("msg_keyscribe_r3", "dictated"), key: key) == [])
        let synthetic = event("session.inbox.enqueued", #"{"sessionID":"ses_a","inboxID":"msg_2","item":{"type":"compaction"}}"#)
        #expect(turns.apply(synthetic, key: key) == [])
    }

    @Test func deliveryAdoptsAnAlreadyRunningTurnAndUsesItsEventIdUntilTheEnd() {
        var turns = OpencodeTurns()
        #expect(turns.apply(delivered("msg_keyscribe_r4"), key: key) == [
            .event(.turnStarted(session: "opencode:ses_a", turn: "evt_1")),
            .delivered(session: "ses_a", message: "msg_keyscribe_r4", turn: "evt_1"),
        ])
        #expect(turns.apply(delivered("msg_unknown"), key: key) == [])
        #expect(turns.apply(event("session.execution.succeeded", id: "evt_end", #"{"sessionID":"ses_a"}"#), key: key) == [
            .event(.turnComplete(session: "opencode:ses_a", reason: "complete", answer: "", turn: "evt_1")),
        ])
    }

    @Test func remembersOnlyABoundedNumberOfUndeliveredPrompts() {
        var turns = OpencodeTurns()
        _ = turns.apply(event("session.execution.started", id: "evt_t", #"{"sessionID":"ses_a"}"#), key: key)
        _ = turns.apply(enqueued("msg_typed_old", "oldest"), key: key)
        for index in 0..<OpencodeTurns.pendingLimit { _ = turns.apply(enqueued("msg_typed_\(index)", "p\(index)"), key: key) }
        #expect(turns.apply(delivered("msg_typed_old"), key: key) == [])
        #expect(turns.apply(delivered("msg_typed_0"), key: key).count == 1)
    }

    @Test func aRenameWithoutALocationIsTheUsersTitleAndTheGeneratedOneHasALocation() {
        var turns = OpencodeTurns()
        let generated = Data(#"{"id":"e1","type":"session.renamed","location":{"directory":"/w"},"data":{"sessionID":"ses_a","title":"Fix bug"}}"#.utf8)
        let typed = Data(#"{"id":"e2","type":"session.renamed","data":{"sessionID":"ses_a","title":"Login work"}}"#.utf8)
        #expect(!turns.titledByUser("ses_a"))
        #expect(turns.apply(typed, key: key) == [.listing])
        #expect(turns.titledByUser("ses_a"))
        _ = turns.apply(generated, key: key)
        #expect(!turns.titledByUser("ses_a"))
        _ = turns.apply(typed, key: key)
        _ = turns.seedPrompts(parents: [:], reads: [], key: key)
        #expect(turns.titledByUser("ses_a"))
    }

    @Test func theRunningTurnsAreTheExecutionsStartedAndNotEnded() {
        var turns = OpencodeTurns()
        _ = turns.apply(event("session.execution.started", id: "evt_a", #"{"sessionID":"ses_a"}"#), key: key)
        _ = turns.apply(event("session.execution.started", id: "evt_b", #"{"sessionID":"ses_b"}"#), key: key)
        _ = turns.apply(event("session.execution.succeeded", #"{"sessionID":"ses_b"}"#), key: key)
        #expect(turns.running.mapValues(\.id) == ["ses_a": "evt_a"])
    }

    @Test func ourOwnPromptsAreRecognizedByTheirMessageId() {
        #expect(OpencodeTurns.isOurs("msg_keyscribe_abc"))
        #expect(!OpencodeTurns.isOurs("msg_1f48d8224001"))
    }

    @Test func sessionsAppearingRenamedOrRemovedChangeTheListing() {
        var turns = OpencodeTurns()
        for type in ["session.created", "session.renamed", "session.deleted", "session.archived", "session.moved"] {
            #expect(turns.apply(event(type, #"{"sessionID":"ses_a"}"#), key: key) == [.listing])
        }
    }

    @Test func unknownOrMalformedEventsChangeNothing() {
        var turns = OpencodeTurns()
        #expect(turns.apply(event("session.text.delta", #"{"sessionID":"ses_a","delta":"x"}"#), key: key) == [])
        #expect(turns.apply(event("permission.asked", #"{"id":"per_1"}"#), key: key) == [])
        #expect(turns.apply(Data("garbage".utf8), key: key) == [])
    }

    @Test func aRequestStillOpenAfterReconnectingIsSeededFromThePendingLists() {
        var turns = OpencodeTurns()
        let seeded = turns.seedPrompts(parents: ["ses_b": "ses_middle", "ses_middle": "ses_a"], reads: [
            (nil, Data(#"{"data":[{"id":"frm_1","sessionID":"ses_b","title":"Which?","fields":[],"state":{"status":"pending"}}]}"#.utf8)),
        ], key: key)
        let prompt = AgentPrompt(kind: "select", title: "Which?")
        #expect(seeded == [.event(.waiting(session: key("ses_a"), prompt: prompt))])
        #expect(turns.asking("ses_a") == prompt)
        #expect(turns.asking("ses_a", includingChildren: false) == nil)
    }

    @Test func aChildsPromptStaysOnTheRootThroughParentTurnsAndSiblingEnds() {
        var turns = OpencodeTurns()
        func apply(_ type: String, _ body: String, id: String = "evt_root") -> [OpencodeChange] { turns.apply(event(type, id: id, body), key: key) }
        _ = apply("session.created", #"{"id":"ses_middle","parentID":"ses_a"}"#)
        _ = apply("session.created", #"{"id":"ses_child","parentID":"ses_middle"}"#)
        _ = apply("session.created", #"{"id":"ses_sibling","parentID":"ses_a"}"#)
        _ = apply("session.execution.started", #"{"sessionID":"ses_a"}"#)
        let child = #"{"sessionID":"ses_child"}"#
        #expect(apply("session.execution.started", child) == [])
        #expect(apply("session.text.ended", #"{"sessionID":"ses_child","text":"not the parent reply"}"#) == [])
        #expect(turns.apply(enqueued("msg_child", "not a parent prompt", session: "ses_child"), key: key) == [])
        #expect(turns.apply(delivered("msg_keyscribe_child", session: "ses_child"), key: key) == [])
        let prompt = AgentPrompt(kind: "confirm", tool: "edit")
        #expect(apply("permission.asked", #"{"id":"per_1","sessionID":"ses_child","action":"edit"}"#) == [.event(.waiting(session: key("ses_a"), prompt: prompt))])
        #expect(apply("session.execution.succeeded", #"{"sessionID":"ses_sibling"}"#) == [])
        #expect(apply("session.execution.succeeded", #"{"sessionID":"ses_middle"}"#) == [])
        #expect(apply("session.execution.succeeded", #"{"sessionID":"ses_a"}"#) == [.event(.turnComplete(session: key("ses_a"), reason: "complete", answer: "", turn: "evt_root"))])
        #expect(turns.asking("ses_a") == prompt)
        #expect(apply("permission.replied", #"{"sessionID":"ses_child","requestID":"per_1"}"#) == [.event(.waiting(session: key("ses_a"), prompt: nil))])
        _ = apply("form.created", #"{"form":{"id":"frm_1","sessionID":"ses_child","title":"Which?"}}"#)
        #expect(apply("session.execution.succeeded", child) == [.event(.waiting(session: key("ses_a"), prompt: nil))])
    }

    @Test(arguments: [false, true])
    func aResumedChildStillAsksUnderItsRoot(acrossReconnect: Bool) {
        var turns = OpencodeTurns()
        let child = #"{"sessionID":"ses_child"}"#
        let root = key("ses_root")
        let asked = event("permission.asked", #"{"id":"per_1","sessionID":"ses_child","action":"edit"}"#)
        let notice = OpencodeChange.event(.waiting(session: root, prompt: AgentPrompt(kind: "confirm", tool: "edit")))
        _ = turns.apply(event("session.created", #"{"id":"ses_child","parentID":"ses_root"}"#), key: key)
        #expect(turns.apply(asked, key: key) == [notice])
        #expect(turns.apply(event("session.execution.succeeded", child), key: key) == [.event(.waiting(session: root, prompt: nil))])
        if acrossReconnect { _ = turns.seedPrompts(parents: ["ses_new": "ses_root"], reads: [], key: key) }
        #expect(turns.apply(asked, key: key) == [notice])
        #expect(turns.asking("ses_root") != nil)
        #expect(turns.apply(event("session.deleted", child), key: key) == [.event(.waiting(session: root, prompt: nil)), .listing])
        #expect(turns.apply(asked, key: key) != [notice])
        #expect(turns.asking("ses_root") == nil)
    }

    @Test func aGrandchildOfAChildFirstLinkedAtAReconnectAsksUnderTheRoot() {
        var turns = OpencodeTurns()
        let asked = event("permission.asked", #"{"id":"per_1","sessionID":"ses_grandchild","action":"edit"}"#)
        _ = turns.apply(event("session.created", #"{"sessionID":"ses_grandchild","parentID":"ses_child"}"#), key: key)
        _ = turns.seedPrompts(parents: ["ses_child": "ses_root"], reads: [], key: key)
        #expect(turns.apply(asked, key: key) == [.event(.waiting(session: key("ses_root"), prompt: AgentPrompt(kind: "confirm", tool: "edit")))])
    }

    @Test func reseedingKeepsTypedFingerprintsButDropsEarlierReplyText() {
        var turns = OpencodeTurns()
        _ = turns.apply(event("session.execution.started", id: "evt_t", #"{"sessionID":"ses_a"}"#), key: key)
        _ = turns.apply(event("session.text.ended", #"{"sessionID":"ses_a","text":"older step"}"#), key: key)
        _ = turns.apply(enqueued("msg_typed", "typed"), key: key)
        _ = turns.seedPrompts(parents: [:], reads: [], key: key)
        #expect(turns.apply(delivered("msg_typed"), key: key) == [.event(.turnStarted(session: key("ses_a"), turn: "evt_t", prompt: AgentPromptDigest.of("typed")))])
        #expect(turns.apply(event("session.execution.succeeded", #"{"sessionID":"ses_a"}"#), key: key) == [.event(.turnComplete(session: key("ses_a"), reason: "complete", answer: "", turn: "evt_t"))])
    }
}
