import AppKit
import KeyScribeKit

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    // contentTintColor on a status-bar button renders black since Big Sur
    // (developer.apple.com/forums/thread/666539), so tinted states use a pre-colored, non-template
    // glyph instead. The template variant (color nil) keeps adaptive black/white for production idle.
    static func glyph(color: NSColor?) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            (color ?? .black).setStroke()

            let pulse = NSBezierPath()
            pulse.lineWidth = 1.6
            pulse.lineCapStyle = .round
            pulse.lineJoinStyle = .round
            pulse.move(to: NSPoint(x: 1.6, y: 9))
            pulse.curve(
                to: NSPoint(x: 3.4, y: 12.7),
                controlPoint1: NSPoint(x: 2.2, y: 9.1),
                controlPoint2: NSPoint(x: 2.6, y: 12.6)
            )
            pulse.curve(
                to: NSPoint(x: 5.2, y: 5),
                controlPoint1: NSPoint(x: 4.3, y: 12.8),
                controlPoint2: NSPoint(x: 4.3, y: 5)
            )
            pulse.curve(
                to: NSPoint(x: 7, y: 16.2),
                controlPoint1: NSPoint(x: 6.1, y: 5),
                controlPoint2: NSPoint(x: 5.9, y: 16.2)
            )
            pulse.curve(
                to: NSPoint(x: 9.2, y: 2),
                controlPoint1: NSPoint(x: 8.2, y: 16.2),
                controlPoint2: NSPoint(x: 7.8, y: 2)
            )
            pulse.stroke()

            for (y, endX) in [(11.4, 14.6), (6.6, 15.3)] {
                let line = NSBezierPath()
                line.lineWidth = 1.75
                line.lineCapStyle = .round
                line.move(to: NSPoint(x: 10.5, y: y))
                line.line(to: NSPoint(x: endX, y: y))
                line.stroke()
            }

            return true
        }
        image.isTemplate = color == nil
        return image
    }

    static func indicatorImage(_ color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    static let statusIcon: NSImage = glyph(color: nil)
    static let updateTint = NSColor.systemOrange
    static let updateIndicatorImage: NSImage = indicatorImage(updateTint)
    static let errorTint = NSColor.systemRed
    static let errorIndicatorImage: NSImage = indicatorImage(errorTint)

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let statusLine = NSMenuItem(title: "starting…", action: nil, keyEquivalent: "")
    private let pasteLastItem = NSMenuItem(title: "Paste Last Dictation", action: nil, keyEquivalent: "")
    private let addVocabularyItem = NSMenuItem(title: "Add to Vocabulary…", action: nil, keyEquivalent: "")
    private let spokenUpdatesItem = NSMenuItem(title: "Read Agent Replies Aloud", action: nil, keyEquivalent: "")
    private let lastReplyItem = NSMenuItem(title: "Last Reply in History\u{2026}", action: nil, keyEquivalent: "")
    private let moveHUDItem = NSMenuItem(title: "Move HUD\u{2026}", action: nil, keyEquivalent: "")
    private let speechModelsMenu = NSMenu()
    private let modesMenu = NSMenu()

    private let badgeDot: NSView = {
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = errorTint.cgColor
        dot.layer?.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.isHidden = true
        return dot
    }()

    // Passive "update available" affordance — only rendered when an injected updater reports one.
    // A separate colored layer (top-right) so it is distinct from the top-left error badge.
    private let updateDot: NSView = {
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = updateTint.cgColor
        dot.layer?.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.isHidden = true
        return dot
    }()
    let updateItem: NSMenuItem = {
        let item = NSMenuItem(title: "Update Available…", action: nil, keyEquivalent: "")
        item.image = updateIndicatorImage
        return item
    }()
    // Stored so the error badge can mark it: the menu is the one step between the glyph badge and the
    // Settings sidebar's pane dot, and a navigation element that hides a problem must surface it.
    let settingsItem = NSMenuItem(title: "Settings…", action: nil, keyEquivalent: ",")
    // Always-present on-demand check, shown only when an updater is injected (production). The passive
    // `updateItem` + amber dot above remain the "an update is waiting" affordance; this is the "look now".
    private let checkForUpdatesItem = NSMenuItem(title: "Check for Updates…", action: nil, keyEquivalent: "")
    var showsUpdateCheck = false
    private var appMenu: NSMenu?

    // The menu-bar glyph carries recording/error/update state as color badges and a tint (ui_design.md §6).
    // Those are color/glyph-only signals; mirror them into the status button's accessibility label so the
    // state is available as text to VoiceOver even while the menu is closed (ui_design.md §9).
    private var isDictating = false
    private var hasErrorBadge = false
    private var hasUpdateAvailable = false

    var onPasteLast: (() -> Void)?
    var onToggleSpokenUpdates: (() -> Void)?
    var onOpenHistory: (() -> Void)?
    var onOpenLastReply: (() -> Void)?
    var onMoveHUD: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenSpeechModels: (() -> Void)?
    var onOpenModes: (() -> Void)?
    var onOpenSettingsPane: ((SettingsDestination) -> Void)?
    private var statusDestination: SettingsDestination?
    var onOpenNotices: (() -> Void)?
    var onMenuWillOpen: (() -> Void)?
    var onSelectNextMode: ((String?) -> Void)?
    var onSelectSpeechModel: ((String) -> Void)?
    var onSelectCloudSpeechModel: ((String) -> Void)?
    var onAddVocabulary: (() -> Void)?
    var onUpdate: (() -> Void)?

    private let variant = KeyScribePaths.variant
    private static let devTint = NSColor.systemTeal
    private static let recordingIcon = glyph(color: .systemRed)
    private static let devIcon = glyph(color: devTint)

    private var idleIcon: NSImage { variant.isDev ? Self.devIcon : Self.statusIcon }

    func install() {
        if let button = statusItem.button {
            button.image = idleIcon
            button.image?.accessibilityDescription = variant.displayName
            refreshStatusAccessibility()
            button.addSubview(badgeDot)
            button.addSubview(updateDot)
            NSLayoutConstraint.activate([
                badgeDot.widthAnchor.constraint(equalToConstant: 6),
                badgeDot.heightAnchor.constraint(equalToConstant: 6),
                badgeDot.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 1),
                badgeDot.topAnchor.constraint(equalTo: button.topAnchor, constant: 2),
                updateDot.widthAnchor.constraint(equalToConstant: 6),
                updateDot.heightAnchor.constraint(equalToConstant: 6),
                updateDot.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -1),
                updateDot.topAnchor.constraint(equalTo: button.topAnchor, constant: 2),
            ])
        }
        let menu = NSMenu()
        appMenu = menu
        // Without this, AppKit force-enables any item whose target responds to its action, overriding
        // `pasteLastItem.isEnabled` below. Each NSMenu tracks the flag independently — covers the submenus too.
        menu.autoenablesItems = false
        speechModelsMenu.autoenablesItems = false
        modesMenu.autoenablesItems = false
        statusLine.isEnabled = false
        menu.addItem(statusLine)

        let nextDictation = NSMenuItem(title: "Next Dictation", action: nil, keyEquivalent: "")
        nextDictation.submenu = modesMenu
        menu.addItem(nextDictation)

        pasteLastItem.target = self
        pasteLastItem.action = #selector(pasteLast)
        pasteLastItem.isEnabled = false
        menu.addItem(pasteLastItem)

        spokenUpdatesItem.target = self
        spokenUpdatesItem.action = #selector(toggleSpokenUpdates)
        spokenUpdatesItem.isHidden = true
        menu.addItem(spokenUpdatesItem)

        lastReplyItem.target = self
        lastReplyItem.action = #selector(openLastReply)
        lastReplyItem.isHidden = true
        menu.addItem(lastReplyItem)

        menu.addItem(.separator())
        addVocabularyItem.target = self
        addVocabularyItem.action = #selector(addVocabulary)
        menu.addItem(addVocabularyItem)

        menu.addItem(.separator())
        let speechModel = NSMenuItem(title: "Speech Model", action: nil, keyEquivalent: "")
        speechModel.submenu = speechModelsMenu
        menu.addItem(speechModel)

        let history = NSMenuItem(title: "History…", action: #selector(openHistory), keyEquivalent: "y")
        history.target = self
        menu.addItem(history)

        menu.addItem(.separator())
        moveHUDItem.target = self
        moveHUDItem.action = #selector(moveHUD)
        menu.addItem(moveHUDItem)
        settingsItem.target = self
        settingsItem.action = #selector(openSettings)
        menu.addItem(settingsItem)

        if showsUpdateCheck {
            checkForUpdatesItem.target = self
            checkForUpdatesItem.action = #selector(triggerUpdate)
            menu.addItem(checkForUpdatesItem)
        }

        let notices = NSMenuItem(title: "About & Notices…", action: #selector(openNotices), keyEquivalent: "")
        notices.target = self
        menu.addItem(notices)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit \(Branding.appName)", action: #selector(AppQuit.quit(_:)), keyEquivalent: "q")
        quit.target = AppQuit.shared
        menu.addItem(quit)

        menu.delegate = self
        statusItem.menu = menu
    }

    var mainMenu: NSMenu? { appMenu }
    var pasteLastMenuItem: NSMenuItem { pasteLastItem }
    var spokenUpdatesMenuItem: NSMenuItem { spokenUpdatesItem }
    var lastReplyMenuItem: NSMenuItem { lastReplyItem }
    var moveHUDMenuItem: NSMenuItem { moveHUDItem }

    func setMoveHUD(enabled: Bool) { moveHUDItem.isEnabled = enabled }

    func setLastReply(available: Bool) { lastReplyItem.isHidden = !available }
    var modeMenuItems: [NSMenuItem] { modesMenu.items }

    func menuWillOpen(_ menu: NSMenu) { onMenuWillOpen?() }

    func setStatus(_ text: String, opening destination: SettingsDestination? = nil) {
        statusLine.title = text
        statusDestination = destination
        statusLine.target = destination == nil ? nil : self
        statusLine.action = destination == nil ? nil : #selector(openStatusDestination)
        statusLine.isEnabled = destination != nil
    }
    func setHasResult(_ hasResult: Bool) { pasteLastItem.isEnabled = hasResult }

    func setSpokenUpdates(agents: AgentsSettingsModel, runtimeAvailable: Bool, on: Bool) {
        spokenUpdatesItem.isHidden = !runtimeAvailable || !agents.hasAnyConnection
        spokenUpdatesItem.state = on ? .on : .off
    }

    func setSpeechModels(_ rows: [SpeechModelsModel.Row], cloud: CloudSpeechModelsModel? = nil) {
        let currentCloud = cloud?.current?.id
        speechModelsMenu.removeAllItems()
        for row in rows where row.isUsable {
            let item = NSMenuItem(title: row.info.displayName, action: #selector(selectSpeechModel), keyEquivalent: "")
            item.target = self
            item.representedObject = row.id
            item.state = currentCloud == nil && row.isActive ? .on : .off
            speechModelsMenu.addItem(item)
        }
        if speechModelsMenu.items.isEmpty {
            let empty = NSMenuItem(title: "No usable speech models", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            speechModelsMenu.addItem(empty)
        }
        speechModelsMenu.addItem(.separator())
        if let cloud, cloud.isAvailable {
            for row in cloud.savedModels {
                let item = NSMenuItem(title: row.menuTitle, action: #selector(selectCloudSpeechModel), keyEquivalent: "")
                item.target = self
                item.representedObject = row.id
                item.state = row.id == currentCloud ? .on : .off
                item.isEnabled = cloud.useBlocker(for: row.id) == nil
                speechModelsMenu.addItem(item)
            }
            let caption = NSMenuItem(title: "Used for every dictation until you change it", action: nil, keyEquivalent: "")
            caption.isEnabled = false
            speechModelsMenu.addItem(caption)
            speechModelsMenu.addItem(.separator())
        }
        let manage = NSMenuItem(title: "Manage Speech Models…", action: #selector(openSpeechModels), keyEquivalent: "")
        manage.target = self
        speechModelsMenu.addItem(manage)
    }

    // Mirror the active (non-shadowed, chord-only) global shortcuts onto the menu items as a
    // right-aligned glyph. Nil clears it — unset or shadowed shouldn't advertise a shortcut.
    func setActionShortcuts(addVocabulary: KeyDescriptor?, pasteLast: KeyDescriptor?) {
        apply(addVocabulary, to: addVocabularyItem)
        apply(pasteLast, to: pasteLastItem)
    }

    private func apply(_ descriptor: KeyDescriptor?, to item: NSMenuItem) {
        if let (key, modifiers) = descriptor?.menuItemKeyEquivalent {
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = modifiers
        } else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
        }
    }

    // Swap to the red glyph while capture is active (ui_design.md §Dynamic status — recording
    // reflects that capture is active); reverts to the idle glyph on commit. A swapped non-template
    // image is used rather than contentTintColor, which renders black on a status-bar button.
    func setDictating(_ active: Bool) {
        let image = active ? Self.recordingIcon : idleIcon
        image.accessibilityDescription = variant.displayName
        statusItem.button?.image = image
        isDictating = active
        refreshStatusAccessibility()
    }

    // Mirror the color/glyph state badges into the button's accessibility label so a screen reader can read
    // the current state (recording / needs attention / update available) as text (ui_design.md §9).
    private func refreshStatusAccessibility() {
        var states: [String] = []
        if isDictating { states.append("recording") }
        if hasErrorBadge { states.append("needs attention") }
        if hasUpdateAvailable { states.append("update available") }
        let label = states.isEmpty ? variant.displayName : "\(variant.displayName), \(states.joined(separator: ", "))"
        statusItem.button?.setAccessibilityLabel(label)
    }

    // The error badge — a small red dot, top-left (ui_design.md §6) — for a configuration, model, or
    // permission problem. A separate colored layer so it survives the recording tint and the template
    // glyph's appearance adaptation.
    func setErrorBadge(_ visible: Bool) {
        badgeDot.isHidden = !visible
        hasErrorBadge = visible
        settingsItem.image = visible ? Self.errorIndicatorImage : nil
        settingsItem.setAccessibilityLabel(visible ? "Settings…, needs attention" : nil)
        refreshStatusAccessibility()
    }

    // Inert by default: with no updater injected this is never called, so no dot and no menu item
    // render. When set, a passive dot appears on the glyph and an "Update…" item is added to the menu.
    func setUpdateAvailable(_ available: Bool) {
        updateDot.isHidden = !available
        hasUpdateAvailable = available
        refreshStatusAccessibility()
        guard let appMenu else { return }
        let present = appMenu.items.contains(updateItem)
        if available, !present {
            updateItem.target = self
            updateItem.action = #selector(triggerUpdate)
            appMenu.insertItem(updateItem, at: 0)
        } else if !available, present {
            appMenu.removeItem(updateItem)
        }
    }

    static func nextDictationModes(_ modes: [Mode], agentConnected: Bool) -> [Mode] {
        modes.filter { $0.enabled && !$0.runsVoiceCommands && (agentConnected || $0.output != .agent) }
    }

    func setModes(
        _ modes: [Mode], automaticName: String?, overrideName: String?,
        inertReasons: [String: String] = [:]
    ) {
        modesMenu.removeAllItems()
        let automatic = NSMenuItem(title: "Automatic\(automaticName.map { " — \($0)" } ?? "")", action: #selector(selectAutomatic), keyEquivalent: "")
        automatic.target = self
        automatic.state = overrideName == nil ? .on : .off
        modesMenu.addItem(automatic)
        modesMenu.addItem(.separator())
        for mode in modes {
            // A rewrite-using starter mode stays listed but inert until its AI service exists, and
            // says so in place rather than disappearing (ui_design.md §6).
            let reason = inertReasons[mode.id]
            let triggers = ModeSummary.triggerDescriptors(mode)
            let phrase = mode.triggerPhrases.first
            let item = NSMenuItem(
                title: Self.modeItemTitle(name: mode.name, triggers: triggers, phrase: phrase, inertReason: reason),
                action: reason == nil ? #selector(selectMode) : nil, keyEquivalent: "")
            item.attributedTitle = Self.modeItemAttributedTitle(
                name: mode.name, triggers: triggers, phrase: phrase, inertReason: reason)
            item.target = self
            item.representedObject = mode.id
            item.isEnabled = reason == nil
            item.state = overrideName == mode.id ? .on : .off
            modesMenu.addItem(item)
        }
        modesMenu.addItem(.separator())
        let hint = NSMenuItem(title: "Applies to the next dictation only", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        modesMenu.addItem(hint)
        let manage = NSMenuItem(title: "Manage Modes…", action: #selector(openModes), keyEquivalent: "")
        manage.target = self
        modesMenu.addItem(manage)
    }

    // A mode's trigger is shown inline rather than as a native keyEquivalent because the common
    // triggers are modifier-only (Fn / Right-⌥ / Right-⌘) or a mouse button, which cannot be a
    // keyEquivalent. KeyDescriptor.displayString is the single label source, so the glyphs match the
    // Settings mode list and hotkey recorder exactly; the inert reason follows it.
    static func modeItemAnnotation(triggers: [KeyDescriptor], phrase: String? = nil, inertReason: String?) -> String? {
        // The spoken phrase is a headline routing capability that is otherwise invisible — showing the actual
        // FIRST phrase (`say "as an email"`) here is the menu's discovery surface for it.
        let phrasePart = phrase.map { ModeSummary.spokenPhrase($0, capitalized: false) }
        let parts = [ModeSummary.triggerDisplay(triggers), phrasePart, inertReason].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func modeItemTitle(name: String, triggers: [KeyDescriptor], phrase: String? = nil, inertReason: String?) -> String {
        guard let annotation = modeItemAnnotation(triggers: triggers, phrase: phrase, inertReason: inertReason) else { return name }
        return "\(name) — \(annotation)"
    }

    // The shortcut/reason are secondary metadata, dimmed after the name so the mode name stays the
    // primary target and the shortcut reads as a hint (like a native keyEquivalent's muted glyph).
    static func modeItemAttributedTitle(
        name: String, triggers: [KeyDescriptor], phrase: String? = nil, inertReason: String?
    ) -> NSAttributedString {
        let title = NSMutableAttributedString(string: name)
        if let annotation = modeItemAnnotation(triggers: triggers, phrase: phrase, inertReason: inertReason) {
            title.append(NSAttributedString(
                string: " — \(annotation)",
                attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
        }
        return title
    }

    @objc private func pasteLast() { onPasteLast?() }
    @objc private func toggleSpokenUpdates() { onToggleSpokenUpdates?() }
    @objc private func openHistory() { onOpenHistory?() }
    @objc private func openLastReply() { onOpenLastReply?() }
    @objc private func moveHUD() { onMoveHUD?() }
    @objc private func openSettings() { onOpenSettings?() }
    @objc private func openSpeechModels() { onOpenSpeechModels?() }
    @objc private func openModes() { onOpenModes?() }
    @objc private func openStatusDestination() { statusDestination.map { onOpenSettingsPane?($0) } }
    @objc private func openNotices() { onOpenNotices?() }
    @objc private func selectAutomatic() { onSelectNextMode?(nil) }
    @objc private func selectMode(_ sender: NSMenuItem) { onSelectNextMode?(sender.representedObject as? String) }
    @objc private func selectSpeechModel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onSelectSpeechModel?(id)
    }
    @objc private func selectCloudSpeechModel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onSelectCloudSpeechModel?(id)
    }
    @objc private func addVocabulary() { onAddVocabulary?() }
    @objc private func triggerUpdate() { onUpdate?() }
}
