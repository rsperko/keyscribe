import AppKit
import CoreGraphics
import KeyScribeKit

// A single repair action an error HUD can offer (ui_design.md §5: one clear next step). Only used
// where a concrete fix exists — otherwise the state offers nothing rather than a misleading Retry.
enum HUDErrorAction: Equatable {
    case openMicrophoneSettings
    case openAccessibilitySettings
    case openAutomationSettings
    case openSpeechModels
    case openAIService(String)
    case openAgents(String, reveal: [String] = [])

    var buttonTitle: String {
        switch self {
        case .openMicrophoneSettings: "Open Microphone Settings"
        case .openAccessibilitySettings: "Open Accessibility Settings"
        case .openAutomationSettings: "Open Automation Settings"
        case .openSpeechModels: "Open Speech Models"
        case .openAIService: "AI Service Settings…"
        case .openAgents: "Open Agent Settings"
        }
    }
}

struct RecordingCountdown: Equatable {
    let secondsLeft: Int
    let totalSeconds: Int

    init(secondsLeft: Int, totalSeconds: Int) {
        self.secondsLeft = secondsLeft
        self.totalSeconds = totalSeconds
    }

    init?(remaining: Double, warningSeconds: Double) {
        guard remaining <= warningSeconds else { return nil }
        self.init(secondsLeft: max(0, Int(remaining.rounded(.up))), totalSeconds: Int(warningSeconds.rounded(.up)))
    }

    var fractionLeft: Double {
        totalSeconds > 0 ? Double(secondsLeft) / Double(totalSeconds) : 0
    }

    var clockText: String {
        String(format: "%d:%02d", secondsLeft / 60, secondsLeft % 60)
    }
}

struct VoiceCommandChoicePrompt: Equatable {
    let id: Int
    let title: String
    let rows: [VoiceCommandChoiceRow]
    let hint: String

    var announcement: String {
        let rows = rows.map { "\($0.number), \($0.name), \($0.detail)" }
        return ([title] + rows + [hint]).joined(separator: ". ")
    }
}

enum VoiceCommandChoiceStatus: Equatable {
    case waiting(note: String?, heard: HeardExcerpt? = nil, action: HUDErrorAction? = nil)
    case listening(latchedTrigger: String?)
    case working
}

struct HUDDestination: Equatable {
    enum Kind: Equatable { case conversationInFront, app, selection, insertedInto }

    let kind: Kind
    let name: String
    var icon: NSImage?

    var caption: String {
        switch kind {
        case .conversationInFront: "To the conversation in front"
        case .app: "Inserting into"
        case .selection: "Replacing the selection in"
        case .insertedInto: "Inserted into"
        }
    }

    var spoken: String { "\(caption) \(name)" }
}

enum HUDState: Equatable {
    case hidden
    case ready(mode: String)
    case recording(
        mode: String?, level: Float, latchedTrigger: String?, countdown: RecordingCountdown? = nil, agents: AgentRoster? = nil,
        destination: HUDDestination? = nil)
    case loadingModel(mode: String)
    case transcribing(mode: String, status: String? = nil)
    case waitingForCheck(mode: String, stalled: Bool)
    case rewriting(connection: String, mode: String, redacted: Bool, contextCategories: [String], offerLocalTranscript: Bool, answering: Bool = false)
    case localFallback(outcome: DictationOutcome, mode: String, reason: String? = nil, connectionId: String? = nil)
    case rewriteSkipped(outcome: DictationOutcome, mode: String, seconds: Double)
    case complete(
        outcome: DictationOutcome, mode: String, notice: String? = nil, spokenEdits: String? = nil, destination: HUDDestination? = nil)
    case commandDone(summary: String, detail: String = HUDState.commandDetail)
    case stoppedAtLimit(outcome: DictationOutcome, limit: String, rewriteSkipped: Bool)
    case error(message: String, action: HUDErrorAction?, heard: HeardExcerpt? = nil, pastesLast: Bool = false)
    case advisory(message: String)
    case choice(VoiceCommandChoicePrompt, status: VoiceCommandChoiceStatus, level: Float = 0)
    case help(SpokenHelp)
}

enum HUDIndicator: Equatable {
    case none
    case choice
    case ready
    case preparing
    case recording
    case processing
    case complete
    case warning
    case limit
    case skipped
    case error
    case advisory
    case help
}

extension HUDState {
    var indicator: HUDIndicator {
        switch self {
        case .hidden:
            return .none
        case .ready:
            return .ready
        case .recording:
            return .recording
        case .loadingModel:
            return .preparing
        case .transcribing, .rewriting, .waitingForCheck(_, false):
            return .processing
        case .waitingForCheck(_, true):
            return .error
        case .complete, .commandDone:
            return .complete
        case .rewriteSkipped(.failed, _, _):
            return .error
        case .rewriteSkipped:
            return .skipped
        case .localFallback:
            return .warning
        case .stoppedAtLimit:
            return .limit
        case .error:
            return .error
        case .advisory:
            return .advisory
        case .choice(_, .waiting, _):
            return .choice
        case .choice(_, .listening, _):
            return .recording
        case .choice(_, .working, _):
            return .processing
        case .help:
            return .help
        }
    }

    var primaryText: String? {
        switch self {
        case .hidden:
            return nil
        case .ready(let mode):
            return mode
        case .recording(_, _, _, _, let agents?, _):
            return agents.targetName.map { "To \($0)" } ?? AgentRecipient.nothingFocused
        case .recording(let mode, _, _, _, nil, _):
            return mode
        case .loadingModel(let mode):
            return mode
        case .transcribing(let mode, _), .waitingForCheck(let mode, _):
            return mode
        case .rewriting(_, let mode, _, _, _, _):
            return mode
        case .rewriteSkipped(.failed, _, _):
            return Self.completePrimary(.failed)
        case .localFallback(let outcome, _, _, _), .rewriteSkipped(let outcome, _, _):
            if case .copied = outcome { return "Copied without rewriting" }
            return "Inserted without rewriting"
        case .complete(let outcome, _, _, _, _):
            return Self.completePrimary(outcome)
        case .commandDone(let summary, _):
            return summary
        case .stoppedAtLimit(_, let limit, _):
            return "Stopped at the \(limit) limit"
        case .error(let message, _, _, _), .advisory(let message):
            return message
        case .choice(let prompt, _, _):
            return prompt.title
        case .help(let help):
            return help.title
        }
    }

    var errorAction: HUDErrorAction? {
        switch self {
        case .error(_, let action, _, _), .choice(_, .waiting(_, _, let action), _): action
        case .localFallback(_, _, _?, let connectionId?): .openAIService(connectionId)
        default: nil
        }
    }

    var secondaryText: String? {
        switch self {
        case .ready:
            return "Next dictation"
        case .recording(let mode, _, _, let countdown?, nil, _?):
            return [mode, "Stops in \(countdown.clockText)"].compactMap { $0 }.joined(separator: " · ")
        case .recording(let mode, _, let latchedTrigger, nil, nil, _?):
            return [mode, latchedTrigger.map { "Listening — tap \($0) again to stop" } ?? "Listening"].compactMap { $0 }
                .joined(separator: " · ")
        case .recording(_, _, _, let countdown?, _, _):
            return "Stops in \(countdown.clockText)"
        case .recording(_, _, let latchedTrigger, nil, _, _):
            return latchedTrigger.map { "Listening — tap \($0) again to stop" } ?? "Listening"
        case .loadingModel:
            return "Loading speech model…"
        case .transcribing(_, let status):
            return status ?? "Transcribing"
        case .waitingForCheck(_, false):
            return "Waiting for Check Audio to finish\u{2026} Esc discards this dictation."
        case .waitingForCheck(_, true):
            return "Check Audio is taking longer than expected. Your recording is held until it ends; quitting \(Branding.appName) discards it."
        case .rewriting(let connection, _, _, _, _, let answering):
            return answering ? "Answering with \(connection)" : "Rewriting with \(connection)"
        case .localFallback(.copied(let copied), _, let reason?, _):
            return Self.joined(Self.copiedSecondary(copied), Self.rewriteFailureSummary(reason))
        case .rewriteSkipped(.copied(let copied), _, let seconds):
            return Self.joined(Self.copiedSecondary(copied), Self.skippedLine(seconds))
        case .rewriteSkipped(_, _, let seconds):
            return Self.skippedLine(seconds)
        case .complete(.copied(let copied), _, let notice, let edits, _):
            let line = notice.map { Self.joined(Self.copiedSecondary(copied), $0) } ?? Self.copiedSecondary(copied)
            return edits.map { Self.joined(line, Self.spokenEditsLine($0)) } ?? line
        case .localFallback(.copied(let reason), _, _, _), .stoppedAtLimit(.copied(let reason), _, _):
            return Self.copiedSecondary(reason)
        case .stoppedAtLimit(_, _, let rewriteSkipped):
            return rewriteSkipped
                ? "Inserted without rewriting — dictate again to continue"
                : "Inserted — dictate again to continue"
        case .complete(_, let mode, let notice, let edits, _):
            let line = notice ?? mode
            return edits.map { Self.joined(line, Self.spokenEditsLine($0)) } ?? line
        case .commandDone(_, let detail):
            return detail
        case .localFallback(_, _, let reason, _):
            return Self.rewriteFailureSummary(reason)
        case .choice(_, .waiting(let note, let heard, _), _):
            return heard?.text ?? note
        case .choice(_, .listening(let latchedTrigger), _):
            return latchedTrigger.map { "Listening \u{2014} tap \($0) again to stop" } ?? "Listening"
        case .choice(_, .working, _):
            return "Transcribing"
        case .error(_, _, let heard, _):
            return heard?.text
        case .advisory:
            return nil
        case .help:
            return Self.helpHeading
        case .hidden:
            return nil
        }
    }

    var secondaryIsHeardExcerpt: Bool {
        switch self {
        case .error(_, _, _?, _), .choice(_, .waiting(_, _?, _), _): true
        default: false
        }
    }

    // Cloud-rewrite data-boundary categories as discrete badges rather than one collapsed line
    // (ui_components.md). A rewrite is always cloud; redaction forces context off, mirroring
    // HistoryEntry.dataBoundaryLabels.
    var dataBoundaryBadges: [String] {
        guard case .rewriting(_, _, let redacted, let contextCategories, _, let answering) = self else { return [] }
        var labels = [answering ? "Cloud answer" : "Cloud rewrite"]
        if redacted { labels.append("Best-effort redaction") }
        labels.append(contentsOf: contextCategories.compactMap(HistoryEntry.contextLabel))
        return labels
    }

    var offersDiscard: Bool {
        if case .waitingForCheck = self { return true }
        return false
    }

    var claimsEscapeWithoutFocus: Bool { offersDiscard }

    var offersPasteLast: Bool {
        switch self {
        case .complete(.copied(let reason), _, _, _, _), .localFallback(.copied(let reason), _, _, _),
             .stoppedAtLimit(.copied(let reason), _, _), .rewriteSkipped(.copied(let reason), _, _):
            // A synthetic ⌘V is itself blocked without Accessibility, so don't offer a button that can't
            // work — the text is already on the clipboard for a manual paste.
            return reason != .accessibilityDenied
        case .error(_, _, _, let pastesLast):
            return pastesLast
        default:
            return false
        }
    }

    private static func copiedSecondary(_ reason: FallbackReason) -> String {
        switch reason {
        case .accessibilityDenied:
            return "Accessibility is off — copied to the clipboard. Paste with ⌘V."
        case .secureField:
            // Says only what the insert path can prove. A field that turns secure after the commit-time probe
            // is caught here but may already have been rewritten, so this must not claim "kept local" (X-1).
            return "Password field — copied to the clipboard. Paste with ⌘V."
        case .appChanged, .focusChanged, .unknownTarget:
            return "Focus changed while \(Branding.appName) was working"
        }
    }

    static let helpHeading = "What you can say"

    var spokenHelp: SpokenHelp? {
        if case .help(let help) = self { return help }
        return nil
    }

    var recordingCountdown: RecordingCountdown? {
        if case .recording(_, _, _, let countdown, _, _) = self { return countdown }
        return nil
    }

    var offersLocalTranscript: Bool {
        if case .rewriting(_, _, _, _, let offer, _) = self { return offer }
        return false
    }

    var contentHeight: CGFloat {
        let base: CGFloat
        if offersLocalTranscript || offersPasteLast || offersDiscard || errorAction != nil {
            base = dataBoundaryBadges.isEmpty ? 92 : 104
        } else {
            base = dataBoundaryBadges.isEmpty ? 64 : 78
        }
        return base + fallbackReasonHeight
    }

    var fallbackReasonHeight: CGFloat {
        guard hasLongSecondary, let secondaryText else { return 0 }
        let lines = (Double(secondaryText.count) / 40).rounded(.up)
        return CGFloat(max(0, lines - 1)) * 14
    }

    func noting(_ line: String) -> HUDState? {
        switch self {
        case .complete(let outcome, let mode, let notice, let edits, let destination):
            return .complete(
                outcome: outcome, mode: mode, notice: notice.map { Self.joined($0, line) } ?? line, spokenEdits: edits,
                destination: destination)
        case .error(let message, let action, let heard, let pastesLast):
            return .error(message: Self.joined(message, line), action: action, heard: heard, pastesLast: pastesLast)
        default:
            return nil
        }
    }

    var hidesAfterSeconds: Double {
        if hasLongSecondary { return 5 }
        if case .stoppedAtLimit = self { return 5 }
        return 2
    }

    private var hasLongSecondary: Bool {
        switch self {
        case .localFallback(_, _, _?, _), .complete(_, _, _?, _, _), .complete(_, _, _, _?, _), .rewriteSkipped, .waitingForCheck: true
        default: false
        }
    }

    // A stable VoiceOver announcement per state-change edge (ui_design.md §9). Level ticks are
    // deliberately NOT announced (HUDController.render early-returns before this is read), so a recording
    // announcement fires once on entry, never per tick. Transient/dismissal states carry none.
    var voiceOverAnnouncement: String? {
        switch self {
        case .hidden, .ready:
            return nil
        case .recording(_, _, _, let countdown?, _, _):
            return "Recording stops in \(countdown.secondsLeft) seconds"
        case .recording(_, _, _, nil, let agents?, _):
            let sessions = agents.rows.count == 1 ? "1 session" : "\(agents.rows.count) sessions"
            let to = agents.targetName.map { "Recording to \($0)" } ?? "Recording. \(AgentRecipient.nothingFocused)"
            return "\(to). \(sessions)"
        case .recording(_, _, _, nil, nil, let destination?):
            return "Recording. \(destination.spoken)"
        case .recording:
            return "Recording"
        case .loadingModel:
            return "Loading speech model"
        case .transcribing(_, let status):
            return status ?? "Transcribing"
        case .rewriting(let connection, _, _, _, _, let answering):
            return answering ? "Answering with \(connection)" : "Rewriting with \(connection)"
        case .complete(.inserted, _, _, _, let destination?):
            return [destination.spoken, secondaryText].compactMap { $0 }.joined(separator: ". ")
        case .localFallback, .rewriteSkipped, .complete, .commandDone, .stoppedAtLimit, .error, .advisory, .waitingForCheck:
            return [primaryText, secondaryText].compactMap { $0 }.joined(separator: ". ")
        case .choice(let prompt, _, _):
            return prompt.announcement
        case .help(let help):
            return [help.title, Self.helpHeading, help.status].compactMap { $0 }.joined(separator: ". ")
        }
    }

    // A retained list is announced once; later edges announce only what changed about it.
    func voiceOverAnnouncement(after previous: HUDState) -> String? {
        if case .recording(_, _, _, let countdown, let agents, let destination) = self,
           case .recording(_, _, _, let shown, let before, let was) = previous {
            if shown == nil && countdown != nil { return voiceOverAnnouncement }
            if agents == nil {
                guard let destination, destination != was else { return nil }
                return destination.spoken
            }
            guard let name = agents?.targetName, name != before?.targetName else { return nil }
            return "Recording to \(name)"
        }
        guard case .choice(let prompt, let status, _) = self,
              case .choice(let shown, _, _) = previous, shown.id == prompt.id else { return voiceOverAnnouncement }
        switch status {
        case .waiting(let note, let heard, _): return heard?.text ?? note
        case .listening: return "Recording"
        case .working: return "Transcribing"
        }
    }

    var isPassive: Bool {
        switch self {
        case .recording, .loadingModel, .transcribing, .rewriting, .choice, .waitingForCheck: false
        case .hidden, .ready, .localFallback, .rewriteSkipped, .complete, .commandDone, .stoppedAtLimit,
             .error, .advisory, .help: true
        }
    }

    var isWaitingForChoice: Bool {
        if case .choice(_, .waiting, _) = self { return true }
        return false
    }

    var agentRoster: AgentRoster? {
        if case .recording(_, _, _, _, let agents, _) = self { return agents }
        return nil
    }

    var destination: HUDDestination? {
        switch self {
        case .recording(_, _, _, _, let agents?, _):
            return agents.targetName.map { HUDDestination(kind: .conversationInFront, name: $0) }
        case .recording(_, _, _, _, nil, let destination), .complete(.inserted, _, _, _, let destination):
            return destination
        default:
            return nil
        }
    }

    var showsDestinationPlate: Bool { destination != nil || agentRoster != nil }

    var plateAccessibilityLabel: String? {
        guard agentRoster == nil else { return nil }
        return destination?.spoken
    }

    static var plateNameFont: NSFont { NSFont.systemFont(ofSize: 17, weight: .semibold) }
    static var plateSmallFont: NSFont { NSFont.systemFont(ofSize: 11) }
    static let plateTextWidth: CGFloat = 200
    static let plateLineSpacing: CGFloat = 1
    static let hostIconSize: CGFloat = 13
    static let plateIconSize: CGFloat = 18
    static let plateIconGap: CGFloat = 6
    static let headerLineSpacing: CGFloat = 2

    static var emptyPlateFont: NSFont { NSFont.systemFont(ofSize: 13, weight: .semibold) }
    static let emptyPlateInset = CGSize(width: 8, height: 5)

    var listHeaderSlot: CGFloat {
        guard agentRoster != nil else { return Self.listHeaderHeight }
        func height(_ text: String, _ font: NSFont, inset: CGFloat = 0) -> CGFloat {
            ceil(NSAttributedString(string: text, attributes: [.font: font]).boundingRect(
                with: CGSize(width: Self.plateTextWidth - inset, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        }
        let iconInset = agentRoster?.targetApp == nil ? 0 : Self.plateIconSize + Self.plateIconGap
        let plate = destination.map {
            height($0.caption, Self.plateSmallFont) + Self.plateLineSpacing + height($0.name, Self.plateNameFont, inset: iconInset)
        } ?? height(AgentRecipient.nothingFocused, Self.emptyPlateFont, inset: Self.emptyPlateInset.width * 2)
            + Self.emptyPlateInset.height * 2
        let status = secondaryText.map { Self.headerLineSpacing + height($0, Self.plateSmallFont) } ?? 0
        return max(Self.listHeaderHeight, plate + status)
    }

    var listHeaderSlotExtent: CGFloat { listHeaderSlot + (Self.listHeaderExtent - Self.listHeaderHeight) }

    var agentRosterHint: String? {
        guard let agents = agentRoster else { return nil }
        guard let first = agents.rows.first else { return "No agent sessions are running." }
        let namesOff = "Names are off until they can be loaded"
        let example = agents.namesAvailable ? Self.addressExample : Self.rowExample
        guard agents.rows.contains(where: \.target) else {
            return agents.namesAvailable ? "Start with \(example(first)), then your message." : "\(namesOff). Start with \(example(first)), then your message."
        }
        let source = "The conversation in front of you."
        guard let other = agents.rows.first(where: { !$0.target }) else {
            return agents.namesAvailable ? source : "\(source) \(namesOff)."
        }
        guard agents.namesAvailable else { return "\(source) \(namesOff); to talk to another, say \(example(other))." }
        return "\(source) To talk to another, say \(example(other))."
    }

    private static func rowExample(_ row: AgentRoster.Row) -> String {
        "\u{201C}tell conversation \(row.number) \u{2026}\u{201D}"
    }

    private static func addressExample(_ row: AgentRoster.Row) -> String {
        "\u{201C}tell \(row.name) \u{2026}\u{201D} or \u{201C}tell conversation \(row.number) \u{2026}\u{201D}"
    }

    static let agentRowHeight: CGFloat = 40
    static let listHeaderHeight: CGFloat = 44
    static let listHeaderExtent: CGFloat = listHeaderHeight + 10
    static let agentRowStep: CGFloat = agentRowHeight + 2

    var hasList: Bool { spokenHelp != nil || agentRoster != nil }

    static let helpRowSpacing: CGFloat = 6
    static let helpGroupGap: CGFloat = 6
    static let helpScrollGutter: CGFloat = 14
    static let helpRowWidth: CGFloat = 252

    static func helpDetail(_ row: SpokenHelp.Row) -> String {
        [row.effect, row.note].compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    static func helpListHeight(_ help: SpokenHelp, screenHeight: CGFloat) -> CGFloat? {
        let cap = HUDAnchor.listCap(screenHeight: screenHeight)
        return helpContentHeight(help) > cap ? cap : nil
    }

    static func helpContentHeight(_ help: SpokenHelp) -> CGFloat {
        func height(_ text: String, _ font: NSFont) -> CGFloat {
            ceil(NSAttributedString(string: text, attributes: [.font: font]).boundingRect(
                with: CGSize(width: helpRowWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        }
        let said = NSFont.systemFont(ofSize: 13, weight: .medium)
        let detail = NSFont.systemFont(ofSize: 11)
        let heading = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let heights = help.groups.enumerated().flatMap { index, group in
            [(index == 0 ? 0 : helpGroupGap) + height(group.heading, heading)]
                + group.rows.map { height($0.said, said) + 1 + height(helpDetail($0), detail) }
        }
        return heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * helpRowSpacing
    }

    static func agentRowsShown(screenHeight: CGFloat) -> Int {
        max(1, Int(HUDAnchor.listCap(screenHeight: screenHeight) / agentRowStep))
    }

    static func agentListHeight(rows: Int, screenHeight: CGFloat) -> CGFloat? {
        let visible = agentRowsShown(screenHeight: screenHeight)
        guard rows > visible else { return nil }
        return CGFloat(visible) * agentRowStep
    }

    static func spoken(_ row: AgentRoster.Row) -> String {
        [String(row.number), row.name, row.detail, row.state, row.target ? "in front" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }

    var panelWidth: CGFloat {
        if case .choice = self { return 320 }
        if offersPasteLast && errorAction != nil { return 380 }
        return 280
    }

    // The cancellable states that are also VISIBLE (machine.state stays .transcribing through the cloud
    // rewrite). The HUD takes key focus in these so ESC cancels locally. Arming is cancellable but shows no
    // HUD, so ESC does not reach us there — the trigger itself cancels an arming dictation (handleCommit).
    var holdsKeyFocus: Bool {
        switch self {
        case .transcribing(_, _?): return false
        case .recording, .loadingModel, .transcribing, .rewriting: return true
        case .choice(_, .listening, _), .choice(_, .working, _): return true
        default: return false
        }
    }

    private static func spokenEditsLine(_ edits: String) -> String {
        "Spoken edits: " + edits
    }

    static func skippedLine(_ seconds: Double) -> String {
        "You skipped the rewrite after \(String(format: "%.1f", seconds)) seconds."
    }

    private static func rewriteFailureSummary(_ reason: String?) -> String {
        switch reason {
        case ProviderTransportError.limitBeforeAnswer(reasoningEvidence: true).rewriteFailureReason:
            return "The model reached its output limit while reasoning."
        case ProviderTransportError.limitBeforeAnswer(reasoningEvidence: false).rewriteFailureReason:
            return "The model reached its output limit before writing an answer."
        case ProviderTransportError.truncated.rewriteFailureReason:
            return "The model reached its output limit."
        case RewriteService.deadlineReason(seconds: RewriteService.defaultDeadlineSeconds):
            return "The rewrite took too long."
        default:
            return reason ?? "Rewrite could not be completed"
        }
    }

    // Where the text went is read first; a cause or caveat follows as its own sentence.
    private static func joined(_ disposition: String, _ detail: String) -> String {
        disposition + (disposition.hasSuffix(".") ? " " : ". ") + detail
    }

    private static func completePrimary(_ outcome: DictationOutcome) -> String {
        switch outcome {
        case .inserted: return "Inserted"
        case .copied: return "Copied instead of inserted"
        case .noSpeech: return "No speech detected"
        case .failed: return "Dictation failed"
        }
    }
}

@MainActor
protocol HUDPresenting: AnyObject {
    func render(_ state: HUDState)
    func relinquishKeyFocus()
    func setKeyFocusFree(_ free: Bool)
}

extension HUDPresenting {
    func relinquishKeyFocus() {}
    func setKeyFocusFree(_ free: Bool) {}
}

extension HUDState {
    static let commandDetail = "Voice command"
    static let commandStillRunningDetail = "Started, still running"
    static var settingsReplaced: String {
        "settings.toml was changed outside \(Branding.appName), so its contents replaced Settings changes that hadn\u{2019}t been saved. Check Settings and make them again."
    }
}
