import AppKit
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct AgentHUDTests {
    @Test func everyBuiltInAgentMarkLoadsAsVectorArtwork() throws {
        let integrations = AgentIntegrations.builtIn
        for kind in integrations.agents.map(\.kind) + integrations.hosts.map(\.kind) {
            let artwork = try #require(kind.symbol?.artwork)
            let image = try #require(AgentMarkArtwork.image(artwork))
            #expect(image.representations.contains { $0 is NSPDFImageRep })
            #expect(image.size.width > 0 && image.size.height > 0)
        }
    }

    private let conversations = [
        AgentConversation(id: "a", agent: "claude", pid: 1, cwd: "/src/keyscribe", handle: "keyscribe", state: .working, connectorLive: true),
        AgentConversation(id: "b", agent: "claude", pid: 2, cwd: "/src/chatplay", handle: "chatplay", state: .idle, connectorLive: true),
    ]

    private func recording(_ focused: String?, conversations: [AgentConversation]? = nil) -> HUDState {
        let list = conversations ?? self.conversations
        return .recording(mode: "Agent", level: 0.3, latchedTrigger: nil,
                          agents: AgentRoster(frozen: list, live: list, focused: focused))
    }

    @Test func theConversationInFrontIsTheHeadlineAndTheListSaysWhereItCameFrom() {
        let state = recording("b")
        #expect(state.primaryText == "chatplay")
        #expect(state.secondaryText == "Listening")
        #expect(state.agentRosterHint == "Speak to chatplay, or say \u{201C}tell keyscribe \u{2026}\u{201D}.")
        #expect(state.panelWidth == HUDState.recording(mode: "Polish", level: 0, latchedTrigger: nil).panelWidth)
        #expect(state.panelWidth == HUDState.transcribing(mode: "Agent").panelWidth)
    }

    @Test func withNothingFocusedTheHeadlineSaysSoAndTheHintTeachesAddressing() {
        #expect(recording(nil).primaryText == "No conversation focused")
        #expect(recording(nil).agentRosterHint
            == "Start with \u{201C}tell keyscribe \u{2026}\u{201D} or \u{201C}tell conversation 1 \u{2026}\u{201D}.")
        let long = AgentConversation(
            id: "l", agent: "claude", pid: 3, cwd: "/src/p", handle: "platform infrastructure migration review", state: .idle, connectorLive: true)
        #expect(recording(nil, conversations: [long]).agentRosterHint == "Start with \u{201C}tell conversation 1 \u{2026}\u{201D}.")
        #expect(recording(nil, conversations: []).agentRosterHint == "No agent sessions are running.")
    }

    @Test func whileNamesAreUnavailableTheHintOffersOnlyRowNumbers() {
        let state = HUDState.recording(mode: "Agent", level: 0.3, latchedTrigger: nil,
            agents: AgentRoster(frozen: conversations, live: conversations, focused: "b", namesAvailable: false))
        #expect(state.agentRosterHint == "Names are off until they can be loaded. Speak to chatplay, or say \u{201C}tell conversation 1 \u{2026}\u{201D}.")
        let none = HUDState.recording(mode: "Agent", level: 0.3, latchedTrigger: nil,
            agents: AgentRoster(frozen: conversations, live: conversations, focused: nil, namesAvailable: false))
        #expect(none.agentRosterHint == "Names are off until they can be loaded. Start with \u{201C}tell conversation 1 \u{2026}\u{201D}.")
        let only = HUDState.recording(mode: "Agent", level: 0.3, latchedTrigger: nil,
            agents: AgentRoster(frozen: [conversations[0]], live: [conversations[0]], focused: "a", namesAvailable: false))
        #expect(only.agentRosterHint == "Names are off until they can be loaded.")
    }

    @Test func voiceOverHearsTheConversationInFrontAndHowManySessionsOnce() {
        #expect(recording("b").voiceOverAnnouncement == "Recording to chatplay. 2 sessions")
        #expect(recording(nil, conversations: [conversations[0]]).voiceOverAnnouncement == "Recording. No conversation focused. 1 session")
    }

    @Test func aSessionChangingStateWhileRecordingIsNotAnnouncedAgain() {
        let entry = recording("b")
        var changed = conversations
        changed[1].state = .working
        let updated = recording("b", conversations: changed)
        #expect(entry.voiceOverAnnouncement(after: .hidden) == "Recording to chatplay. 2 sessions")
        #expect(updated.voiceOverAnnouncement(after: entry) == nil)

        let countdown = RecordingCountdown(secondsLeft: 10, totalSeconds: 10)
        let counting = HUDState.recording(mode: "Agent", level: 0, latchedTrigger: nil, countdown: countdown, agents: updated.agentRoster)
        #expect(counting.voiceOverAnnouncement(after: updated) == "Recording stops in 10 seconds")
        let countingChanged = HUDState.recording(mode: "Agent", level: 0, latchedTrigger: nil, countdown: countdown, agents: entry.agentRoster)
        #expect(countingChanged.voiceOverAnnouncement(after: counting) == nil)
    }

    @Test func theConversationInFrontArrivingWhileRecordingIsAnnouncedOnce() {
        let entry = recording(nil)
        let moved = recording("b")
        #expect(moved.voiceOverAnnouncement(after: entry) == "Recording to chatplay")
        let level = HUDState.recording(mode: "Agent", level: 0.9, latchedTrigger: nil, agents: moved.agentRoster)
        #expect(level.voiceOverAnnouncement(after: moved) == nil)
    }

    @Test func theFooterNeverPointsAtAConversationThatCannotReceiveOrRepeatsALongName() {
        var gone = conversations
        gone[1].connectorLive = false
        #expect(recording("b", conversations: gone).agentRosterHint
            == "Start with \u{201C}tell keyscribe \u{2026}\u{201D} or \u{201C}tell conversation 1 \u{2026}\u{201D}.")
        let long = AgentConversation(
            id: "l", agent: "claude", pid: 3, cwd: "/src/p", handle: "platform infrastructure migration review", state: .idle, connectorLive: true)
        #expect(recording("l", conversations: conversations + [long]).agentRosterHint
            == "Speak to this conversation, or say \u{201C}tell chatplay \u{2026}\u{201D}.")
    }

    @Test func aSingleFocusedConversationNeedsNoAddressingHint() {
        #expect(recording("a", conversations: [conversations[0]]).agentRosterHint == nil)
    }

    @Test func theAddressingExampleStaysNearTheFocusedRowAndNamesOnlyAnAvailableConversation() throws {
        let state = try #require(HUDPreview.state(named: "recording-agents-long"))
        #expect(state.agentRosterHint == "Speak to web, or say \u{201C}tell tests \u{2026}\u{201D}.")
        var unavailable = conversations
        unavailable[0].connectorLive = false
        #expect(recording("b", conversations: unavailable).agentRosterHint == nil)
        unavailable[1].connectorLive = false
        #expect(recording(nil, conversations: unavailable).agentRosterHint == "Connect a conversation in Agent settings.")
        let ended = HUDState.recording(mode: "Agent", level: 0, latchedTrigger: nil,
            agents: AgentRoster(frozen: conversations, live: [], focused: nil))
        #expect(ended.agentRosterHint == "No agent sessions are running.")
    }

    @Test func aLongListScrollsInsideTheSpaceTheScreenLeaves() {
        #expect(HUDState.agentListHeight(rows: 3, screenHeight: 900) == nil)
        #expect(HUDState.agentRowsShown(screenHeight: 2000) == 5)
        #expect(HUDState.agentListHeight(rows: 6, screenHeight: 900) == 5 * HUDListRowMetrics.step)
        let tall = try? #require(HUDState.agentListHeight(rows: 40, screenHeight: 2000))
        #expect(tall == HUDState.agentListHeight(rows: 40, screenHeight: 3000))
        let short = try? #require(HUDState.agentListHeight(rows: 12, screenHeight: 500))
        #expect((short ?? .infinity) <= HUDAnchor.listCap(screenHeight: 500))
        #expect((short ?? 0) >= HUDListRowMetrics.step)
        #expect(tall == CGFloat(HUDState.agentRowsShown(screenHeight: 2000)) * HUDListRowMetrics.step)
    }

    @Test func aRowReadsAsOneSentence() {
        let row = AgentRoster.Row(id: "a", number: 2, name: "keyscribe", detail: "website", state: "Working", available: true, target: true,
                                  mark: .agent(name: "Claude Code", id: "claude", letters: "C"))
        #expect(HUDState.spoken(row) == "2, keyscribe, Claude Code, website, Working, in front")
        let concise = AgentRoster.Row(id: "a", number: 2, name: "keyscribe", detail: "", state: "Working", available: true, target: true)
        #expect(HUDState.spoken(concise) == "2, keyscribe, Working, in front")
    }

    @Test func everyListEndsWithItsWayOut() throws {
        #expect(recording("b").drawerExit == .cancelRecording)
        #expect(recording("b").drawerExit?.title == "Cancel recording")
        let prompt = HUDPreview.choicePrompt
        #expect(HUDState.choice(prompt, status: .waiting(note: nil)).drawerExit == .dismissChoice(prompt.id))
        #expect(HUDState.choice(prompt, status: .waiting(note: nil)).drawerExit?.title == "Cancel")
        #expect(HUDState.choice(prompt, status: .listening(latchedTrigger: nil)).drawerExit == .cancelRecording)
        #expect(HUDState.choice(prompt, status: .working()).drawerExit == .cancelAnswer)
        #expect(HUDState.choice(prompt, status: .working()).drawerExit?.title == "Cancel")
        let help = try #require(HUDPreview.state(named: "help-short"))
        #expect(help.drawerExit == .closeHelp)
        #expect(help.drawerExit?.title == "Close")
        #expect(HUDState.recording(mode: "Polish", level: 0, latchedTrigger: nil).drawerExit == nil)
        #expect(HUDState.complete(outcome: .inserted, mode: "Polish").drawerExit == nil)
    }

    @Test func aChoiceSaysHowToAnswerForWhatItIsDoingNow() throws {
        let key = try KeyDescriptor(parsing: "right_option")
        let prompt = VoiceCommandChoicePrompt(id: 1, title: "Which one?", rows: HUDPreview.choicePrompt.rows, note: nil, shortcut: key)
        #expect(prompt.hint(.waiting(note: nil))?.text == "Press Right-\u{2325} and say \u{201C}two\u{201D}, or click a row.")
        #expect(prompt.hint(.waiting(note: nil))?.shortcut == key)
        #expect(prompt.hint(.listening(latchedTrigger: nil))?.text == "Say a number, such as \u{201C}two\u{201D}.")
        #expect(prompt.hint(.listening(latchedTrigger: nil))?.shortcut == nil)
        #expect(prompt.hint(.working()) == nil)
        let noted = VoiceCommandChoicePrompt(id: 1, title: "Which one?", rows: prompt.rows, note: "Same name; these windows can\u{2019}t be told apart.", shortcut: nil)
        #expect(noted.hint(.waiting(note: nil))?.text
            == "Same name; these windows can\u{2019}t be told apart. Use your Voice Commands shortcut and say \u{201C}two\u{201D}, or click a row.")
        #expect(!prompt.announcement.contains("cancel"))
        #expect(prompt.announcement.hasSuffix(prompt.hint(.waiting(note: nil))?.text ?? "-"))
    }

    @Test func aRepairButtonNamesWhereItGoesInAFewWords() {
        #expect(HUDErrorAction.openMicrophoneSettings.buttonTitle == "Microphone Settings\u{2026}")
        #expect(HUDErrorAction.openAccessibilitySettings.buttonTitle == "Accessibility Settings\u{2026}")
        #expect(HUDErrorAction.openSpeechModels.buttonTitle == "Speech Models\u{2026}")
        #expect(HUDErrorAction.openAgents("agent").buttonTitle == "Agent Settings\u{2026}")
        #expect(HUDErrorAction.openAIService("x").buttonTitle == "AI Service Settings\u{2026}")
    }

    @Test func ordinaryRecordingIsUnchanged() {
        let plain = HUDState.recording(mode: "Polish", level: 0.4, latchedTrigger: nil)
        #expect(plain.agentRosterHint == nil)
        #expect(plain.primaryText == "Polish")
        #expect(plain.voiceOverAnnouncement == "Recording")
    }

    @Test func thereIsAPreviewOfTheSessionList() {
        guard case .recording(_, _, _, _, let agents?, _) = HUDPreview.state(named: "recording-agents") else {
            Issue.record("no agent preview")
            return
        }
        #expect(agents.rows.count > 1)
    }

    @Test func theLongListPreviewPutsTheConversationInFrontBelowTheInitialViewport() throws {
        let agents = try #require(HUDPreview.state(named: "recording-agents-long")?.agentRoster)
        let target = try #require(agents.rows.first(where: { $0.target }))
        #expect(target.number > HUDState.agentRowsShown(screenHeight: 2000))
        #expect(agents.rows.map(\.number) == Array(1...agents.rows.count))
    }
}
