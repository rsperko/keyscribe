import AppKit
import CoreGraphics
import KeyScribeKit

// A single repair action an error HUD can offer (ui_design.md §5: one clear next step). Only used
// where a concrete fix exists — otherwise the state offers nothing rather than a misleading Retry.
enum HUDErrorAction: Equatable {
    case openMicrophoneSettings
    case openAccessibilitySettings
    case openAutomationSettings
    case askAutomation(String)
    case openSpeechModels
    case openAIService(String)
    case openAgents(String, reveal: [String] = [])

    var buttonTitle: String {
        switch self {
        case .openMicrophoneSettings: "Microphone Settings\u{2026}"
        case .openAccessibilitySettings: "Accessibility Settings\u{2026}"
        case .openAutomationSettings: "Automation Settings\u{2026}"
        case .askAutomation: "Allow Access\u{2026}"
        case .openSpeechModels: "Speech Models\u{2026}"
        case .openAIService: "AI Service Settings\u{2026}"
        case .openAgents: "Agent Settings\u{2026}"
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
    let note: String?
    let shortcut: KeyDescriptor?

    struct Hint: Equatable {
        let lead: String
        let shortcut: KeyDescriptor?
        let tail: String

        var text: String { lead + (shortcut?.displayString ?? "") + tail }
    }

    func hint(_ status: VoiceCommandChoiceStatus) -> Hint? {
        let statusNote: String?
        if case .waiting(let line, .some, _) = status { statusNote = line } else { statusNote = nil }
        let lead = [note, statusNote].compactMap { $0 }.map { "\($0) " }.joined()
        let example = "\u{201C}two\u{201D}"
        switch status {
        case .working:
            return nil
        case .listening:
            return Hint(lead: "\(lead)Say a number, such as \(example).", shortcut: nil, tail: "")
        case .waiting:
            let tail = " and say \(example), or click a row."
            guard let shortcut else { return Hint(lead: "\(lead)Use your Voice Commands shortcut", shortcut: nil, tail: tail) }
            return Hint(lead: "\(lead)Press ", shortcut: shortcut, tail: tail)
        }
    }

    var announcement: String {
        let rows = rows.map { "\($0.number), \($0.name), \($0.detail)" }
        return hudAccessibilitySentences([title] + rows + [hint(.waiting(note: nil))?.text].compactMap { $0 })
    }
}

enum HUDHint: Equatable, Hashable {
    case corner(String)
    case detail(String)

    var cornerText: String? {
        if case .corner(let text) = self { return text }
        return nil
    }

    var detailText: String? {
        if case .detail(let text) = self { return text }
        return nil
    }
}

struct HUDHintLayout: Equatable {
    var shown: HUDHint?
    var reservedDetail: String?
}

enum HUDDrawerExit: Equatable {
    case cancelRecording
    case cancelAnswer
    case dismissChoice(Int)
    case closeHelp

    var title: String {
        switch self {
        case .cancelRecording: "Cancel recording"
        case .cancelAnswer, .dismissChoice: "Cancel"
        case .closeHelp: "Close"
        }
    }
}

enum VoiceCommandChoiceStatus: Equatable {
    case waiting(note: String?, heard: HeardExcerpt? = nil, action: HUDErrorAction? = nil)
    case listening(latchedTrigger: String?)
    case working(note: String? = nil)
}

enum HUDState: Equatable {
    case hidden
    case ready(mode: String)
    case recording(
        mode: String?, level: Float, latchedTrigger: String?, countdown: RecordingCountdown? = nil, agents: AgentRoster? = nil, speechBadge: String? = nil)
    case loadingModel(mode: String, line: String? = nil)
    case transcribing(mode: String, status: String? = nil, note: String? = nil)
    case cloudTranscribing(mode: String, status: String, offerBackup: Bool = false)
    case waitingForCheck(mode: String, stalled: Bool)
    case waitingForFront(mode: String, host: String, click: Bool = false)
    case rewriting(
        connection: String, mode: String, redacted: Bool, contextCategories: [String], offerLocalTranscript: Bool,
        answering: Bool = false)
    case localFallback(outcome: DictationOutcome, mode: String, reason: String? = nil, connectionId: String? = nil, speechNotice: String? = nil)
    case rewriteSkipped(outcome: DictationOutcome, mode: String, seconds: Double, speechNotice: String? = nil)
    case complete(
        outcome: DictationOutcome, mode: String, notice: String? = nil, spokenEdits: String? = nil)
    case commandDone(summary: String, detail: String = HUDState.commandDetail)
    case stoppedAtLimit(outcome: DictationOutcome, limit: String, rewriteSkipped: Bool, speechNotice: String? = nil)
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
        case .transcribing, .cloudTranscribing, .rewriting, .waitingForCheck(_, false), .waitingForFront:
            return .processing
        case .waitingForCheck(_, true):
            return .error
        case .complete(let outcome, _, _?, _) where outcome != .failed:
            return .warning
        case .complete, .commandDone:
            return .complete
        case .localFallback(.failed, _, _, _, _), .rewriteSkipped(.failed, _, _, _):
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
            return agents.targetName ?? AgentRecipient.nothingFocused
        case .recording(let mode, _, _, _, nil, _):
            return mode
        case .loadingModel(let mode, _):
            return mode
        case .transcribing(let mode, _, _), .cloudTranscribing(let mode, _, _), .waitingForCheck(let mode, _), .waitingForFront(let mode, _, _):
            return mode
        case .rewriting(_, let mode, _, _, _, _):
            return mode
        case .localFallback(let outcome, _, _, _, _), .rewriteSkipped(let outcome, _, _, _):
            switch outcome {
            case .inserted: return "Inserted without rewriting"
            case .copied: return "Copied without rewriting"
            case .noSpeech, .failed: return Self.completePrimary(outcome)
            }
        case .complete(let outcome, _, _, _):
            return Self.completePrimary(outcome)
        case .commandDone(let summary, _):
            return summary
        case .stoppedAtLimit(_, let limit, _, _):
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
        case .complete(.copied(.accessibilityDenied), _, _, _), .localFallback(.copied(.accessibilityDenied), _, _, _, _),
             .stoppedAtLimit(.copied(.accessibilityDenied), _, _, _), .rewriteSkipped(.copied(.accessibilityDenied), _, _, _):
            .openAccessibilitySettings
        case .localFallback(_, _, _?, let connectionId?, _): .openAIService(connectionId)
        default: nil
        }
    }

    var secondaryText: String? {
        switch self {
        case .localFallback(_, _, _, _, let speechNotice?), .rewriteSkipped(_, _, _, let speechNotice?),
             .stoppedAtLimit(_, _, _, let speechNotice?):
            return secondaryTextWithoutSpeechNotice.map { Self.joined($0, speechNotice) } ?? speechNotice
        default:
            return secondaryTextWithoutSpeechNotice
        }
    }

    private var secondaryTextWithoutSpeechNotice: String? {
        switch self {
        case .ready:
            return "Next dictation"
        case .recording(_, _, _, let countdown?, _, _):
            return "Stops in \(countdown.clockText)"
        case .recording(_, _, let latchedTrigger, nil, _, _):
            return latchedTrigger.map { "Listening — tap \($0) again to stop" } ?? "Listening"
        case .loadingModel(_, let line):
            return line ?? "Loading speech model…"
        case .transcribing(_, let status, let note):
            return status ?? note ?? "Transcribing"
        case .cloudTranscribing(_, let status, _):
            return status
        case .waitingForFront(_, let host, let click):
            return Self.waitingForFrontLine(host, click: click)
        case .waitingForCheck(_, false):
            return "Waiting for Check Audio to finish\u{2026}"
        case .waitingForCheck(_, true):
            return "Check Audio is taking longer than expected. Your recording is held until it ends; quitting \(Branding.appName) discards it."
        case .rewriting(let connection, _, _, _, _, let answering):
            return answering ? "Answering with \(connection)" : "Rewriting with \(connection)"
        case .localFallback(.copied(let copied), _, let reason?, _, _):
            return Self.joined(Self.copiedSecondary(copied), Self.rewriteFailureSummary(reason))
        case .rewriteSkipped(.copied(let copied), _, let seconds, _):
            return Self.joined(Self.copiedSecondary(copied), Self.skippedLine(seconds))
        case .rewriteSkipped(_, _, let seconds, _):
            return Self.skippedLine(seconds)
        case .complete(.copied(let copied), _, let notice, let edits):
            let line = notice.map { Self.joined(Self.copiedSecondary(copied), $0) } ?? Self.copiedSecondary(copied)
            return edits.map { Self.joined(line, Self.spokenEditsLine($0)) } ?? line
        case .localFallback(.copied(let reason), _, _, _, _), .stoppedAtLimit(.copied(let reason), _, _, _):
            return Self.copiedSecondary(reason)
        case .stoppedAtLimit(let outcome, _, let rewriteSkipped, _):
            guard outcome == .inserted else { return Self.completePrimary(outcome) }
            return rewriteSkipped
                ? "Inserted without rewriting — dictate again to continue"
                : "Inserted — dictate again to continue"
        case .complete(_, let mode, let notice, let edits):
            let line = notice ?? mode
            return edits.map { Self.joined(line, Self.spokenEditsLine($0)) } ?? line
        case .commandDone(_, let detail):
            return detail
        case .localFallback(_, _, let reason, _, _):
            return Self.rewriteFailureSummary(reason)
        case .choice(_, .waiting(let note, let heard, _), _):
            return heard?.text ?? note
        case .choice(_, .listening(let latchedTrigger), _):
            return latchedTrigger.map { "Listening \u{2014} tap \($0) again to stop" } ?? "Listening"
        case .choice(_, .working(let note), _):
            return note ?? "Transcribing"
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

    var dataBoundaryBadges: [String] {
        if case .recording(_, _, _, _, _, let speechBadge?) = self { return [speechBadge] }
        guard case .rewriting(_, _, let redacted, let contextCategories, _, let answering) = self else { return [] }
        return DataBoundary(answering: answering, redacted: redacted, contextCategories: contextCategories).badges
    }

    var offersDiscard: Bool {
        if case .waitingForCheck = self { return true }
        return false
    }

    var escapeAction: String? {
        if spokenHelp != nil { return "Close" }
        if offersDiscard { return "Discard" }
        if holdsKeyFocus || isWaitingForChoice { return "Cancel" }
        return nil
    }

    var escapeRecovery: String? {
        guard let action = escapeAction else { return nil }
        if holdsKeyFocus { return "Click the HUD, then press Esc to \(action.lowercased())." }
        if offersDiscard { return "Click Discard Dictation to discard this recording." }
        if spokenHelp != nil { return "Click Close to close this help." }
        if isWaitingForChoice { return "Click Cancel to dismiss this choice." }
        return nil
    }

    var offersPasteLast: Bool {
        switch self {
        case .complete(.copied(let reason), _, _, _), .localFallback(.copied(let reason), _, _, _, _),
             .stoppedAtLimit(.copied(let reason), _, _, _), .rewriteSkipped(.copied(let reason), _, _, _):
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

    var offersBackupTranscription: Bool {
        if case .cloudTranscribing(_, _, let offer) = self { return offer }
        return false
    }

    var contentHeight: CGFloat {
        let base: CGFloat
        if offersLocalTranscript || offersBackupTranscription || offersPasteLast || offersDiscard || errorAction != nil {
            base = dataBoundaryBadges.isEmpty ? 92 : 104
        } else {
            base = dataBoundaryBadges.isEmpty ? 64 : 78
        }
        return base + fallbackReasonHeight
    }

    var fallbackReasonHeight: CGFloat {
        guard hasLongSecondary, let secondaryText else { return 0 }
        let lines = (Double(secondaryText.count) / 34).rounded(.up)
        return CGFloat(max(0, lines - 1)) * 16
    }

    func noting(_ line: String) -> HUDState? {
        switch self {
        case .complete(let outcome, let mode, let notice, let edits):
            return .complete(
                outcome: outcome, mode: mode, notice: notice.map { Self.joined($0, line) } ?? line, spokenEdits: edits)
        case .error(let message, let action, let heard, let pastesLast):
            return .error(message: Self.joined(message, line), action: action, heard: heard, pastesLast: pastesLast)
        default:
            return nil
        }
    }

    func notingSpeech(_ line: String) -> HUDState? {
        switch self {
        case .localFallback(let outcome, let mode, let reason, let connectionId, _):
            return .localFallback(outcome: outcome, mode: mode, reason: reason, connectionId: connectionId, speechNotice: line)
        case .rewriteSkipped(let outcome, let mode, let seconds, _):
            return .rewriteSkipped(outcome: outcome, mode: mode, seconds: seconds, speechNotice: line)
        case .stoppedAtLimit(let outcome, let limit, let skipped, _):
            return .stoppedAtLimit(outcome: outcome, limit: limit, rewriteSkipped: skipped, speechNotice: line)
        case .commandDone(let summary, let detail):
            return .commandDone(summary: summary, detail: Self.joined(detail, line))
        case .advisory(let message):
            return .advisory(message: Self.joined(message, line))
        case .help(let help):
            return .help(help.withFootnote(help.footnote.map { Self.joined($0, line) } ?? line))
        case .choice(let prompt, .waiting(let note, let heard, let action), let level):
            return .choice(prompt, status: .waiting(note: note.map { Self.joined($0, line) } ?? line, heard: heard, action: action), level: level)
        default:
            return noting(line)
        }
    }

    var hidesAfterSeconds: Double {
        if errorAction != nil || offersPasteLast { return 8 }
        if hasLongSecondary { return 5 }
        if case .stoppedAtLimit = self { return 5 }
        return 2
    }

    private var hasLongSecondary: Bool {
        switch self {
        case .localFallback(_, _, _, _, _?), .stoppedAtLimit(_, _, _, _?),
             .localFallback(_, _, _?, _, _), .complete(_, _, _?, _), .complete(_, _, _, _?), .rewriteSkipped, .waitingForCheck: true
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
            return (["Recording stops in \(countdown.secondsLeft) seconds"] + dataBoundaryBadges).joined(separator: ". ")
        case .recording(_, _, _, nil, let agents?, _):
            let sessions = agents.rows.count == 1 ? "1 session" : "\(agents.rows.count) sessions"
            let to = agents.targetName.map { "Recording to \($0)" } ?? "Recording. \(AgentRecipient.nothingFocused)"
            return ([to, sessions] + dataBoundaryBadges).joined(separator: ". ")
        case .recording:
            return (["Recording"] + dataBoundaryBadges).joined(separator: ". ")
        case .loadingModel(_, let line):
            return line ?? "Loading speech model"
        case .transcribing(_, let status, let note):
            return status ?? note ?? "Transcribing"
        case .cloudTranscribing(_, let status, _):
            return status
        case .waitingForFront(_, let host, let click):
            return Self.waitingForFrontLine(host, click: click)
        case .rewriting(let connection, _, _, _, _, let answering):
            return answering ? "Answering with \(connection)" : "Rewriting with \(connection)"
        case .localFallback, .rewriteSkipped, .complete, .commandDone, .stoppedAtLimit, .error, .advisory, .waitingForCheck:
            return [primaryText, secondaryText].compactMap { $0 }.joined(separator: ". ")
        case .choice(let prompt, _, _):
            return prompt.announcement
        case .help(let help):
            return [help.title, Self.helpHeading, help.status, help.footnote].compactMap { $0?.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.joined(separator: ". ")
        }
    }

    // A retained list is announced once; later edges announce only what changed about it.
    func voiceOverAnnouncement(after previous: HUDState) -> String? {
        if case .recording(_, _, _, let countdown, let agents, let badge) = self,
           case .recording(_, _, _, let shown, let before, let oldBadge) = previous {
            if badge != oldBadge { return badge }
            if shown == nil && countdown != nil { return voiceOverAnnouncement }
            guard let name = agents?.targetName, name != before?.targetName else { return nil }
            return "Recording to \(name)"
        }
        guard case .choice(let prompt, let status, _) = self,
              case .choice(let shown, _, _) = previous, shown.id == prompt.id else { return voiceOverAnnouncement }
        switch status {
        case .waiting(let note, let heard, _): return heard?.text ?? note
        case .listening: return "Recording"
        case .working(let note): return note ?? "Transcribing"
        }
    }

    var isPassive: Bool {
        switch self {
        case .recording, .loadingModel, .transcribing, .cloudTranscribing, .rewriting, .choice, .waitingForCheck, .waitingForFront: false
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

    static var titleFont: NSFont { NSFont.systemFont(ofSize: 15, weight: .semibold) }
    static var statusFont: NSFont { NSFont.systemFont(ofSize: 13) }
    static let cardHorizontalPadding: CGFloat = 14
    static let indicatorWidth: CGFloat = 30
    static let headerSpacing: CGFloat = 10
    var headerTextWidth: CGFloat { panelWidth - 2 * Self.cardHorizontalPadding - Self.indicatorWidth - Self.headerSpacing }
    static let hostIconSize: CGFloat = 10
    static let headerLineSpacing: CGFloat = 2

    var drawerExit: HUDDrawerExit? {
        switch self {
        case .recording(_, _, _, _, _?, _): .cancelRecording
        case .choice(let prompt, .waiting, _): .dismissChoice(prompt.id)
        case .choice(_, .listening, _): .cancelRecording
        case .choice(_, .working, _): .cancelAnswer
        case .help: .closeHelp
        default: nil
        }
    }

    @MainActor var listHeaderSlot: CGFloat {
        listHeaderSlot(hints: HUDHintLayout())
    }

    @MainActor func listHeaderSlot(hints: HUDHintLayout) -> CGFloat {
        guard hasList else { return Self.listHeaderHeight }
        let text = HUDHeaderText(primary: primaryText ?? "", secondary: secondaryText, heardExcerpt: secondaryIsHeardExcerpt,
                                 hint: hints.shown,
                                 reservedDetail: hints.reservedDetail)
        return max(Self.listHeaderHeight, HUDHeaderText.height(of: text, width: headerTextWidth))
    }

    static let plateVerticalPadding: CGFloat = 10

    @MainActor var plateHeight: CGFloat { plateHeight(hints: HUDHintLayout()) }

    @MainActor func plateHeight(hints: HUDHintLayout) -> CGFloat {
        listHeaderSlot(hints: hints) + 2 * Self.plateVerticalPadding
    }

    var agentRosterHint: String? {
        guard let agents = agentRoster else { return nil }
        guard agents.rows.contains(where: { $0.state != AgentRoster.ended }) else { return "No agent sessions are running." }
        let available = agents.rows.filter(\.available)
        guard let first = available.first else { return "Connect a conversation in Agent settings." }
        let namesOff = "Names are off until they can be loaded"
        let example = agents.namesAvailable ? Self.addressExample : Self.rowExample
        guard let target = agents.rows.first(where: { $0.target && $0.available }) else {
            guard agents.namesAvailable else { return "\(namesOff). Start with \(Self.rowExample(first))." }
            let examples = example(first) == Self.rowExample(first)
                ? example(first) : "\(example(first)) or \(Self.rowExample(first))"
            return "Start with \(examples)."
        }
        guard let other = available.filter({ !$0.target }).min(by: {
            abs($0.number - target.number) < abs($1.number - target.number)
        }) else {
            return agents.namesAvailable ? nil : "\(namesOff)."
        }
        let speak = "Speak to \(target.name.count > Self.addressableLength ? "this conversation" : target.name), or say \(example(other))."
        return agents.namesAvailable ? speak : "\(namesOff). \(speak)"
    }

    private static let addressableLength = 24

    private static func rowExample(_ row: AgentRoster.Row) -> String {
        "\u{201C}tell conversation \(row.number) \u{2026}\u{201D}"
    }

    private static func addressExample(_ row: AgentRoster.Row) -> String {
        row.name.count > addressableLength ? rowExample(row) : "\u{201C}tell \(row.name) \u{2026}\u{201D}"
    }

    static let listHeaderHeight: CGFloat = 44

    var hasList: Bool {
        if case .choice = self { return true }
        return spokenHelp != nil || agentRoster != nil
    }

    static let listWidth = HUDDrawerGeometry.contentWidth(panel: 280)

    static func helpDetail(_ row: SpokenHelp.Row) -> String {
        [row.effect, row.note].compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    static func listHeight(content: CGFloat, screenHeight: CGFloat) -> CGFloat? {
        let cap = HUDAnchor.listCap(screenHeight: screenHeight)
        return content > cap ? cap : nil
    }

    static func helpListHeight(_ help: SpokenHelp, screenHeight: CGFloat) -> CGFloat? {
        listHeight(content: helpContentHeight(help), screenHeight: screenHeight)
    }

    static func helpRow(_ row: SpokenHelp.Row) -> HUDListRowContent {
        HUDListRowContent(name: row.said, detail: helpDetail(row))
    }

    static func helpDetailBelow(_ help: SpokenHelp) -> Bool {
        HUDListRowMetrics.detailBelow(help.groups.flatMap(\.rows).map(helpRow), width: listWidth)
    }

    static func helpContentHeight(_ help: SpokenHelp) -> CGFloat {
        let below = helpDetailBelow(help)
        let heights = help.groups.enumerated().flatMap { index, group in
            [(index == 0 ? 0 : HUDListRowMetrics.headingGap) + HUDListRowMetrics.headingHeight(group.heading, width: listWidth)]
                + group.rows.map { HUDListRowMetrics.height(helpRow($0), detailBelow: below, width: listWidth) }
        }
        return heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * HUDListRowMetrics.spacing
    }

    static func choiceRow(_ row: VoiceCommandChoiceRow) -> HUDListRowContent {
        HUDListRowContent(number: row.number, name: row.name, detail: row.detail.isEmpty ? nil : row.detail)
    }

    static func choiceDetailBelow(_ prompt: VoiceCommandChoicePrompt) -> Bool {
        HUDListRowMetrics.detailBelow(prompt.rows.map(choiceRow), width: listWidth)
    }

    static func choiceListHeight(_ prompt: VoiceCommandChoicePrompt, screenHeight: CGFloat) -> CGFloat? {
        listHeight(content: HUDListRowMetrics.listHeight(prompt.rows.map(choiceRow), width: listWidth), screenHeight: screenHeight)
    }

    static func agentRowsShown(screenHeight: CGFloat) -> Int {
        max(1, min(5, Int(HUDAnchor.listCap(screenHeight: screenHeight) / HUDListRowMetrics.step)))
    }

    static func agentListHeight(rows: Int, screenHeight: CGFloat) -> CGFloat? {
        let visible = agentRowsShown(screenHeight: screenHeight)
        guard rows > visible else { return nil }
        return CGFloat(visible) * HUDListRowMetrics.step
    }

    static func spoken(_ row: AgentRoster.Row) -> String {
        [String(row.number), row.name, row.mark?.agentName, row.detail, row.state, row.target ? "in front" : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var panelWidth: CGFloat {
        if offersPasteLast && errorAction != nil { return 380 }
        return 280
    }

    // Arming has no HUD or Escape claim; its trigger cancels it. These visible states may hold focus
    // even with a global Escape claim, so ordinary takes keep their existing keyboard routing.
    var holdsKeyFocus: Bool {
        switch self {
        case .transcribing(_, _?, _): return false
        case .recording, .loadingModel, .transcribing, .cloudTranscribing, .rewriting, .waitingForFront: return true
        case .choice(_, .listening, _), .choice(_, .working, _): return true
        default: return false
        }
    }

    private static func spokenEditsLine(_ edits: String) -> String {
        "Spoken edits: " + edits
    }

    static func waitingForFrontLine(_ host: String, click: Bool) -> String {
        click ? "Click in \(host)\u{2019}s message box to send\u{2026}" : "Waiting for \(host) to show its conversation\u{2026}"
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
    func render(_ state: HUDState, hint: HUDHint?)
    func relinquishKeyFocus()
    func setKeyFocusFree(_ free: Bool)
    func refreshHints()
}

extension HUDPresenting {
    func render(_ state: HUDState, hint: HUDHint?) { render(state) }
    func relinquishKeyFocus() {}
    func setKeyFocusFree(_ free: Bool) {}
    func refreshHints() {}
}

extension HUDState {
    static let commandDetail = "Voice command"
    static let commandStillRunningDetail = "Started, still running"
    static var settingsReplaced: String {
        "settings.toml was changed outside \(Branding.appName), so its contents replaced Settings changes that hadn\u{2019}t been saved. Check Settings and make them again."
    }
}

func hudAccessibilitySentences(_ parts: [String]) -> String {
    parts.reduce("") { text, part in
        guard let last = text.last else { return part }
        return text + (".!?…".contains(last) ? " " : ". ") + part
    }
}
