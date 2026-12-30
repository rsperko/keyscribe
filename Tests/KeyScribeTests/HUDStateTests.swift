import AppKit
import SwiftUI
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct HUDStateTests {
    @Test func aReleasedHUDTakesItsPanelOffTheScreen() {
        var hud: HUDController? = testHUD()
        hud?.render(.transcribing(mode: "Plain Dictation"))
        let panel = hud?.panelContentView?.window
        #expect(panel?.isVisible == true)
        hud = nil
        #expect(panel?.isVisible == false)
    }

    @Test func escapeHintFollowsCancellationWithoutChangingTheDisplayedState() {
        let hud = testHUD()
        defer { hud.render(.hidden) }
        var cancellable = true
        hud.canCancel = { cancellable }
        hud.render(.transcribing(mode: "Plain Dictation"))
        #expect(hud.hint == .corner("Esc to cancel"))
        cancellable = false
        hud.refreshHints()
        #expect(hud.hint == nil)
    }

    @Test func escapeHintRequiresAWorkingShortcutForANonKeyPanel() {
        let registrar = FakeChordRegistrar()
        registrar.refuses = true
        let hud = testHUD(escape: registrar)
        defer { hud.render(.hidden) }
        hud.canCancel = { true }
        hud.render(.waitingForCheck(mode: "Plain Dictation", stalled: false))
        #expect(hud.hint == .detail("Click Discard Dictation to discard this recording."))
    }

    @Test func escapeStillWorksWhileSelectionCaptureBorrowsKeyboardFocus() {
        let hud = testHUD()
        defer { hud.render(.hidden) }
        hud.canCancel = { true }
        hud.render(.transcribing(mode: "Edit Selection"))
        #expect(hud.hint == .corner("Esc to cancel"))
        hud.relinquishKeyFocus()
        #expect(hud.hint == .corner("Esc to cancel"))
        hud.render(.rewriting(connection: "Example Service", mode: "Edit Selection", redacted: false,
                             contextCategories: [], offerLocalTranscript: false))
        #expect(hud.hint == .corner("Esc to cancel"))
    }

    @Test func escapeHintsNameTheActionAndNeverPromiseToCancelASentCommand() {
        let hud = testHUD()
        defer { hud.render(.hidden) }
        hud.canCancel = { true }
        hud.render(.waitingForCheck(mode: "Plain Dictation", stalled: false))
        #expect(hud.hint == .corner("Esc to discard"))
        hud.render(.help(SpokenHelp(title: "Plain Dictation", groups: [])))
        #expect(hud.hint == .corner("Esc to close"))
        hud.render(.transcribing(mode: "Agent", status: "Requesting /compact…"))
        #expect(hud.hint == nil)
        hud.render(.complete(outcome: .inserted, mode: "Plain Dictation"))
        #expect(hud.hint == nil)
    }

    @Test func previewFixturesCoverEveryVisibleHUDState() {
        #expect(HUDPreview.names == [
            "ready", "recording", "recording-latched", "loading-model", "transcribing", "cloud-recording", "cloud-recording-too-long", "cloud-sending", "cloud-transcribing",
            "cloud-password-field", "cloud-not-sent", "cloud-may-have-been-received", "cloud-cancelled", "waiting-front", "waiting-check", "waiting-check-stalled",
            "rewriting", "rewriting-three-badges", "redacted-rewrite", "rewriting-with-local-transcript",
            "inserted", "copied", "copied-long-reason", "no-speech", "nothing-heard", "failed", "rewrite-fallback",
            "rewrite-fallback-reasoning", "rewrite-fallback-copied", "rewrite-fallback-copied-accessibility", "rewrite-skipped",
            "reasoning-notice", "clipboard-not-kept",
            "microphone-error", "command-not-recognized", "command-not-recognized-long", "accessibility-error",
            "recording-countdown", "stopped-at-limit", "stopped-at-limit-local", "choice", "choice-five",
            "choice-listening", "choice-retry", "choice-heard", "choice-heard-long", "recording-agents", "recording-agents-long",
            "recording-agents-long-name", "choice-paths", "choice-long-titles", "recording-agents-unfocused", "recording-agents-mixed", "agent-sending", "agent-sent",
            "help-agent", "help-agent-unfocused", "help-dictation", "help-voice", "help-short", "help-long-phrase",
        ])
        for name in HUDPreview.names {
            #expect(HUDPreview.state(named: name) != nil)
        }
        #expect(HUDPreview.state(named: "unknown") == nil)
    }

    @Test func helpKeepsTheHUDWidthAndScrollsOnlyAListTallerThanItsScreenAwareCap() {
        let short = SpokenHelp(title: "Email", groups: [.init(
            heading: SpokenHelp.Heading.edits, rows: (1...3).map { SpokenHelp.Row(said: "phrase \($0)", effect: "Does a thing") })])
        #expect(HUDState.helpListHeight(short, screenHeight: 900) == nil)
        let rows = (1...12).map {
            SpokenHelp.Row(said: "a long spoken phrase number \($0) that wraps", effect: String(repeating: "New paragraph + Best, ", count: 6))
        }
        let long = SpokenHelp(title: "Email", groups: [.init(heading: SpokenHelp.Heading.edits, rows: rows)])
        #expect(HUDState.helpListHeight(long, screenHeight: 900) == HUDAnchor.listCap(screenHeight: 900))
        #expect(HUDState.helpListHeight(long, screenHeight: 500) == HUDAnchor.listCap(screenHeight: 500))
        #expect(HUDState.help(long).panelWidth == HUDState.recording(mode: "Email", level: 0, latchedTrigger: nil).panelWidth)
        #expect(HUDState.listWidth == HUDDrawerGeometry.contentWidth(panel: HUDState.help(long).panelWidth))
    }

    static let drawerStates: [HUDState] = {
        let help = HUDState.help(SpokenHelp(title: "Email", groups: [.init(
            heading: SpokenHelp.Heading.edits, rows: [SpokenHelp.Row(said: "insert new line", effect: "New line")])]))
        let conversations = [AgentConversation(
            id: "a", agent: AgentKind.claude.id, pid: 1, cwd: "/p", handle: "a conversation with a really very long name that wraps",
            state: .idle, connectorLive: true)]
        let longName = HUDState.recording(mode: "Agent", level: 0, latchedTrigger: nil, agents: AgentRoster(
            frozen: conversations, live: conversations, focused: "a"))
        return [
            help, longName, HUDPreview.state(named: "recording-agents")!, HUDPreview.state(named: "recording-agents-long")!,
            HUDPreview.state(named: "choice")!, HUDPreview.state(named: "choice-heard-long")!,
        ]
    }()

    @Test(arguments: HUDAnchor.allCases)
    func everyListOpensADrawerAwayFromAPlateThatNeverLeavesTheAnchor(_ anchor: HUDAnchor) {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        for state in Self.drawerStates {
            #expect(state.hasList, "\(state)")
            let plate = CGSize(width: state.panelWidth, height: state.plateHeight)
            let expected = CGRect(origin: anchor.origin(in: screen, size: plate), size: plate)
            for height in [plate.height + 40, 300, 420] {
                let placed = HUDController.placement(of: state, size: CGSize(width: state.panelWidth, height: height), in: screen, anchor: anchor)
                #expect(placed.header == expected, "\(state)")
                #expect(placed.panel.height == height)
                #expect(placed.bodyAbove == anchor.keepsBottomEdge)
            }
        }
        let plain = HUDState.complete(outcome: .inserted, mode: "Polish")
        #expect(!plain.hasList)
        let size = CGSize(width: plain.panelWidth, height: 64)
        #expect(HUDController.placement(of: plain, size: size, in: screen, anchor: anchor).panel
            == CGRect(origin: anchor.origin(in: screen, size: size), size: size))
    }

    @Test func everyListIsOneWidth() {
        for state in Self.drawerStates {
            #expect(state.panelWidth == HUDState.recording(mode: "Polish", level: 0, latchedTrigger: nil).panelWidth, "\(state)")
        }
    }

    @Test(arguments: [false, true])
    func theDrawerTucksOnlyItsEmptyEdgeBehindThePlate(_ opensAbove: Bool) {
        let frames = HUDDrawerGeometry.frames(plate: 64, drawer: 120, opensAbove: opensAbove)
        #expect(frames.height == 64 + 120 - HUDDrawerGeometry.tuck)
        let plate = (frames.plateY, frames.plateY + 64)
        let drawer = (frames.drawerY, frames.drawerY + 120)
        #expect(opensAbove ? plate.1 == frames.height : plate.0 == 0)
        let overlap = min(plate.1, drawer.1) - max(plate.0, drawer.0)
        #expect(overlap == HUDDrawerGeometry.tuck)
        #expect(HUDDrawerGeometry.tuck > 0)
        #expect(HUDDrawerGeometry.chrome - HUDDrawerGeometry.padding - overlap == HUDDrawerGeometry.gap)
        #expect(HUDDrawerGeometry.gap > 0)
    }

    @Test func aListKeepsDetailsBesideTheNamesOnlyWhileEveryRowFitsOnOneLine() {
        let width = HUDState.listWidth
        let short = [HUDListRowContent(number: 1, name: "Inbox", detail: "Notes"), HUDListRowContent(number: 2, name: "Drafts", detail: "Notes")]
        #expect(!HUDListRowMetrics.detailBelow(short, width: width))
        #expect(HUDListRowMetrics.listHeight(short, width: width) == 2 * HUDListRowMetrics.height + HUDListRowMetrics.spacing)
        let crowded = short + [HUDListRowContent(number: 3, name: "Quarterly planning notes for the team", detail: "Waiting for an answer")]
        #expect(HUDListRowMetrics.detailBelow(crowded, width: width))
        let path = HUDListRowContent(number: 1, name: "Notes", detail: "~/Documents/Projects/Quarterly planning/Notes")
        #expect(HUDListRowMetrics.detailBelow([path], width: width))
        let below = HUDListRowMetrics.height(path, detailBelow: true, width: width)
        #expect(below > HUDListRowMetrics.height)
        #expect(HUDListRowMetrics.listHeight(crowded, width: width)
            == crowded.map { HUDListRowMetrics.height($0, detailBelow: true, width: width) }.reduce(0, +) + 2 * HUDListRowMetrics.spacing)
        #expect(!HUDListRowMetrics.detailBelow([HUDListRowContent(number: 1, name: String(repeating: "long ", count: 20))], width: width))
    }

    @Test func eachRowIsMeasuredAtTheHeightItIsDrawn() {
        let width = HUDState.listWidth
        func drawn(_ row: HUDListRowContent, below: Bool) -> CGFloat {
            let view = NSHostingView(rootView: HUDListRow(content: row, detailBelow: below, label: "", identifier: "").frame(width: width))
            return view.fittingSize.height
        }
        var names = ["Inbox", "Quarterly Planning Notes for the Platform Infrastructure Team, draft three"]
        for count in stride(from: 16, through: 34, by: 1) { names.append(String(repeating: "m", count: count)) }
        for name in names {
            for detail in [nil, "Notes", "Google Chrome \u{00B7} inbox.example.org"] as [String?] {
                let row = HUDListRowContent(number: 1, name: name, detail: detail)
                let below = HUDListRowMetrics.detailBelow([row], width: width)
                #expect(abs(drawn(row, below: below) - HUDListRowMetrics.height(row, detailBelow: below, width: width)) <= 1,
                        "\(name) / \(detail ?? "-") / below \(below)")
            }
        }
    }

    @Test func thePlateIsMeasuredAtTheHeightItIsDrawn() {
        let titles = ["api", "platform infrastructure migration review green", "a conversation with a really very long name that wraps"]
            + stride(from: 14, through: 26, by: 1).map { String(repeating: "w", count: $0) }
        for title in titles {
            let conversations = [AgentConversation(id: "a", agent: AgentKind.claude.id, pid: 1, cwd: "/p", handle: title, state: .idle, connectorLive: true)]
            let state = HUDState.recording(mode: "Agent", level: 0, latchedTrigger: nil, agents: AgentRoster(
                frozen: conversations, live: conversations, focused: "a"))
            let text = NSHostingView(rootView: HUDHeaderText(primary: state.primaryText ?? "", secondary: state.secondaryText)
                .frame(width: state.headerTextWidth))
            #expect(max(HUDState.listHeaderHeight, text.fittingSize.height) == state.listHeaderSlot, "\(title) drawn \(text.fittingSize.height) measured \(state.listHeaderSlot)")
        }
    }

    @Test func aLongNameWrapsAndItsRowGrowsToHoldIt() {
        let width = HUDState.listWidth
        let name = "Quarterly Planning Notes for the Platform Infrastructure Team, draft three"
        let alone = HUDListRowMetrics.height(HUDListRowContent(number: 1, name: name), detailBelow: false, width: width)
        #expect(alone > HUDListRowMetrics.height)
        let withDetail = HUDListRowMetrics.height(HUDListRowContent(number: 1, name: name, detail: "Notes"), detailBelow: true, width: width)
        #expect(withDetail > alone)
        let help = SpokenHelp(title: "Email", groups: [.init(heading: SpokenHelp.Heading.saved, rows: [
            SpokenHelp.Row(said: "open the quarterly planning document for the infrastructure team", effect: "Opens it"),
        ])])
        #expect(HUDState.helpContentHeight(help) > HUDListRowMetrics.height + HUDListRowMetrics.headingHeight(SpokenHelp.Heading.saved, width: width))
    }

    @Test func helpMeasuresEveryHeadingItsGapAndWrappedText() {
        let row = SpokenHelp.Row(said: "insert new line", effect: "New line")
        func help(_ groups: [[SpokenHelp.Row]]) -> SpokenHelp {
            SpokenHelp(title: "", groups: groups.enumerated().map { .init(heading: "Heading \($0.offset)", rows: $0.element) })
        }
        let one = HUDState.helpContentHeight(help([[row]]))
        let two = HUDState.helpContentHeight(help([[row, row]]))
        let rowHeight = two - one - HUDListRowMetrics.spacing
        let headingHeight = one - rowHeight - HUDListRowMetrics.spacing
        #expect(rowHeight > 0 && headingHeight > 0)
        let grouped = HUDState.helpContentHeight(help([[row], [row]]))
        #expect(grouped == one * 2 + HUDListRowMetrics.spacing + HUDListRowMetrics.headingGap)
        let wrapped = HUDState.helpContentHeight(help([[
            SpokenHelp.Row(said: "insert new line", effect: String(repeating: "Wraps across several lines. ", count: 5)),
        ]]))
        #expect(wrapped > one + 20)
    }

    @Test func previewLaunchIsUnavailableOutsideDevelopmentBuilds() {
        #expect(HUDPreview.state(
            from: ["KeyScribe", "--hud-preview", "recording"], allowsDevelopmentTools: false) == nil)
    }

    @Test func completedInsertedCarriesTheResolvedModeName() {
        let state = HUDState.complete(outcome: .inserted, mode: "Polish")
        #expect(state.primaryText == "Inserted")
        #expect(state.secondaryText == "Polish")
        #expect(state.offersPasteLast == false)
    }

    @Test func completedCopiedExplainsFocusChangeAndOffersPaste() {
        let state = HUDState.complete(outcome: .copied(.focusChanged), mode: "Edit Selection")
        #expect(state.primaryText == "Copied instead of inserted")
        #expect(state.secondaryText == "Focus changed while \(Branding.appName) was working")
        #expect(state.offersPasteLast)
    }

    @Test func localFallbackInsertedSaysRewriteFailed() {
        let state = HUDState.localFallback(outcome: .inserted, mode: "Polish")
        #expect(state.primaryText == "Inserted without rewriting")
        #expect(state.secondaryText == "Rewrite could not be completed")
        #expect(state.offersPasteLast == false)
    }

    @Test func localFallbackCopiedTellsTheTruthAndOffersPaste() {
        let state = HUDState.localFallback(outcome: .copied(.focusChanged), mode: "Polish")
        #expect(state.primaryText == "Copied without rewriting")
        #expect(state.secondaryText == "Focus changed while \(Branding.appName) was working")
        #expect(state.offersPasteLast)
    }

    @Test func localFallbackSecondaryCarriesTheReasonAndStaysFiveSeconds() {
        let reason = ProviderTransportError.limitBeforeAnswer(reasoningEvidence: true).rewriteFailureReason
        let state = HUDState.localFallback(outcome: .inserted, mode: "Polish", reason: reason)
        #expect(state.primaryText == "Inserted without rewriting")
        #expect(state.secondaryText == "The model reached its output limit while reasoning.")
        #expect(state.hidesAfterSeconds == 5)
        #expect(state.contentHeight > HUDState.localFallback(outcome: .inserted, mode: "Polish").contentHeight)
        #expect(state.voiceOverAnnouncement == "Inserted without rewriting. The model reached its output limit while reasoning.")
        #expect(HUDState.localFallback(outcome: .inserted, mode: "Polish").hidesAfterSeconds == 2)
    }

    @Test func aFailedRewriteOffersTheAffectedAIService() {
        let state = HUDState.localFallback(
            outcome: .inserted, mode: "Cleanup",
            reason: ProviderTransportError.limitBeforeAnswer(reasoningEvidence: true).rewriteFailureReason,
            connectionId: "cleanup-service")
        #expect(state.errorAction == .openAIService("cleanup-service"))
        #expect(state.errorAction?.buttonTitle == "AI Service Settings…")
        #expect(state.indicator == .warning)
        #expect(!state.holdsKeyFocus)
    }

    @Test func aCopiedRewriteFailureKeepsBothRepairAndPasteActions() {
        let reason = ProviderTransportError.limitBeforeAnswer(reasoningEvidence: true).rewriteFailureReason
        let copied = HUDState.localFallback(
            outcome: .copied(.focusChanged), mode: "Cleanup", reason: reason, connectionId: "c")
        #expect(copied.secondaryText == "Focus changed while \(Branding.appName) was working. The model reached its output limit while reasoning.")
        #expect(copied.offersPasteLast)
        #expect(copied.errorAction == .openAIService("c"))
        let noAccessibility = HUDState.localFallback(
            outcome: .copied(.accessibilityDenied), mode: "Cleanup", reason: reason, connectionId: "c")
        #expect(!noAccessibility.offersPasteLast)
        #expect(noAccessibility.errorAction == .openAccessibilitySettings)
    }

    @Test func explicitlyKeepingTheLocalTextDoesNotOfferAServiceRepair() {
        let state = HUDState.localFallback(outcome: .inserted, mode: "Cleanup", connectionId: "c")
        #expect(state.errorAction == nil)
    }

    @Test func aSkippedRewriteSaysTheUserChoseItAndHowLongItRan() {
        let state = HUDState.rewriteSkipped(outcome: .inserted, mode: "Cleanup", seconds: 17.46)
        #expect(state.primaryText == "Inserted without rewriting")
        #expect(state.secondaryText == "You skipped the rewrite after 17.5 seconds.")
        #expect(state.indicator == .skipped)
        #expect(state.errorAction == nil)
        #expect(!state.offersPasteLast)
        #expect(state.hidesAfterSeconds == 5)
        #expect(state.voiceOverAnnouncement == "Inserted without rewriting. You skipped the rewrite after 17.5 seconds.")
    }

    @Test func aSkipThatThenFailedToInsertLeadsWithTheFailure() {
        let state = HUDState.rewriteSkipped(outcome: .failed, mode: "Cleanup", seconds: 6)
        #expect(state.primaryText == "Dictation failed")
        #expect(state.secondaryText == "You skipped the rewrite after 6.0 seconds.")
        #expect(state.indicator == .error)
        #expect(state.errorAction == nil)
    }

    @Test func onlyAnInsertSaysInsertedWhateverBecameOfTheRewrite() {
        let reason = "Rewrite unavailable"
        let titles: [(DictationOutcome, ending: String, withoutRewrite: String)] = [
            (.inserted, "Inserted", "Inserted without rewriting"),
            (.copied(.focusChanged), "Copied instead of inserted", "Copied without rewriting"),
            (.noSpeech, "No speech detected", "No speech detected"),
            (.failed, "Dictation failed", "Dictation failed"),
        ]
        for (outcome, ending, withoutRewrite) in titles {
            let atLimit = [true, false].map { HUDState.stoppedAtLimit(outcome: outcome, limit: "5-minute", rewriteSkipped: $0) }
            let fallbacks: [HUDState] = [
                .localFallback(outcome: outcome, mode: "Cleanup"),
                .localFallback(outcome: outcome, mode: "Cleanup", reason: reason, connectionId: "c", speechNotice: "Speech notice."),
                .rewriteSkipped(outcome: outcome, mode: "Cleanup", seconds: 6),
            ]
            #expect(HUDState.complete(outcome: outcome, mode: "Cleanup").primaryText == ending)
            for state in fallbacks {
                #expect(state.primaryText == withoutRewrite, "\(state)")
                #expect(state.voiceOverAnnouncement?.hasPrefix(withoutRewrite + ". ") == true, "\(state)")
                #expect((state.indicator == .error) == (outcome == .failed), "\(state)")
            }
            for state in fallbacks + atLimit where outcome != .inserted {
                #expect(state.secondaryText?.contains("Inserted") == false, "\(state)")
                #expect(state.voiceOverAnnouncement?.contains("Inserted") == false, "\(state)")
            }
        }
    }

    @Test func aFailedRewriteThatThenFailedToInsertLeadsWithTheFailure() {
        let state = HUDState.localFallback(
            outcome: .failed, mode: "Cleanup",
            reason: ProviderTransportError.limitBeforeAnswer(reasoningEvidence: true).rewriteFailureReason, connectionId: "c")
        #expect(state.primaryText == "Dictation failed")
        #expect(state.secondaryText == "The model reached its output limit while reasoning.")
        #expect(state.voiceOverAnnouncement == "Dictation failed. The model reached its output limit while reasoning.")
        #expect(state.indicator == .error)
    }

    @Test func aSkippedRewriteThatWasCopiedStillSaysWhereTheTextWent() {
        let state = HUDState.rewriteSkipped(outcome: .copied(.focusChanged), mode: "Cleanup", seconds: 6)
        #expect(state.primaryText == "Copied without rewriting")
        #expect(state.secondaryText
            == "Focus changed while \(Branding.appName) was working. You skipped the rewrite after 6.0 seconds.")
        #expect(state.offersPasteLast)
        #expect(state.errorAction == nil)
        #expect(!HUDState.rewriteSkipped(outcome: .copied(.accessibilityDenied), mode: "Cleanup", seconds: 6).offersPasteLast)
    }

    @Test func copiedFallbackShowsTheRewriteReasonAndTheCopiedClause() {
        let state = HUDState.localFallback(
            outcome: .copied(.focusChanged), mode: "Polish", reason: "The model service returned an incomplete reply.")
        #expect(state.primaryText == "Copied without rewriting")
        #expect(state.secondaryText
            == "Focus changed while \(Branding.appName) was working. The model service returned an incomplete reply.")
        #expect(state.offersPasteLast)
    }

    @Test func aReasoningNoticeRidesTheCompletionAndStaysFiveSeconds() {
        let state = HUDState.complete(outcome: .inserted, mode: "Polish", notice: "Reasoning setting not applied. Example didn't accept a reasoning setting.")
        #expect(state.primaryText == "Inserted")
        #expect(state.secondaryText == "Reasoning setting not applied. Example didn't accept a reasoning setting.")
        #expect(state.hidesAfterSeconds == 5)
        #expect(HUDState.complete(outcome: .inserted, mode: "Polish").secondaryText == "Polish")
    }

    @Test func anInsertedCompletionNamesTheSpokenEditsThatRan() {
        let state = HUDState.complete(outcome: .inserted, mode: "Polish", spokenEdits: "scratch that")
        #expect(state.secondaryText == "Polish. Spoken edits: scratch that")
        #expect(state.voiceOverAnnouncement == "Inserted. Polish. Spoken edits: scratch that")
        let noticed = HUDState.complete(outcome: .inserted, mode: "Polish", notice: "Reasoning setting not applied. Example didn't accept it.", spokenEdits: "tab")
        #expect(noticed.secondaryText == "Reasoning setting not applied. Example didn't accept it. Spoken edits: tab")
    }

    @Test func aClipboardThatCouldNotBeKeptWholeIsSaidOnTheCompletion() {
        let state = HUDState.complete(outcome: .inserted, mode: "Polish", notice: ClipboardLoss.textOnly.message)
        #expect(state.secondaryText == ClipboardLoss.textOnly.message)
        #expect(state.hidesAfterSeconds == 5)
        #expect(state.indicator == .warning)
    }

    @Test func completionNoticesNeedAttentionWithoutSofteningAFailure() {
        let cases: [(DictationOutcome, HUDIndicator)] = [
            (.inserted, .warning), (.copied(.focusChanged), .warning), (.noSpeech, .warning), (.failed, .complete),
        ]
        for (outcome, indicator) in cases {
            #expect(HUDState.complete(outcome: outcome, mode: "Plain Dictation", notice: "Needs attention").indicator == indicator)
        }
    }

    @Test func everyEndingCopiedBecauseAccessibilityIsOffOffersItsSettings() {
        let denied = DictationOutcome.copied(.accessibilityDenied)
        let states: [HUDState] = [
            .complete(outcome: denied, mode: "Cleanup"),
            .localFallback(outcome: denied, mode: "Cleanup", reason: "Rewrite unavailable", connectionId: "service"),
            .stoppedAtLimit(outcome: denied, limit: "5 minute", rewriteSkipped: false),
            .rewriteSkipped(outcome: denied, mode: "Cleanup", seconds: 5),
        ]
        for state in states {
            #expect(state.errorAction == .openAccessibilitySettings, "\(state)")
            #expect(state.hidesAfterSeconds == 8, "\(state)")
        }
        #expect(HUDState.complete(outcome: .copied(.focusChanged), mode: "Cleanup").hidesAfterSeconds == 8)
        #expect(HUDState.complete(outcome: .inserted, mode: "Cleanup").hidesAfterSeconds == 2)
        #expect(HUDState.complete(outcome: .copied(.focusChanged), mode: "Cleanup").errorAction == nil)
    }

    @Test func aCopiedFallbackFixesInsertionBeforeTheRewriteService() {
        let state = HUDState.localFallback(
            outcome: .copied(.accessibilityDenied), mode: "Cleanup", reason: "Rewrite unavailable", connectionId: "service")
        #expect(state.errorAction == .openAccessibilitySettings)
        #expect(!state.offersPasteLast)
    }

    @Test func aClipboardLineJoinsACompletionAndAnError() {
        let line = ClipboardLoss.cleared.message
        #expect(HUDState.complete(outcome: .inserted, mode: "Polish", notice: "Before.").noting(line)
            == .complete(outcome: .inserted, mode: "Polish", notice: "Before. " + line))
        #expect(HUDState.error(message: "Select some text first", action: nil).noting(line)
            == .error(message: "Select some text first. " + line, action: nil))
        #expect(HUDState.hidden.noting(line) == nil)
    }

    @Test func anOrdinaryTakeIsTitledByItsModeFromRecordingToTheEnd() {
        let states: [HUDState] = [
            .recording(mode: "Cleanup", level: 0, latchedTrigger: nil), .loadingModel(mode: "Cleanup"),
            .transcribing(mode: "Cleanup"), .waitingForCheck(mode: "Cleanup", stalled: false),
            .rewriting(connection: "Service", mode: "Cleanup", redacted: false, contextCategories: [], offerLocalTranscript: false),
        ]
        for state in states {
            #expect(state.primaryText == "Cleanup", "\(state)")
        }
        #expect(HUDState.recording(mode: "Cleanup", level: 0, latchedTrigger: nil).secondaryText == "Listening")
        #expect(HUDState.complete(outcome: .inserted, mode: "Cleanup").primaryText == "Inserted")
        #expect(HUDState.complete(outcome: .inserted, mode: "Cleanup").secondaryText == "Cleanup")
    }

    @Test func anAgentRecordingIsTitledByTheConversationOrSaysNoneIsFocused() {
        let conversations = HUDPreview.agentConversations
        let unfocused = HUDState.recording(mode: "Agent", level: 0, latchedTrigger: nil, agents: AgentRoster(
            frozen: conversations, live: conversations, focused: nil))
        #expect(unfocused.primaryText == AgentRecipient.nothingFocused)
        #expect(unfocused.listHeaderSlot == HUDState.listHeaderHeight)
        let focused = HUDState.recording(mode: "Agent", level: 0, latchedTrigger: nil, agents: AgentRoster(
            frozen: conversations, live: conversations, focused: "b"))
        #expect(focused.primaryText == conversations[1].handle)
        #expect(focused.voiceOverAnnouncement == "Recording to \(conversations[1].handle). \(conversations.count) sessions")
    }

    @Test func aLongConversationNameGrowsTheHeaderSlot() {
        func state(_ name: String) -> HUDState {
            let conversations = [AgentConversation(id: "a", agent: AgentKind.claude.id, pid: 1, cwd: "/p", handle: name, state: .idle, connectorLive: true)]
            return .recording(mode: "Agent", level: 0, latchedTrigger: nil, agents: AgentRoster(
                frozen: conversations, live: conversations, focused: "a"))
        }
        let long = state("a conversation with a really very long name that wraps")
        #expect(long.listHeaderSlot > state("backend").listHeaderSlot)
        #expect(long.plateHeight == long.listHeaderSlot + 2 * HUDState.plateVerticalPadding)
    }

    @Test func aSpokenEditConfirmationStaysFiveSeconds() {
        #expect(HUDState.complete(outcome: .inserted, mode: "Polish", spokenEdits: "new line").hidesAfterSeconds == 5)
        #expect(HUDState.complete(outcome: .inserted, mode: "Polish").hidesAfterSeconds == 2)
    }

    @Test func aCopiedCompletionNamesTheSpokenEditsAfterSayingWhereTheTextWent() {
        let copied = HUDState.complete(outcome: .copied(.focusChanged), mode: "Polish", spokenEdits: "tab")
        #expect(copied.secondaryText == "Focus changed while \(Branding.appName) was working. Spoken edits: tab")
        let noticed = HUDState.complete(
            outcome: .copied(.focusChanged), mode: "Polish", notice: "Reasoning setting not applied. Example didn't accept it.", spokenEdits: "tab")
        #expect(noticed.secondaryText?.hasPrefix("Focus changed while \(Branding.appName) was working. Reasoning setting not applied.") == true)
        #expect(noticed.secondaryText?.hasSuffix("Spoken edits: tab") == true)
    }

    @Test func aCopiedCompletionCarriesTheNoticeAfterSayingWhereTheTextWent() {
        let state = HUDState.complete(outcome: .copied(.focusChanged), mode: "Polish", notice: "Reasoning setting not applied. Example didn't accept it.")
        #expect(state.secondaryText
            == "Focus changed while \(Branding.appName) was working. Reasoning setting not applied. Example didn't accept it.")
        #expect(state.offersPasteLast)
        #expect(state.hidesAfterSeconds == 8)
    }

    @Test func readyAcknowledgesTheOneShotMode() {
        let state = HUDState.ready(mode: "Edit Selection")
        #expect(state.primaryText == "Edit Selection")
        #expect(state.secondaryText == "Next dictation")
    }

    @Test func transcribingLeadsWithTheResolvedModeName() {
        let state = HUDState.transcribing(mode: "Email")
        #expect(state.primaryText == "Email")
        #expect(state.secondaryText == "Transcribing")
    }

    @Test func loadingModelNamesTheWaitAndStaysCancellable() {
        let state = HUDState.loadingModel(mode: "Email")
        #expect(state.primaryText == "Email")
        #expect(state.secondaryText == "Loading speech model…")
        #expect(state.indicator == .preparing)
        #expect(state.holdsKeyFocus)
        #expect(state.dataBoundaryBadges.isEmpty)
    }

    @Test func rewritingBadgesListEachBoundaryCategorySeparately() {
        let state = HUDState.rewriting(
            connection: "Gemini", mode: "Email", redacted: false,
            contextCategories: ["app", "preceding text"], offerLocalTranscript: false)
        #expect(state.dataBoundaryBadges == ["Cloud rewrite", "App shared", "Preceding text shared"])
    }

    @Test func rewritingCarriesTheResolvedModeName() {
        let state = HUDState.rewriting(
            connection: "Gemini", mode: "Email", redacted: false,
            contextCategories: [], offerLocalTranscript: false)
        #expect(state.primaryText == "Email")
        #expect(state.secondaryText == "Rewriting with Gemini")
    }

    @Test func anAnswerBeingPreparedSaysAnsweringNotRewriting() {
        let state = HUDState.rewriting(
            connection: "Gemini", mode: "Ask About Selection", redacted: true,
            contextCategories: [], offerLocalTranscript: false, answering: true)
        #expect(state.primaryText == "Ask About Selection")
        #expect(state.secondaryText == "Answering with Gemini")
        #expect(state.voiceOverAnnouncement == "Answering with Gemini")
        #expect(state.dataBoundaryBadges == ["Cloud answer", "Best-effort redaction"])
    }

    @Test func rewritingWithBadgesUsesTheTallerProcessingHUD() {
        let state = HUDState.rewriting(
            connection: "Gemini", mode: "Email", redacted: false,
            contextCategories: ["app"], offerLocalTranscript: false)
        #expect(state.contentHeight == 78)
    }

    @Test func rewritingEscapeWithBadgesUsesTheTallestProcessingHUD() {
        let state = HUDState.rewriting(
            connection: "Gemini", mode: "Email", redacted: false,
            contextCategories: ["app"], offerLocalTranscript: true)
        #expect(state.contentHeight == 104)
    }

    @Test func redactionReplacesContextWithTheRedactionBadge() {
        let state = HUDState.rewriting(
            connection: "Gemini", mode: "Private Note", redacted: true,
            contextCategories: [], offerLocalTranscript: false)
        #expect(state.dataBoundaryBadges == ["Cloud rewrite", "Best-effort redaction"])
    }

    @Test func nonRewritingStatesHaveNoBoundaryBadges() {
        #expect(HUDState.complete(outcome: .inserted, mode: "Polish").dataBoundaryBadges.isEmpty)
        #expect(HUDState.ready(mode: "Edit Selection").dataBoundaryBadges.isEmpty)
        #expect(HUDState.error(message: "Transcription failed", action: nil).dataBoundaryBadges.isEmpty)
    }

    @Test func microphoneErrorOffersOpenMicrophoneSettings() {
        let state = HUDState.error(message: "Could not start the microphone", action: .openMicrophoneSettings)
        #expect(state.primaryText == "Could not start the microphone")
        #expect(state.errorAction == .openMicrophoneSettings)
    }

    @Test func errorWithoutARecoveryOffersNoAction() {
        let state = HUDState.error(message: "Transcription failed", action: nil)
        #expect(state.primaryText == "Transcription failed")
        #expect(state.errorAction == nil)
    }

    @Test func copiedBecauseAccessibilityOffExplainsClipboardAndHidesPasteButton() {
        let state = HUDState.complete(outcome: .copied(.accessibilityDenied), mode: "Plain Dictation")
        #expect(state.primaryText == "Copied instead of inserted")
        #expect(state.secondaryText == "Accessibility is off — copied to the clipboard. Paste with ⌘V.")
        #expect(state.offersPasteLast == false)
    }

    @Test func stateChangesCarryAStableVoiceOverAnnouncement() {
        #expect(HUDState.recording(mode: "Polish", level: 0.4, latchedTrigger: nil).voiceOverAnnouncement == "Recording")
        #expect(HUDState.transcribing(mode: "Email").voiceOverAnnouncement == "Transcribing")
        #expect(HUDState.loadingModel(mode: "Email").voiceOverAnnouncement == "Loading speech model")
        #expect(HUDState.rewriting(
            connection: "Gemini", mode: "Email", redacted: false,
            contextCategories: [], offerLocalTranscript: false).voiceOverAnnouncement == "Rewriting with Gemini")
        #expect(HUDState.complete(outcome: .inserted, mode: "Polish").voiceOverAnnouncement == "Inserted. Polish")
        #expect(HUDState.complete(outcome: .copied(.focusChanged), mode: "Polish").voiceOverAnnouncement
            == "Copied instead of inserted. Focus changed while \(Branding.appName) was working")
        #expect(HUDState.localFallback(outcome: .inserted, mode: "Polish").voiceOverAnnouncement
            == "Inserted without rewriting. Rewrite could not be completed")
        #expect(HUDState.error(message: "Transcription failed", action: nil).voiceOverAnnouncement == "Transcription failed")
    }

    @Test func transientAndDismissalStatesAreNotAnnounced() {
        #expect(HUDState.hidden.voiceOverAnnouncement == nil)
        #expect(HUDState.ready(mode: "Edit Selection").voiceOverAnnouncement == nil)
    }

    @Test func recordingSecondaryTextShowsTheStopCueOnlyWhenLatched() {
        #expect(HUDState.recording(mode: "Plain Dictation", level: 0.4, latchedTrigger: nil).secondaryText == "Listening")
        #expect(HUDState.recording(mode: "Plain Dictation", level: 0.4, latchedTrigger: "Right-⌥").secondaryText
            == "Listening — tap Right-⌥ again to stop")
    }

    @Test func recordingVoiceOverIsConstantAcrossLevelAndLatchState() {
        #expect(HUDState.recording(mode: "Polish", level: 0.1, latchedTrigger: nil).voiceOverAnnouncement == "Recording")
        #expect(HUDState.recording(mode: "Polish", level: 0.9, latchedTrigger: "Right-⌥").voiceOverAnnouncement == "Recording")
    }
    @Test(arguments: [false, true], [DataBoundary.speechRecordingLabel(host: "speech.test"), DataBoundary.speechTooLongLabel])
    func enteringRecordingAnnouncesTheSpeechBadge(agent: Bool, badge: String) {
        let conversations = HUDPreview.agentConversations
        let agents = agent ? AgentRoster(frozen: conversations, live: conversations, focused: "b") : nil
        let state = HUDState.recording(mode: "Dictation", level: 0, latchedTrigger: nil, agents: agents, speechBadge: badge)
        #expect(state.voiceOverAnnouncement(after: .hidden)?.hasSuffix(". " + badge) == true)
        #expect(state.voiceOverAnnouncement(after: state) == nil)
    }

    @Test func recordingInTheFinalStretchSaysWhenItStops() {
        let countdown = RecordingCountdown(secondsLeft: 25, totalSeconds: 30)
        let state = HUDState.recording(mode: "Plain Dictation", level: 0.4, latchedTrigger: "Right-⌥", countdown: countdown)
        #expect(state.secondaryText == "Stops in 0:25")
        #expect(state.voiceOverAnnouncement == "Recording stops in 25 seconds")
        #expect(state.recordingCountdown == countdown)
        #expect(state.holdsKeyFocus)
    }

    @Test func countdownFractionDrainsToZero() {
        #expect(RecordingCountdown(secondsLeft: 30, totalSeconds: 30).fractionLeft == 1)
        #expect(RecordingCountdown(secondsLeft: 15, totalSeconds: 30).fractionLeft == 0.5)
        #expect(RecordingCountdown(secondsLeft: 0, totalSeconds: 30).fractionLeft == 0)
    }

    @Test func stoppedAtLimitSaysTheRewriteWasSkipped() {
        let state = HUDState.stoppedAtLimit(outcome: .inserted, limit: "5-minute", rewriteSkipped: true)
        #expect(state.primaryText == "Stopped at the 5-minute limit")
        #expect(state.secondaryText == "Inserted without rewriting — dictate again to continue")
        #expect(state.indicator == .limit)
        #expect(state.offersPasteLast == false)
        #expect(state.voiceOverAnnouncement
            == "Stopped at the 5-minute limit. Inserted without rewriting — dictate again to continue")
    }

    @Test func stoppedAtLimitWithoutARewriteJustSaysInserted() {
        let state = HUDState.stoppedAtLimit(outcome: .inserted, limit: "5-minute", rewriteSkipped: false)
        #expect(state.secondaryText == "Inserted — dictate again to continue")
    }

    @Test func stoppedAtLimitThatCopiedExplainsWhyAndOffersPaste() {
        let state = HUDState.stoppedAtLimit(outcome: .copied(.focusChanged), limit: "5-minute", rewriteSkipped: true)
        #expect(state.secondaryText == "Focus changed while \(Branding.appName) was working")
        #expect(state.offersPasteLast)
    }

    @Test func aCommandsProgressReplacesTranscribingWithoutTakingFocus() {
        let state = HUDState.transcribing(mode: "Voice Commands", status: "Opening Slack\u{2026}")
        #expect(state.secondaryText == "Opening Slack\u{2026}")
        #expect(state.voiceOverAnnouncement == "Opening Slack\u{2026}")
        #expect(!state.holdsKeyFocus)
        #expect(HUDState.transcribing(mode: "Voice Commands").holdsKeyFocus)
    }

    @Test func aWaitingQuestionNeverTakesKeyFocusButAnsweringItDoes() {
        let prompt = HUDPreview.choicePrompt
        #expect(!HUDState.choice(prompt, status: .waiting(note: nil)).holdsKeyFocus)
        #expect(HUDState.choice(prompt, status: .listening(latchedTrigger: nil)).holdsKeyFocus)
        #expect(HUDState.choice(prompt, status: .working()).holdsKeyFocus)
    }

    @Test func aQuestionIsAnnouncedOnceThenOnlyItsChanges() {
        let prompt = HUDPreview.choicePrompt
        let waiting = HUDState.choice(prompt, status: .waiting(note: nil))
        #expect(waiting.voiceOverAnnouncement(after: .hidden)?.hasPrefix("Which one? 1, Personal Mail, Safari") == true)
        let listening = HUDState.choice(prompt, status: .listening(latchedTrigger: nil))
        #expect(listening.voiceOverAnnouncement(after: waiting) == "Recording")
        #expect(waiting.voiceOverAnnouncement(after: listening) == nil)
        let retry = HUDState.choice(prompt, status: .waiting(note: "Choose 1\u{2013}2."))
        #expect(retry.voiceOverAnnouncement(after: listening) == "Choose 1\u{2013}2.")
    }

    @Test func anAdvisoryReadsLikeAnErrorButIsMarkedAsAdvisory() {
        let state = HUDState.advisory(message: "dictionary.toml — “termz” has no effect")
        #expect(state.primaryText == "dictionary.toml — “termz” has no effect")
        #expect(state.secondaryText == nil)
        #expect(state.voiceOverAnnouncement == "dictionary.toml — “termz” has no effect")
        #expect(state.indicator == .advisory)
        #expect(!state.holdsKeyFocus)
    }

    @Test func anUnrecognizedCommandShowsItsTitleThenTheHeardExcerptOnce() {
        let state = HUDState.error(message: "Command not recognized", action: nil, heard: HeardExcerpt(heard: "stitch to Mail"))
        #expect(state.primaryText == "Command not recognized")
        #expect(state.secondaryText == "Heard \u{201C}stitch to Mail\u{201D}")
        #expect(state.secondaryIsHeardExcerpt)
        #expect(state.voiceOverAnnouncement == "Command not recognized. Heard \u{201C}stitch to Mail\u{201D}")
        #expect(state.indicator == .error)
        #expect(state.panelWidth == 280)
        let plain = HUDState.error(message: "Command not recognized", action: nil)
        #expect(plain.secondaryText == nil)
        #expect(plain.voiceOverAnnouncement == "Command not recognized")
        #expect(!plain.secondaryIsHeardExcerpt)
        #expect(!HUDState.commandDone(summary: "Mail").secondaryIsHeardExcerpt)
    }

    @Test func aRetainedQuestionAnnouncesOnlyTheHeardExcerptThatReplacedItsNote() {
        let prompt = HUDPreview.choicePrompt
        let listening = HUDState.choice(prompt, status: .listening(latchedTrigger: nil))
        let heard = HUDState.choice(prompt, status: .waiting(note: nil, heard: HeardExcerpt(heard: "tube")))
        #expect(heard.secondaryText == "Heard \u{201C}tube\u{201D}")
        #expect(heard.secondaryIsHeardExcerpt)
        #expect(heard.voiceOverAnnouncement(after: listening) == "Heard \u{201C}tube\u{201D}")
        #expect(!HUDState.choice(prompt, status: .waiting(note: "Choose 1\u{2013}2.")).secondaryIsHeardExcerpt)
    }

    @Test(arguments: [false, true])
    func aHeardExcerptNeverGrowsPastTwoLines(_ inChoice: Bool) throws {
        func height(_ heard: String) throws -> CGFloat {
            let hud = testHUD()
            let excerpt = HeardExcerpt(heard: heard)
            hud.render(inChoice
                ? .choice(HUDPreview.choicePrompt, status: .waiting(note: nil, heard: excerpt))
                : .error(message: "Command not recognized", action: nil, heard: excerpt))
            defer { hud.render(.hidden) }
            return try #require(hud.panelFrame?.height)
        }
        let short = try height("tube")
        let wide = try height(String(repeating: "\u{8A71}", count: HeardExcerpt.characterBudget))
        let line = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: 11))
        #expect(wide > short)
        #expect(wide - short < line * 1.5)
    }

    @Test func aWaitingPanelRefusesKeyFocusEvenWhenClicked() {
        let hud = testHUD()
        hud.render(.choice(HUDPreview.choicePrompt, status: .waiting(note: nil)))
        #expect(hud.panelCanBecomeKey == false)
        hud.render(.choice(HUDPreview.choicePrompt, status: .listening(latchedTrigger: nil)))
        #expect(hud.panelCanBecomeKey == true)
        hud.render(.hidden)
    }

    @Test func helpAndOtherPassiveCardsRefuseKeyFocusWhileRecordingTakesIt() throws {
        let hud = testHUD()
        defer { hud.render(.hidden) }
        hud.render(try #require(HUDPreview.state(named: "help-dictation")))
        #expect(hud.panelCanBecomeKey == false)
        hud.render(.complete(outcome: .inserted, mode: "Polish"))
        #expect(hud.panelCanBecomeKey == false)
        hud.render(.recording(mode: "Polish", level: 0, latchedTrigger: nil))
        #expect(hud.panelCanBecomeKey == true)
    }

    @Test func eachTakeAppearsOnTheFocusedWindowsDisplayAndStaysThereUntilItEnds() throws {
        let screens = FakeDisplays([1: CGRect(x: -40000, y: -40000, width: 800, height: 600), 2: CGRect(x: -39100, y: -40000, width: 800, height: 900)])
        let defaults = ScratchDefaults.make()
        HUDAnchorStore.save(.bottomCenter, defaults)
        let hud = testHUD(defaults: defaults, displays: screens.displays)
        defer { hud.render(.hidden) }

        screens.focused = 1
        hud.render(.recording(mode: "Polish", level: 0, latchedTrigger: nil))
        #expect(screens.frames[1]!.contains(try #require(hud.panelFrame)))

        screens.focused = 2
        hud.render(.recording(mode: "Polish", level: 0.5, latchedTrigger: nil))
        hud.render(.transcribing(mode: "Polish"))
        hud.render(.complete(outcome: .inserted, mode: "Polish"))
        #expect(screens.frames[1]!.contains(try #require(hud.panelFrame)))

        hud.render(.recording(mode: "Polish", level: 0, latchedTrigger: nil))
        #expect(screens.frames[2]!.contains(try #require(hud.panelFrame)))

        screens.focused = 1
        hud.render(.transcribing(mode: "Polish"))
        hud.render(.error(message: "Nothing was heard.", action: nil))
        #expect(screens.frames[2]!.contains(try #require(hud.panelFrame)))
    }

    @Test func aTakeWithAListIsMeasuredForTheDisplayItAppearsOn() throws {
        let conversations = (1...20).map {
            AgentConversation(id: "c\($0)", agent: "claude", pid: $0, cwd: "/src/p\($0)", handle: "p\($0)", state: .idle, connectorLive: true)
        }
        let roster = AgentRoster(frozen: conversations, live: conversations, focused: nil)
        let screens = FakeDisplays([1: CGRect(x: -40000, y: -40000, width: 800, height: 400), 2: CGRect(x: -39100, y: -40000, width: 800, height: 1400)])
        let hud = testHUD(
            defaults: ScratchDefaults.make(), displays: screens.displays)
        defer { hud.render(.hidden) }

        screens.focused = 1
        hud.render(.recording(mode: "Agent", level: 0, latchedTrigger: nil, agents: roster))
        let short = try #require(hud.panelFrame)
        hud.render(.transcribing(mode: "Agent"))
        screens.focused = 2
        hud.render(.recording(mode: "Agent", level: 0, latchedTrigger: nil, agents: roster))
        let tall = try #require(hud.panelFrame)
        #expect(screens.frames[2]!.contains(tall))
        #expect(tall.height > short.height)

        let fresh = testHUD(
            defaults: ScratchDefaults.make(), displays: screens.displays)
        defer { fresh.render(.hidden) }
        fresh.render(.recording(mode: "Agent", level: 0, latchedTrigger: nil, agents: roster))
        #expect(try #require(fresh.panelFrame).height == tall.height)
    }

    @Test func aDisplayThatChangesWhileTheHUDIsUpMovesItAndOneThatGoesAwayIsNotUsedAgain() throws {
        let screens = FakeDisplays([1: CGRect(x: -40000, y: -40000, width: 800, height: 600), 2: CGRect(x: -39100, y: -40000, width: 800, height: 600)])
        let defaults = ScratchDefaults.make()
        HUDAnchorStore.save(.bottomCenter, defaults)
        let hud = testHUD(defaults: defaults, displays: screens.displays)
        defer { hud.render(.hidden) }

        screens.focused = 2
        hud.render(.recording(mode: "Polish", level: 0, latchedTrigger: nil))
        screens.frames[2] = CGRect(x: -39100, y: -39800, width: 1000, height: 700)
        hud.screensChanged()
        let moved = try #require(hud.panelFrame)
        #expect(screens.frames[2]!.contains(moved))
        #expect(moved.minY == screens.frames[2]!.minY + HUDAnchor.defaultMargin)

        screens.frames[2] = nil
        screens.focused = nil
        hud.render(.complete(outcome: .inserted, mode: "Polish"))
        hud.render(.hidden)
        hud.render(.recording(mode: "Polish", level: 0, latchedTrigger: nil))
        #expect(screens.frames[1]!.contains(try #require(hud.panelFrame)))
    }

    @Test func aDoubleTapTakeLeavesKeyFocusWithTheAppAndClaimsEscapeInstead() {
        let escape = FakeChordRegistrar()
        let hud = testHUD(defaults: ScratchDefaults.make(), escape: escape)
        defer { hud.render(.hidden) }
        var cancels = 0
        hud.canCancel = { true }
        hud.onEscapeCancel = { cancels += 1 }

        hud.setKeyFocusFree(true)
        #expect(escape.lastRegistrations.isEmpty)
        hud.render(.recording(mode: "Polish", level: 0, latchedTrigger: "⌘"))
        #expect(hud.panelCanBecomeKey == false)
        #expect(escape.lastRegistrations.map(\.keyCode) == [EscapeClaim.keyCode])
        #expect(escape.lastRegistrations.first?.modifiers.isEmpty == true)

        escape.lastRegistrations.first?.onPressed()
        #expect(cancels == 1)

        hud.render(.complete(outcome: .inserted, mode: "Polish"))
        #expect(escape.lastRegistrations.isEmpty)
    }

    @Test func aRefusedEscapeClaimFallsBackToKeyFocusSoEscapeStillCancels() {
        let escape = FakeChordRegistrar()
        escape.refuses = true
        let hud = testHUD(defaults: ScratchDefaults.make(), escape: escape)
        defer { hud.render(.hidden) }
        var cancels = 0
        hud.canCancel = { true }
        hud.onEscapeCancel = { cancels += 1 }
        hud.setKeyFocusFree(true)
        hud.render(.recording(mode: "Polish", level: 0, latchedTrigger: "⌘"))
        #expect(hud.panelCanBecomeKey == true)
        let escapeKey = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        #expect(hud.localKeyMonitorHandler(escapeKey) == nil)
        #expect(cancels == 1)
    }

    @Test func otherTakesKeepKeyFocusAndAlsoClaimEscape() {
        let escape = FakeChordRegistrar()
        let hud = testHUD(defaults: ScratchDefaults.make(), escape: escape)
        defer { hud.render(.hidden) }
        hud.canCancel = { true }
        hud.setKeyFocusFree(true)
        hud.setKeyFocusFree(false)
        hud.render(.recording(mode: "Polish", level: 0, latchedTrigger: nil))
        #expect(hud.panelCanBecomeKey == true)
        #expect(escape.lastRegistrations.map(\.keyCode) == [EscapeClaim.keyCode])
    }

    @Test func aClaimedEscapeWithNothingToCancelDoesNothing() throws {
        let escape = FakeChordRegistrar()
        let hud = testHUD(defaults: ScratchDefaults.make(), escape: escape)
        defer { hud.render(.hidden) }
        var cancels = 0
        var cancellable = true
        hud.canCancel = { cancellable }
        hud.onEscapeCancel = { cancels += 1 }
        hud.setKeyFocusFree(true)
        hud.render(.recording(mode: "Polish", level: 0, latchedTrigger: "⌘"))
        let press = try #require(escape.lastRegistrations.first?.onPressed)
        cancellable = false
        press()
        #expect(cancels == 0)
    }

    @Test func escapeDoesWhatEachDrawersWayOutDoes() throws {
        let escape = FakeChordRegistrar()
        let hud = testHUD(defaults: ScratchDefaults.make(), escape: escape)
        defer { hud.render(.hidden) }
        var dismissed: [Int] = []
        var cancels = 0
        hud.canCancel = { false }
        hud.onEscapeCancel = { cancels += 1 }
        hud.onCancelVoiceCommandChoice = { dismissed.append($0) }
        let prompt = HUDPreview.choicePrompt
        hud.render(.choice(prompt, status: .waiting(note: nil)))
        #expect(escape.lastRegistrations.map(\.keyCode) == [EscapeClaim.keyCode])
        escape.lastRegistrations.first?.onPressed()
        #expect(dismissed == [prompt.id])
        #expect(cancels == 0)
        hud.canCancel = { true }
        hud.setKeyFocusFree(true)
        hud.render(.choice(prompt, status: .listening(latchedTrigger: nil)))
        escape.lastRegistrations.first?.onPressed()
        #expect(dismissed == [prompt.id])
        #expect(cancels == 1)
        var closed = 0
        hud.onCloseHelp = { closed += 1 }
        hud.render(try #require(HUDPreview.state(named: "help-short")))
        #expect(escape.lastRegistrations.map(\.keyCode) == [EscapeClaim.keyCode])
        escape.lastRegistrations.first?.onPressed()
        #expect(closed == 1)
        hud.render(.complete(outcome: .inserted, mode: "Polish"))
        #expect(escape.lastRegistrations.isEmpty)
    }

    @Test func aQuestionRendersEveryRowWithinTheScreen() {
        let hud = testHUD()
        hud.render(HUDPreview.state(named: "choice-five")!)
        let height = hud.panelFrame?.height ?? 0
        #expect(height > 200)
        #expect(height < 600)
        #expect(hud.panelFrame?.width == HUDState.recording(mode: "Polish", level: 0, latchedTrigger: nil).panelWidth)
        hud.render(.hidden)
    }

    @Test func clickingAWaitingQuestionRunsEachRowWithoutTakingKeyFocus() throws {
        let hud = testHUD()
        var hits: [String] = []
        hud.onChooseVoiceCommand = { _, identity in if hits.last != identity { hits.append(identity) } }
        hud.onCancelVoiceCommandChoice = { _ in if hits.last != "cancel" { hits.append("cancel") } }
        hud.render(.choice(HUDPreview.choicePrompt, status: .waiting(note: nil)))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let view = try #require(hud.panelContentView)
        let window = try #require(view.window)
        var y = view.bounds.maxY - 2
        while y > 0 {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 40, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1)!
                window.sendEvent(event)
            }
            y -= 4
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(hits == HUDPreview.choicePrompt.rows.map(\.identity) + ["cancel"])
        #expect(!window.isKeyWindow)
        hud.render(.hidden)
    }

    @Test func waitingForCheckAudioSaysSoAndHowToDiscardTheDictation() throws {
        let waiting = try #require(HUDPreview.state(named: "waiting-check"))
        #expect(waiting.secondaryText == "Waiting for Check Audio to finish\u{2026}")
        #expect(waiting.offersDiscard)
        #expect(!waiting.holdsKeyFocus)
        #expect(!waiting.isPassive)
        let stalled = try #require(HUDPreview.state(named: "waiting-check-stalled"))
        #expect(stalled.indicator == .error)
        #expect(stalled.offersDiscard)
        let said = try #require(stalled.secondaryText)
        #expect(said == "Check Audio is taking longer than expected. Your recording is held until it ends; quitting \(Branding.appName) discards it.")
        #expect(stalled.voiceOverAnnouncement == [stalled.primaryText, said].compactMap { $0 }.joined(separator: ". "))
    }

    @Test func waitingForAnUnfocusedPageSaysWhatToClick() {
        let waiting = HUDState.waitingForFront(mode: "Agent", host: "Ultimate for app", click: true)
        #expect(waiting.secondaryText == "Click in Ultimate for app\u{2019}s message box to send\u{2026}")
        #expect(waiting.voiceOverAnnouncement == waiting.secondaryText)
        #expect(waiting.escapeAction == "Cancel")
    }

    @Test func waitingForASlowPageSaysSoAndEscCancelsItLikeTranscribing() throws {
        let waiting = try #require(HUDPreview.state(named: "waiting-front"))
        #expect(waiting.primaryText == "Agent")
        #expect(waiting.secondaryText == "Waiting for Example Agents to show its conversation\u{2026}")
        #expect(waiting.voiceOverAnnouncement == waiting.secondaryText)
        #expect(waiting.indicator == .processing)
        #expect(waiting.escapeAction == "Cancel")
        #expect(waiting.holdsKeyFocus == HUDState.transcribing(mode: "Agent").holdsKeyFocus)
        #expect(waiting.escapeRecovery == "Click the HUD, then press Esc to cancel.")
        #expect(!waiting.isPassive)
        let escape = FakeChordRegistrar()
        let hud = testHUD(defaults: ScratchDefaults.make(), escape: escape)
        defer { hud.render(.hidden) }
        var cancels = 0
        hud.canCancel = { true }
        hud.onEscapeCancel = { cancels += 1 }
        hud.render(waiting)
        escape.lastRegistrations.first?.onPressed()
        #expect(cancels == 1)
    }

    @Test func waitingForCheckAudioClaimsEscapeFromAnyAppWithoutTakingKeyFocus() throws {
        let escape = FakeChordRegistrar()
        let hud = testHUD(defaults: ScratchDefaults.make(), escape: escape)
        defer { hud.render(.hidden) }
        var cancels = 0
        hud.canCancel = { true }
        hud.onEscapeCancel = { cancels += 1 }
        hud.render(try #require(HUDPreview.state(named: "waiting-check")))
        #expect(hud.panelCanBecomeKey == false)
        #expect(escape.lastRegistrations.map(\.keyCode) == [EscapeClaim.keyCode])
        escape.lastRegistrations.first?.onPressed()
        #expect(cancels == 1)
        hud.render(try #require(HUDPreview.state(named: "waiting-check-stalled")))
        #expect(escape.lastRegistrations.map(\.keyCode) == [EscapeClaim.keyCode])
        hud.render(.transcribing(mode: "Plain Dictation"))
        #expect(escape.lastRegistrations.map(\.keyCode) == [EscapeClaim.keyCode])
        hud.render(.hidden)
        #expect(escape.lastRegistrations.isEmpty)
    }

    @Test func clickingDiscardDictationDiscardsItWithoutTakingKeyFocus() throws {
        let hud = testHUD(defaults: ScratchDefaults.make())
        var discards = 0
        hud.canCancel = { true }
        hud.onEscapeCancel = { discards += 1 }
        hud.render(try #require(HUDPreview.state(named: "waiting-check-stalled")))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let view = try #require(hud.panelContentView)
        let window = try #require(view.window)
        var y = view.bounds.maxY - 2
        while y > 0, discards == 0 {
            for x in stride(from: CGFloat(20), to: view.bounds.maxX, by: 20) where discards == 0 {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(
                        with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: 1)!
                    window.sendEvent(event)
                }
            }
            y -= 4
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(discards == 1)
        #expect(!window.isKeyWindow)
        hud.render(.hidden)
    }
}
