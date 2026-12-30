import Foundation
import KeyScribeKit

@MainActor
final class AgentOutput {
    private struct AwaitedReceipt {
        var entry: (id: String, at: Date)?
        var early: [AgentReceipt] = []
        var delivery: HistoryEntry.Fact?
    }

    private let hud: HUDChannel
    private let reporter: TakeReporter
    var keepsHistory: @MainActor () -> Bool = { false }
    var noticesBlocked: @MainActor () -> Bool = { false }
    var hide: @MainActor (Double) -> Void = { _ in }
    var rememberWords: @MainActor (String) -> Void = { _ in }
    private var pendingNotices: [(receipt: AgentReceipt, words: String?)] = []
    private var awaited: [String: AwaitedReceipt] = [:]
    private var recordedTakes: [(request: String, id: String, at: Date)] = []
    private var sentWords: [(request: String, words: String, take: UUID?)] = []
    private var usage: UsageChannel?
    private static let rememberedTakes = 64
    private var noticeTask: Task<Void, Never>?
    var noticeDelayOverride: Duration?

    static let deferredNoticeDelay: Duration = .milliseconds(2500)
    static let noticeRecheck: Duration = .milliseconds(500)
    private static let noticeSeconds: Double = 4

    init(hud: HUDChannel, reporter: TakeReporter) {
        self.hud = hud
        self.reporter = reporter
    }

    func forgetReceipts() {
        awaited = [:]
        sentWords = []
    }

    func attach(usage channel: UsageChannel?) { usage = channel }

    func deliver(
        _ text: String, to id: String, via agents: AgentHub, images: [String] = [], inFront: Bool = false, since: Int? = nil,
        take: UUID? = nil
    ) async -> (request: String, receipt: AgentReceipt) {
        let request = UUID().uuidString
        awaited[request] = AwaitedReceipt()
        rememberSentWords(text, request: request, take: take)
        let receipt = await agents.deliver(text, to: id, request: request, images: images, inFront: inFront, since: since)
        if !Self.mayStillSettle(receipt) { forgetWords(request) }
        return (request, receipt)
    }

    func rememberSentWords(_ words: String, request: String, take: UUID?) {
        sentWords.append((request, words, take))
        if sentWords.count > Self.rememberedTakes { sentWords.removeFirst(sentWords.count - Self.rememberedTakes) }
    }

    private func forgetWords(_ request: String) {
        sentWords.removeAll { $0.request == request }
    }

    func noteRecorded(_ entry: HistoryEntry, request: String) {
        guard let id = entry.id else { return }
        awaited[request]?.entry = (id, entry.timestamp)
        recordedTakes.append((request, id, entry.timestamp))
        if recordedTakes.count > Self.rememberedTakes { recordedTakes.removeFirst(recordedTakes.count - Self.rememberedTakes) }
    }

    func recordSpokenReply(
        _ heard: SpokenResultOutput.Heard, at now: Date = Date(), alone: () -> (mode: String, retentionDays: Int?)?,
        then saved: @escaping @MainActor (_ entry: String?) -> Void = { _ in }
    ) {
        guard keepsHistory(), reporter.keepsHistory else { return saved(nil) }
        var answered = HistoryEntry.SpokenReply(
            at: now, conversation: heard.name, text: heard.text, connection: heard.connection, voice: heard.reader?.rawValue,
            reason: heard.reason, returned: heard.returned, failure: heard.failure)
        answered.answers = HistoryEntry.SpokenReply.answers(heard.cause)
        let reply = answered
        if let origin = heard.origin {
            guard let take = recordedTakes.last(where: { $0.request == origin }) else { return saved(nil) }
            reporter.update(id: take.id, near: take.at, { current in
                var next = current
                next.spokenReply = reply
                return next
            }, then: { saved($0 ? take.id : nil) })
            return
        }
        guard let alone = alone() else { return saved(nil) }
        let id = UUID().uuidString
        reporter.append(
            AgentHistoryFacts.spokenReplyEntry(id: id, mode: alone.mode, reply: reply),
            retentionDays: alone.retentionDays, then: { saved($0 ? id : nil) })
    }

    func recordUnreadReply(_ unread: SpokenResultOutput.Unread, origin: String, at now: Date = Date()) {
        guard keepsHistory(), reporter.keepsHistory, let take = recordedTakes.last(where: { $0.request == origin }) else { return }
        reporter.update(id: take.id, near: take.at, { Self.adding(step: unread.line, at: now, to: $0) }, then: { _ in })
    }

    nonisolated private static func adding(step text: String, at now: Date, to current: HistoryEntry) -> HistoryEntry {
        var next = current
        next.steps = (current.steps ?? [.init(at: current.timestamp, text: current.summary ?? "")]) + [.init(at: now, text: text)]
        return next
    }

    func recordDelivery(_ fact: HistoryEntry.Fact, request: String) {
        guard let tracked = awaited[request] else { return }
        guard let entry = tracked.entry else {
            awaited[request]?.delivery = fact
            return
        }
        guard keepsHistory(), reporter.keepsHistory else { return }
        reporter.update(id: entry.id, near: entry.at, { AgentHistoryFacts.replacing(fact, in: $0) }, then: { _ in })
    }

    func replayEarlyReceipts(request: String, receipt: AgentReceipt, mayStillChange: Bool = false) {
        if let fact = awaited[request]?.delivery, awaited[request]?.entry != nil {
            awaited[request]?.delivery = nil
            recordDelivery(fact, request: request)
        }
        guard let tracked = awaited[request], tracked.entry != nil,
              !tracked.early.isEmpty || mayStillChange || Self.mayStillSettle(receipt) else { return stopAwaiting(request) }
        awaited[request]?.early = []
        for receipt in tracked.early { recordLateReceipt(receipt, request: request) }
    }

    func showNotice(_ receipt: AgentReceipt, request: String? = nil) {
        let offersPaste = Self.offersPaste(receipt)
        let sent = usage != nil || offersPaste ? request.flatMap { asked in sentWords.last { $0.request == asked } } : nil
        if let usage, let take = sent?.take {
            usage.send(.agentDelivery(take: take, UsageAgentDelivery(receipt)))
        }
        let words = offersPaste ? sent?.words : nil
        if let request, !Self.mayStillSettle(receipt) { forgetWords(request) }
        if let request { recordLateReceipt(receipt, request: request) }
        pendingNotices.append((receipt, words))
        flushNotices(afterWaiting: false)
    }

    func forgetReceipt(request: String) {
        stopAwaiting(request)
        forgetWords(request)
    }

    private func stopAwaiting(_ request: String) {
        awaited[request] = nil
    }

    private func recordLateReceipt(_ receipt: AgentReceipt, request: String) {
        guard let tracked = awaited[request] else { return }
        guard let entry = tracked.entry else {
            awaited[request]?.early.append(receipt)
            return
        }
        guard keepsHistory(), reporter.keepsHistory,
              let summary = Self.receiptSummary(receipt) else { return stopAwaiting(request) }
        let failed = Self.dictationOutcome(receipt) == .failed
        if !Self.mayStillSettle(receipt) { stopAwaiting(request) }
        let now = Date()
        reporter.update(id: entry.id, near: entry.at, { current in
            var next = Self.adding(step: summary, at: now, to: current)
            next.summary = summary
            next.outcome = failed ? .failed : current.keptLocalText ? .localFallback : .inserted
            next.failureReason = failed ? summary : nil
            return next
        }, then: { [weak self] changed in
            if !changed { self?.stopAwaiting(request) }
        })
    }

    private func flushNotices(afterWaiting waited: Bool) {
        guard !pendingNotices.isEmpty, noticeTask == nil else { return }
        if noticesBlocked() || waited {
            let blocked = noticesBlocked()
            noticeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: self?.noticeDelayOverride ?? (blocked ? Self.noticeRecheck : Self.deferredNoticeDelay))
                guard let self else { return }
                self.noticeTask = nil
                if blocked || self.noticesBlocked() {
                    self.flushNotices(afterWaiting: true)
                } else {
                    self.presentNotices()
                }
            }
            return
        }
        presentNotices()
    }

    private func presentNotices() {
        let attention = pendingNotices.filter { Self.needsAttention($0.receipt) }
        guard let notice = attention.first ?? pendingNotices.last else { return }
        pendingNotices = Array(attention.dropFirst())
        if let words = notice.words { rememberWords(words) }
        hud.present(Self.receiptState(notice.receipt, mode: "Agent", heard: "", pastesLast: notice.words != nil))
        hide(Self.noticeSeconds)
        guard !pendingNotices.isEmpty else { return }
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.noticeDelayOverride ?? .seconds(Self.noticeSeconds))
            self?.noticeTask = nil
            self?.flushNotices(afterWaiting: false)
        }
    }

    private static func needsAttention(_ receipt: AgentReceipt) -> Bool {
        switch receipt {
        case .notSent, .kept, .uncertain: true
        case .sent, .sentWithDraft, .queued, .waiting: false
        }
    }

    static func spokenRefusal(_ receipt: AgentReceipt) -> String? {
        switch receipt {
        case .sent, .sentWithDraft, .queued, .uncertain, .waiting: return nil
        case .kept(let handle, let reason):
            switch reason {
            case .composing: return "\(handle) didn\u{2019}t take that: its prompt box has text"
            case .typedSince: return "\(handle) didn\u{2019}t take that: you sent it a message since"
            case .interrupted: return "\(handle) didn\u{2019}t take that: its last turn was stopped"
            case .dialog: return "\(handle) didn\u{2019}t take that: it has a dialog open"
            case .connectionGap: return "\(handle) didn\u{2019}t take that: it lost its connection"
            case .inPromptBox: return "\(handle) has your message in its prompt box. Press Return there to send it."
            case .declined(let host, let said, _): return "\(host) didn\u{2019}t start it: \(said)"
            }
        case .notSent(_, .cancelled): return nil
        case .notSent(let handle, let reason):
            let it = handle == nil ? "the conversation" : "it"
            let why = switch reason {
            case .conversationEnded: "\(it) has ended"
            case .connectorNotRunning: "\(it) isn\u{2019}t connected"
            case .conversationChanged: "\(it) switched conversations"
            case .stopped: "after a stopped turn \(it) takes only typed messages"
            case .cancelled: "\(it) was cancelled"
            case .expired: "\(it) timed out"
            case .refused: "\(it) wouldn\u{2019}t accept it"
            case .hostRefused(let why): why.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            case .disconnected: "\(it)\u{2019}s disconnected"
            case .hostTakesNoMessages(let host): "\(host) doesn\u{2019}t take messages from \(Branding.appName)"
            case .newConversationNotInFront(let host): "\(host)\u{2019}s page for a new conversation is no longer in front"
            case .couldNotStart(let host): "\(host) couldn\u{2019}t start a new conversation from that page"
            case .tooLarge(let bytes): "the message is \(Self.kilobytes(bytes)), over the \(Self.kilobytes(AgentHub.messageLimit)) limit"
            case .connectionDropped: "the connection dropped while sending"
            }
            return handle.map { "\($0) didn\u{2019}t take that: \(why)" } ?? "Your message wasn\u{2019}t sent: \(why)"
        }
    }

    static func dictationOutcome(_ receipt: AgentReceipt) -> DictationOutcome {
        switch receipt {
        case .sent, .sentWithDraft, .queued, .kept, .waiting: .inserted
        case .notSent, .uncertain: .failed
        }
    }

    private static func mayStillSettle(_ receipt: AgentReceipt) -> Bool {
        switch receipt {
        case .queued, .uncertain, .waiting: true
        case .sent, .sentWithDraft, .kept, .notSent: false
        }
    }

    static func either(_ items: [String], joining word: String = "or") -> String {
        guard let last = items.last, items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " \(word) " + last
    }

    enum Retry {
        case tell, ask, open

        func phrase(_ name: String) -> String {
            switch self {
            case .tell: "tell \(name), \u{2026}"
            case .ask: "ask \(name), \u{2026}"
            case .open: "open \(name)"
            }
        }

        static func matching(_ text: String, _ address: AgentAddress) -> Retry {
            if case .open = address { return .open }
            return AgentAddress.asks(text) ? .ask : .tell
        }
    }

    static func openAskLine(_ reason: AgentRecipient.AskReason, retry: Retry? = nil, names: [String: String] = [:], opens: Bool = true) -> String {
        let advice = [askAdvice(reason, opens: opens), retryHint(reason, retry: retry, names: names)].compactMap { $0 }
        guard !advice.isEmpty else {
            let problem = askProblem(reason)
            return problem.prefix(1).uppercased() + problem.dropFirst()
        }
        return ([sentence(askProblem(reason))] + advice).joined(separator: " ")
    }

    static func askLine(_ reason: AgentRecipient.AskReason, retry: Retry? = nil, names: [String: String] = [:], opens: Bool = true) -> String {
        let advice = [askAdvice(reason, opens: opens), retryHint(reason, retry: retry, names: names)].compactMap { $0 }
        return ([sentence(askProblem(reason)), nothingSent] + advice).joined(separator: " ")
    }

    private static func sentence(_ text: String) -> String {
        finished(text.prefix(1).uppercased() + text.dropFirst())
    }

    private static func finished(_ text: String) -> String {
        text.hasSuffix("?") || text.hasSuffix(".") ? text : text + "."
    }

    private static func askAdvice(_ reason: AgentRecipient.AskReason, opens: Bool) -> String? {
        switch reason {
        case .noBreak(let name): "Say \u{201C}tell \(name),\u{201D} with a pause, or \u{201C}tell \(name) to \u{2026}\u{201D}."
        case .nothingFocused: AgentRecipient.nothingFocusedAdvice
        case .nameOnly(let name) where !opens: "Say your instruction after \u{201C}\(name)\u{201D}."
        case .nameOnly(let name): "Say your instruction after \u{201C}\(name)\u{201D}, or \u{201C}open \(name)\u{201D} to bring it forward."
        case .sharedName(_, _, let surface?): "Name the panes in \(surface) to tell them apart."
        default: nil
        }
    }

    static let nothingSent = "Nothing sent."
    static let nothingRenamed = "Nothing was renamed."

    static func notReadyLine(_ notReady: AgentHub.HostCopyNotReady, outcome: String = nothingSent) -> String {
        switch notReady {
        case .unavailable(let reason):
            "\(reason) \(outcome)"
        case .missing(let name):
            "\(name) doesn\u{2019}t have the \(Branding.appName) plugin. \(outcome) Agent settings shows how to install it."
        case .notConnected(let name):
            "\(name) isn\u{2019}t connected. \(outcome) Agent settings shows its status."
        case .notSetUp(let name):
            "\(name)\u{2019}s data folder isn\u{2019}t set up yet. \(outcome) Reopen \(name) to set it up."
        case .windowUnknown(let name):
            "\(Branding.appName) can\u{2019}t read which \(name) window is in front. \(outcome) Click in \(name)\u{2019}s window, then try again."
        case .needsAccessibility(let name):
            "Accessibility is off \u{2014} \(Branding.appName) can\u{2019}t read which \(name) window is in front. \(outcome)"
        case .nothingShown(let name):
            "\(name) hasn\u{2019}t shown \(Branding.appName) a conversation. \(outcome) Open or click in one in \(name), then try again."
        case .pageSilent(let name):
            "\(name)\u{2019}s page isn\u{2019}t reporting to \(Branding.appName). \(outcome) Reload the page; if that doesn\u{2019}t help, \(name)\u{2019}s status line names the extension problem."
        case .pageUnfocused(let name, _):
            "\(name)\u{2019}s page isn\u{2019}t focused. \(outcome) Click in its message box, or say the conversation\u{2019}s name."
        case .notListed(let name):
            "\(name)\u{2019}s conversation in front isn\u{2019}t in its list yet. \(outcome) Try again in a moment."
        case .notAnswering(let name):
            "\(name) isn\u{2019}t answering. \(outcome)"
        case .cameBackUnconfirmed(let name):
            "\(name) restarted while you spoke, and \(Branding.appName) couldn\u{2019}t confirm the conversation in front. \(outcome)"
        case .cannotStart(let name):
            "\(name)\u{2019}s plugin can\u{2019}t start conversations. \(outcome) Agent settings can update it."
        }
    }
    static let keptHint = "Your words are kept for Paste last dictation."

    static func kept(_ line: String, body: String) -> String {
        body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? line : withHint(line, keptHint)
    }
    static let cancelledLine = "Cancelled. Nothing sent."

    static func withHint(_ line: String, _ hint: String) -> String {
        hint.isEmpty ? line : line + (line.hasSuffix(".") ? " " : ". ") + hint
    }

    private static func retryHint(_ reason: AgentRecipient.AskReason, retry: Retry?, names: [String: String]) -> String? {
        guard let retry else { return nil }
        let name: String? = switch reason {
        case .unknownName(let spoken): AgentAddress.resembling(spoken, among: Array(names.keys))
        case .shownOn(_, let name, _): names[name] == nil ? nil : name
        default: nil
        }
        return name.map { "Try \u{201C}\(retry.phrase($0))\u{201D}" }
    }

    private static func askProblem(_ reason: AgentRecipient.AskReason) -> String {
        switch reason {
        case .nothingFocused: AgentRecipient.nothingFocused
        case .noSuchRow(let row): "there is no conversation \(row)"
        case .nameOnly(let name): "only a name was heard: \u{201C}\(name)\u{201D}"
        case .unknownName(let name): "no conversation named \u{201C}\(name)\u{201D}"
        case .shownOn(let word, let name, let seenAs): "\u{201C}\(word)\u{201D} is the \(seenAs) of \u{201C}\(name)\u{201D}"
        case .soundsLike(let spoken, let name): "\u{201C}\(spoken)\u{201D} sounded like \u{201C}\(name)\u{201D}"
        case .noBreak(let name): "did you mean \u{201C}\(name)\u{201D}?"
        case .ambiguousName(let name, let matches):
            "\u{201C}\(name)\u{201D} could be \(Self.either(matches.map { "\u{201C}\($0)\u{201D}" }))"
        case .sharedName(let name, let matches, _):
            "\u{201C}\(name)\u{201D} could be \(Self.either(matches.map { "\u{201C}\($0)\u{201D}" }))"
        }
    }

    struct ClipboardNote: Equatable {
        var images = 0
        var files = 0
        var attached = false
        var missed = false

        static let missedLine = "the clipboard had nothing to insert, so \u{201C}insert clipboard contents\u{201D} went as words"

        var suffix: String {
            guard images + files > 0 else { return "" }
            if attached && files == 0 { return " with \(Self.count(images, "image"))" }
            let items = [images > 0 ? Self.count(images, "image") : nil, files > 0 ? Self.count(files, "file") : nil].compactMap { $0 }
            return " with the path\(images + files == 1 ? "" : "s") to \(items.joined(separator: " and "))"
        }

        private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
    }

    private static func kilobytes(_ bytes: Int) -> String { "\((bytes + 1023) / 1024) KB" }

    static func offersPaste(_ receipt: AgentReceipt) -> Bool {
        if case .notSent = receipt { return true }
        return false
    }

    static func receiptSummary(_ receipt: AgentReceipt, clipboard: ClipboardNote = ClipboardNote()) -> String? {
        switch receipt {
        case .sent(let handle) where !clipboard.missed: "Sent to \(handle)\(clipboard.suffix)"
        case .sentWithDraft(let handle) where !clipboard.missed: "Sent to \(handle) with the text in its prompt box\(clipboard.suffix)"
        case .queued(let handle, _): "Queued for \(handle)\(clipboard.suffix)"
        default: receiptState(receipt, mode: "", heard: "", clipboard: clipboard).primaryText
        }
    }

    static func receiptState(
        _ receipt: AgentReceipt, mode: String, heard: String, settingsMode: String? = nil, conversation: String? = nil, clipboard: ClipboardNote = ClipboardNote(),
        pastesLast: Bool? = nil, opens: Bool = true
    ) -> HUDState {
        switch receipt {
        case .sent(let handle):
            if clipboard.missed { return .advisory(message: "Sent to \(handle), but \(ClipboardNote.missedLine)") }
            return .commandDone(summary: handle, detail: "Sent\(clipboard.suffix)")
        case .sentWithDraft(let handle):
            if clipboard.missed { return .advisory(message: "Sent to \(handle) with the text in its prompt box, but \(ClipboardNote.missedLine)") }
            return .commandDone(summary: handle, detail: "Sent with the text in its prompt box\(clipboard.suffix)")
        case .queued(let handle, let reason):
            let respond = opens ? " Say \u{201C}open \(handle)\u{201D} to respond; this message stays queued" : " Respond there; this message stays queued"
            let detail = switch reason {
            case .working: "Sends when it finishes"
            case .approval: "Waiting for approval." + respond
            case .question: "Waiting for an answer." + respond
            case .userDialog: "Dialog open." + respond
            }
            let missed = clipboard.missed ? ". T" + ClipboardNote.missedLine.dropFirst() : ""
            return .commandDone(summary: handle, detail: "Queued\(clipboard.suffix). " + detail + missed)
        case .kept(let handle, let reason):
            let why = switch reason {
            case .typedSince: "you sent it a message since"
            case .composing: "its prompt box already has text. Send or clear that text there, then say this again"
            case .interrupted: "its last turn was stopped"
            case .dialog: "it has a dialog open"
            case .connectionGap: "it lost its connection to \(Branding.appName) while this waited"
            case .inPromptBox(.afterStop): "its last turn was interrupted, so the message is waiting in its prompt box. Press Return there to send it"
            case .inPromptBox(.awaitingReturn): "the message is in its prompt box. Review it there and press Return to send it"
            case .inPromptBox(.besideText), .inPromptBox(.joinedDraft), .inPromptBox(.joinedDraftMidTurn):
                "the message was added to its prompt box after text already there. Review it there and press Return to send it"
            case .declined(let host, let said, let besideText):
                "\(host) said \u{201C}\(said)\u{201D} Your words are in its prompt box" + (besideText ? ", after the text already there" : "")
            }
            return .advisory(message: "Not sent to \(handle): \(why)")
        case .notSent(let handle, let reason):
            let name = handle ?? "That conversation"
            let message = switch reason {
            case .conversationEnded: "That conversation has ended. \(nothingSent)"
            case .connectorNotRunning(let fix): "\(name) isn\u{2019}t connected to \(Branding.appName). \(nothingSent)" + (fix.map { " " + $0 } ?? "")
            case .conversationChanged: "\(name) switched to another conversation. \(nothingSent)"
            case .stopped: "\(name)\u{2019}s last turn was interrupted, so it takes only a message you type. \(nothingSent) Type one there, then dictate again."
            case .cancelled: cancelledLine
            case .expired: "\(name) didn\u{2019}t take it in time. \(nothingSent)"
            case .refused: "\(name) refused the message. \(nothingSent)"
            case .hostRefused(let why): "\(name) didn\u{2019}t take the message: \(Self.finished(why)) \(nothingSent)"
            case .disconnected: "\(name) is disconnected. \(nothingSent)"
            case .hostTakesNoMessages(let host): "\(name) is in \(host), which doesn\u{2019}t take messages from \(Branding.appName). \(nothingSent)"
            case .newConversationNotInFront(let host): "\(host)\u{2019}s page for a new conversation is no longer in front. \(nothingSent)"
            case .couldNotStart(let host): "\(host) couldn\u{2019}t start a new conversation from that page. \(nothingSent)"
            case .connectionDropped: "The connection to \(handle ?? "that conversation") dropped while sending. \(nothingSent)"
            case .tooLarge(let bytes):
                "That message is \(Self.kilobytes(bytes)); a message to an agent can be up to \(Self.kilobytes(AgentHub.messageLimit)). \(nothingSent)"
            }
            let action: HUDErrorAction? = switch reason {
            case .connectorNotRunning, .disconnected: settingsMode.map { HUDErrorAction.openAgents($0, reveal: conversation.map { [$0] } ?? []) }
            default: nil
            }
            return .error(message: message, action: action, heard: HeardExcerpt(heard: heard), pastesLast: pastesLast ?? true)
        case .uncertain(let handle):
            return .advisory(message: "May not have reached \(handle): check its terminal")
        case .waiting(let handle, let busy):
            return .advisory(message: busy ? "\(handle) is busy; still waiting" : "\(handle) hasn\u{2019}t confirmed it yet; still waiting")
        }
    }
}

extension UsageAgentDelivery {
    init(_ receipt: AgentReceipt) {
        self = switch receipt {
        case .sent: .sent
        case .sentWithDraft: .sentWithDraft
        case .queued: .queued
        case .kept: .kept
        case .notSent: .notSent
        case .uncertain: .uncertain
        case .waiting: .waiting
        }
    }
}
