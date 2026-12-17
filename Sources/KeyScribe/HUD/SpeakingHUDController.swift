import AppKit
import KeyScribeKit
import SwiftUI

@MainActor
final class SpeakingHUDModel: ObservableObject {
    @Published var name = ""
    @Published var caption = ""
    @Published var showsSummary = false
    @Published var answerMode = false
    @Published var answerOpen = true
    @Published var finished = false
    @Published var textOnly = false
    var showsCaption: Bool { answerMode ? answerOpen : showsSummary }
    @Published var status = SpeakingHUDLayout.withEscape
    @Published var captionAbove = false
    @Published var captionLimit: CGFloat?
    @Published var source: SpeakingSource?
    @Published var note: SpeakingNote?
    @Published var awaitingSource = false
    var line: String { note?.text ?? status }
    var noteHelp: String { note?.spoken ?? "" }
    var reservesSourceLines: Bool { source != nil || awaitingSource }
}

struct SpeakingSource: Equatable {
    let title: String

    var label: String { "Open conversation \u{201C}\(title)\u{201D}" }
    var help: String { "Open \u{201C}\(title)\u{201D}. If it can\u{2019}t be selected, \(Branding.appName) may bring its app forward." }
    static let opening = "Opening conversation\u{2026}"
}

struct SpeakingNote: Equatable, Sendable {
    let text: String
    let app: String?
    let spoken: String
}

extension SpeakingNote {
    init(_ text: String) { self.init(text: text, app: nil, spoken: text) }
}

enum SpeakingSourceOpen: Equatable, Sendable {
    case opened
    case reported(SpeakingNote)

    var note: SpeakingNote? {
        guard case .reported(let note) = self else { return nil }
        return note
    }
}

@MainActor
final class SpeakingHUDController {
    static let showsSummaryKey = "speakingHUD.showsSummary"

    private let escape: EscapeClaim
    private let defaults: UserDefaults
    private let model = SpeakingHUDModel()
    private(set) var panel: HUDPanel?
    private var dragSnap: HUDDragSnap?
    private(set) var shownName: String?
    private var escapeClaimed = false
    private var hovering = false
    private var autoClose: Task<Void, Never>?
    var readingTime: (String) -> Duration = SpeakingHUDLayout.readingTime
    var voiceOverRunning: () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
    var onStop: (() -> Void)?
    var onClose: (() -> Void)?
    var onCopy: (() -> Bool)?
    var onAnchorChange: ((HUDAnchor) -> Void)?
    var appearance: HUDAppearance = .system
    var openingFeedbackDelay: Duration = .milliseconds(400)
    var feedbackTimeout: Duration = .seconds(6)
    var announce: ((String) -> Void)?
    typealias Opening = @MainActor (_ stillWanted: @escaping @MainActor @Sendable () -> Bool) async -> SpeakingSourceOpen
    private(set) var shown = 0
    private var opening: Opening?
    private var pendingOpen: (result: Int, attempt: Int)?
    private var attempt = 0
    private var feedback: Task<Void, Never>?
    private(set) var openTask: Task<Void, Never>?

    private let displays: HUDDisplays
    private var pinned: CGDirectDisplayID?
    private var screenObserver: NSObjectProtocol?

    init(
        escape: any ChordRegistering = CarbonHotKeys(), defaults: UserDefaults = .standard,
        displays: HUDDisplays = .live
    ) {
        self.escape = EscapeClaim(registrar: escape)
        self.defaults = defaults
        self.displays = displays
        model.showsSummary = defaults.bool(forKey: Self.showsSummaryKey)
    }

    isolated deinit {
        autoClose?.cancel()
        feedback?.cancel()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        panel?.orderOut(nil)
    }

    var panelCanBecomeKey: Bool? { panel?.canBecomeKey }
    var panelFrame: NSRect? { panel?.frame }
    var panelContentView: NSView? { panel?.contentView }
    var showsSummary: Bool { model.showsCaption }
    var status: String { model.line }
    var note: SpeakingNote? { model.note }
    var statusHelp: String { model.noteHelp }
    var shownSummary: String? { shownName == nil ? nil : model.caption }
    var isFinished: Bool { model.finished }
    var offersCopy: Bool { model.answerMode }
    var source: SpeakingSource? { model.source }
    var rowHeight: CGFloat { NSHostingView(rootView: SpeakingRow(model: model, onStop: {}, onToggleSummary: {})).fittingSize.height }
    var isOpeningSource: Bool { pendingOpen != nil }

    func showText(name: String, text: String, awaitingSource: Bool = false) {
        show(name: name, summary: text, answer: true, textOnly: true, awaitingSource: awaitingSource)
    }

    func show(name: String, summary: String, answer: Bool = false, preparing: Bool = false, awaitingSource: Bool = false) {
        show(name: name, summary: summary, answer: answer, preparing: preparing, textOnly: false, awaitingSource: awaitingSource)
    }

    private func show(name: String, summary: String, answer: Bool, preparing: Bool = false, textOnly: Bool, awaitingSource: Bool) {
        let wasHidden = shownName == nil
        retireResult()
        shownName = name
        model.name = name
        model.awaitingSource = awaitingSource
        model.caption = summary
        autoClose?.cancel()
        autoClose = nil
        if answer, !model.answerMode || model.finished { model.answerOpen = true }
        model.answerMode = answer
        model.finished = textOnly
        model.textOnly = textOnly
        let panel = panel ?? makePanel()
        if wasHidden { pinned = displays.focused() }
        panel.appearance = appearance.nsAppearance()
        if !escapeClaimed {
            escapeClaimed = escape.claim { [weak self] in self?.escapePressed() }
        }
        model.status = textOnly
            ? (escapeClaimed ? SpeakingHUDLayout.textOnlyWithEscape : SpeakingHUDLayout.textOnlyStatus)
            : SpeakingHUDLayout.status(preparing: preparing, escape: escapeClaimed)
        place(panel)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        if wasHidden || textOnly {
            NSAccessibility.post(
                element: panel, notification: .announcementRequested,
                userInfo: [
                    .announcement: textOnly ? "\(name): \(summary)" : "Speaking \(name)",
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue,
                ])
        }
        if textOnly { scheduleAutoClose() }
    }

    func speaking() {
        guard shownName != nil else { return }
        model.status = SpeakingHUDLayout.status(preparing: false, escape: escapeClaimed)
        if let panel { place(panel) }
    }

    func finished() {
        guard shownName != nil else { return }
        model.finished = true
        model.status = escapeClaimed ? SpeakingHUDLayout.finishedWithEscape : SpeakingHUDLayout.finishedStatus
        if let panel { place(panel) }
        scheduleAutoClose()
    }

    func hover(_ inside: Bool) {
        hovering = inside
        if inside {
            autoClose?.cancel()
            autoClose = nil
        } else {
            scheduleAutoClose()
        }
    }

    private func scheduleAutoClose() {
        autoClose?.cancel()
        autoClose = nil
        guard shownName != nil, model.finished, !hovering, !voiceOverRunning() else { return }
        let delay = readingTime(model.caption)
        autoClose = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.model.finished, !self.hovering else { return }
            self.autoClose = nil
            self.onClose?()
        }
    }

    func offer(_ source: SpeakingSource, for result: Int, opening: @escaping Opening) {
        guard result == shown, shownName != nil, model.source == nil else { return }
        model.source = source
        self.opening = opening
        if let panel { place(panel) }
    }

    func openSource() {
        guard pendingOpen?.result != shown, model.source != nil, let opening else { return }
        let result = shown
        attempt += 1
        let current = attempt
        pendingOpen = (result, current)
        let stillWanted: @MainActor @Sendable () -> Bool = { [weak self] in self?.attempt == current }
        let onScreen: @MainActor () -> Bool = { [weak self] in self?.shown == result && self?.attempt == current }
        clearNote()
        let delay = openingFeedbackDelay
        feedback = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, onScreen() else { return }
            self.setNote(SpeakingNote(SpeakingSource.opening))
        }
        openTask = Task { [weak self] in
            let outcome = await opening(stillWanted)
            guard let self else { return }
            if self.pendingOpen?.attempt == current { self.pendingOpen = nil }
            guard onScreen() else { return }
            guard let note = outcome.note else { return self.clearNote() }
            self.feedback?.cancel()
            self.setNote(note)
            self.announceOutcome(note.spoken)
            let timeout = self.feedbackTimeout
            self.feedback = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled, let self, onScreen(), self.model.note == note else { return }
                self.clearNote()
            }
        }
    }

    private func announceOutcome(_ line: String) {
        if let announce { return announce(line) }
        guard let panel else { return }
        NSAccessibility.post(
            element: panel, notification: .announcementRequested,
            userInfo: [.announcement: line, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func withdrawSourceOpen() {
        guard pendingOpen != nil else { return }
        attempt += 1
        pendingOpen = nil
        clearNote()
    }

    private func retireResult() {
        shown += 1
        opening = nil
        model.source = nil
        model.awaitingSource = false
        feedback?.cancel()
        feedback = nil
        model.note = nil
    }

    private func setNote(_ note: SpeakingNote) {
        model.note = note
        if let panel, shownName != nil { place(panel) }
    }

    private func clearNote() {
        feedback?.cancel()
        feedback = nil
        guard model.note != nil else { return }
        model.note = nil
        if let panel, shownName != nil { place(panel) }
    }

    private func withdrawShownOpen() {
        guard pendingOpen?.result == shown else { return }
        withdrawSourceOpen()
    }

    func stop() {
        withdrawShownOpen()
        onStop?()
    }

    func close() {
        withdrawShownOpen()
        onClose?()
    }

    func copy() -> Bool { onCopy?() ?? false }

    private func escapePressed() {
        if model.finished { close() } else { stop() }
    }

    func toggleSummary() {
        if model.answerMode {
            model.answerOpen.toggle()
            if let panel, shownName != nil { place(panel) }
            return
        }
        model.showsSummary.toggle()
        defaults.set(model.showsSummary, forKey: Self.showsSummaryKey)
        if let panel, shownName != nil { place(panel) }
    }

    func hide() {
        guard shownName != nil else { return }
        retireResult()
        shownName = nil
        if escapeClaimed { escape.release() }
        escapeClaimed = false
        autoClose?.cancel()
        autoClose = nil
        hovering = false
        model.answerMode = false
        model.finished = false
        model.textOnly = false
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let hosting = NSHostingView(rootView: SpeakingHUDView(
            model: model, onStop: { [weak self] in self?.stop() }, onToggleSummary: { [weak self] in self?.toggleSummary() },
            onClose: { [weak self] in self?.close() }, onCopy: { [weak self] in self?.copy() ?? false },
            onOpenSource: { [weak self] in self?.openSource() },
            onHover: { [weak self] in self?.hover($0) }))
        hosting.sizingOptions = [.intrinsicContentSize]
        let panel = HUDPanel.make(content: hosting, size: NSSize(width: SpeakingHUDLayout.width, height: 56))
        panel.allowsKey = { false }
        self.panel = panel
        dragSnap = HUDDragSnap(panel: panel) { [weak self] _ in self?.snapToNearestAnchor() }
        if displays.followsScreenChanges {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.screensChanged() }
            }
        }
        return panel
    }

    func screensChanged() {
        guard shownName != nil, let panel else { return }
        place(panel)
    }

    private func snapToNearestAnchor() {
        guard let panel else { return }
        pinned = displays.holding(panel)
        guard let screen = displays.frame(pinned: pinned, panel: panel) else { return }
        let rowHeight = NSHostingView(rootView: SpeakingRow(model: model, onStop: {}, onToggleSummary: {})).fittingSize.height
        let frame = panel.frame
        let rowCenterY = model.showsCaption && model.captionAbove ? frame.minY + rowHeight / 2 : frame.maxY - rowHeight / 2
        let anchor = HUDAnchor.nearest(
            toCenter: CGPoint(x: frame.midX, y: rowCenterY), in: screen, size: CGSize(width: frame.width, height: rowHeight))
        HUDAnchorStore.save(anchor, defaults)
        place(panel)
        onAnchorChange?(anchor)
    }

    private func place(_ panel: NSPanel) {
        guard let screen = displays.frame(pinned: pinned, panel: panel) else { return }
        let anchor = HUDAnchorStore.load(defaults)
        let rowSize = NSHostingView(rootView: SpeakingRow(model: model, onStop: {}, onToggleSummary: {})).fittingSize
        let textHeight = model.showsCaption
            ? NSHostingView(rootView: SpeakingCaption(text: model.caption)).fittingSize.height : nil
        let body = textHeight.map { $0 + HUDDrawerGeometry.visibleChrome }
        let capped = body.map { min($0, HUDAnchor.listCap(screenHeight: screen.height)) }
        let placement = anchor.placement(in: screen, header: rowSize, body: capped)
        model.captionAbove = placement.bodyAbove
        model.captionLimit = placement.body < (body ?? 0)
            ? max(0, placement.body - HUDDrawerGeometry.visibleChrome) : nil
        if let dragSnap {
            dragSnap.place { panel.setFrame(placement.panel, display: true) }
        } else {
            panel.setFrame(placement.panel, display: true)
        }
    }
}

@MainActor
enum SpeakingHUDLayout {
    static let width: CGFloat = 280
    static let titleLines = 2
    static let arrowJoiner = "\u{2060}\u{202F}"
    static let padding: CGFloat = 14
    static let verticalPadding: CGFloat = 10
    static let spacing: CGFloat = 12
    static let button: CGFloat = 30
    static let chevron: CGFloat = 16
    static let withEscape = "Speaking \u{00B7} Esc stops playback"
    static let withoutEscape = "Speaking"
    static let preparingWithEscape = "Getting ready to speak \u{00B7} Esc stops"
    static let preparingWithoutEscape = "Getting ready to speak"
    static let finishedStatus = "Finished speaking"
    static let finishedWithEscape = "Finished speaking \u{00B7} Esc closes"
    static let textOnlyStatus = "Text only"
    static let textOnlyWithEscape = "Text only \u{00B7} Esc closes"

    nonisolated static func readingTime(for text: String) -> Duration {
        let words = text.split(whereSeparator: { $0.isWhitespace }).count
        return .seconds(min(30, max(8, Int((Double(words) * 0.3).rounded()))))
    }

    static func status(preparing: Bool, escape: Bool) -> String {
        switch (preparing, escape) {
        case (true, true): preparingWithEscape
        case (true, false): preparingWithoutEscape
        case (false, true): withEscape
        case (false, false): withoutEscape
        }
    }

    static func disclosureLabel(showsSummary: Bool, textOnly: Bool = false) -> String {
        let text = textOnly ? "text" : "spoken text"
        return showsSummary ? "Hide \(text)" : "Show \(text)"
    }
    static func disclosureValue(showsSummary: Bool) -> String { showsSummary ? "Expanded" : "Collapsed" }
}

private struct SpeakingHUDView: View {
    @ObservedObject var model: SpeakingHUDModel
    let onStop: () -> Void
    let onToggleSummary: () -> Void
    let onClose: () -> Void
    let onCopy: () -> Bool
    let onOpenSource: () -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        HUDDrawer(opensAbove: model.captionAbove, width: SpeakingHUDLayout.width, showsDrawer: model.showsCaption) {
            SpeakingRow(
                model: model, onStop: onStop, onToggleSummary: onToggleSummary, onClose: onClose, onCopy: onCopy, onOpenSource: onOpenSource)
        } content: {
            SpeakingCaption(text: model.caption, limit: model.captionLimit)
        }
        .onHover(perform: onHover)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.textOnly ? model.name : "Speaking \(model.name)")
        .accessibilityIdentifier(AccessibilityID.HUD.speaking)
    }
}

struct SpeakingCaption: View {
    let text: String
    var limit: CGFloat?

    var body: some View {
        HUDListScroller(height: limit) {
            Text(text)
                .font(.system(size: 12))
                .frame(width: HUDDrawerGeometry.contentWidth(panel: SpeakingHUDLayout.width), alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(AccessibilityID.HUD.speakingSummary)
        }
    }
}

struct SpeakingRow: View {
    @ObservedObject var model: SpeakingHUDModel
    let onStop: () -> Void
    let onToggleSummary: () -> Void
    var onClose: () -> Void = {}
    var onCopy: () -> Bool = { false }
    var onOpenSource: () -> Void = {}

    var body: some View {
        HStack(alignment: .center, spacing: SpeakingHUDLayout.spacing) {
            if model.finished {
                SpeakingIconButton(symbol: "xmark", label: "Close", identifier: AccessibilityID.HUD.closeSpeaking, action: onClose)
            } else {
                SpeakingStopButton(action: onStop)
            }
            VStack(alignment: .leading, spacing: 2) {
                if let source = model.source {
                    SpeakingSourceButton(name: model.name, source: source, action: onOpenSource)
                } else if model.awaitingSource {
                    SpeakingSourceTitle(name: model.name, underlined: false, arrow: AnyShapeStyle(Color.clear))
                        .help(model.name)
                        .accessibilityLabel(model.name)
                } else {
                    Text(model.name)
                        .font(Font(HUDState.titleFont))
                        .lineLimit(SpeakingHUDLayout.titleLines)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(model.name)
                }
                ZStack(alignment: .topLeading) {
                    if model.reservesSourceLines {
                        Text(" \n ").hidden().accessibilityHidden(true)
                    }
                    SpeakingStatusLine(
                        line: model.line, app: model.note?.app, help: model.noteHelp,
                        reservesLines: model.reservesSourceLines)
                }
                .font(Font(HUDState.statusFont))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.answerMode {
                SpeakingCopyButton(action: onCopy)
            }
            summaryToggle
        }
        .padding(.horizontal, SpeakingHUDLayout.padding)
        .padding(.vertical, SpeakingHUDLayout.verticalPadding)
        .frame(width: SpeakingHUDLayout.width)
    }

    private var chevronAngle: Double {
        guard model.showsCaption else { return 0 }
        return model.captionAbove ? -90 : 90
    }

    private var summaryToggle: some View {
        let label = SpeakingHUDLayout.disclosureLabel(showsSummary: model.showsCaption, textOnly: model.textOnly)
        return Button(action: onToggleSummary) {
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .rotationEffect(.degrees(chevronAngle))
                .foregroundStyle(HUDContentForeground.secondary)
                .frame(width: SpeakingHUDLayout.chevron, height: SpeakingHUDLayout.button)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue(SpeakingHUDLayout.disclosureValue(showsSummary: model.showsCaption))
        .accessibilityIdentifier(AccessibilityID.HUD.speakingSummaryToggle)
    }
}

private struct SpeakingSourceTitle: View {
    let name: String
    let underlined: Bool
    let arrow: AnyShapeStyle

    var body: some View {
        (Text(name).underline(underlined)
            + Text(SpeakingHUDLayout.arrowJoiner)
            + Text(Image(systemName: "arrow.up.right")).font(.system(size: 10, weight: .semibold)).foregroundStyle(arrow))
            .font(Font(HUDState.titleFont))
            .lineLimit(SpeakingHUDLayout.titleLines)
            .truncationMode(.middle)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SpeakingSourceButton: View {
    let name: String
    let source: SpeakingSource
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            SpeakingSourceTitle(name: name, underlined: hovering, arrow: AnyShapeStyle(HUDContentForeground.secondary))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovering = $0 }
        .help(source.help)
        .accessibilityLabel(source.label)
        .accessibilityIdentifier(AccessibilityID.HUD.speakingSource)
    }
}

private struct SpeakingIconButton: View {
    let symbol: String
    let label: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HUDContentForeground.secondary)
                .frame(width: SpeakingHUDLayout.button, height: SpeakingHUDLayout.button)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

private struct SpeakingCopyButton: View {
    let action: () -> Bool
    @State private var copied = false

    var body: some View {
        Button {
            copied = action()
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HUDContentForeground.secondary)
                .frame(width: SpeakingHUDLayout.button, height: SpeakingHUDLayout.button)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(copied ? "Copied" : "Copy text")
        .accessibilityLabel("Copy text")
        .accessibilityValue(copied ? "Copied" : "")
        .accessibilityIdentifier(AccessibilityID.HUD.copySpeaking)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}

private struct SpeakingStopButton: View {
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bright = false

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.accentColor.opacity(haloOpacity))
                    .frame(width: 26, height: 26)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: bright)
                RoundedRectangle(cornerRadius: 3.5)
                    .fill(Color.accentColor)
                    .frame(width: 16, height: 16)
            }
            .frame(width: SpeakingHUDLayout.button, height: SpeakingHUDLayout.button)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear { bright = !reduceMotion }
        .onChange(of: reduceMotion) { _, reduced in bright = !reduced }
        .help("Stop speaking")
        .accessibilityLabel("Stop speaking")
        .accessibilityIdentifier(AccessibilityID.HUD.stopSpeaking)
    }

    private var haloOpacity: Double {
        reduceMotion ? 0.24 : (bright ? 0.34 : 0.14)
    }
}

private struct SpeakingStatusLine: View {
    let line: String
    let app: String?
    let help: String
    let reservesLines: Bool

    var body: some View {
        Group {
            if let app {
                VStack(alignment: .leading, spacing: 0) {
                    Text(line).lineLimit(1)
                    Text(app).lineLimit(1).truncationMode(.middle)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(help)
                .accessibilityAddTraits(.isStaticText)
            } else {
                Text(line)
                    .lineLimit(reservesLines ? 2 : nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(HUDContentForeground.secondary)
        .help(help)
    }
}
