import AppKit
import KeyScribeKit
import Testing
@testable import KeyScribeApp

private func descriptors(_ keys: String...) -> [KeyDescriptor] {
    keys.compactMap { try? KeyDescriptor(parsing: $0) }
}

@MainActor
struct MenuBarIconTests {
    @Test func menuPutsEverydayDictationActionsBeforeManagement() {
        let controller = MenuBarController()
        controller.install()

        let titles = controller.mainMenu?.items.map(\.title) ?? []
        #expect(titles == [
            "starting…", "Next Dictation", "Paste Last Dictation", "Read Agent Replies Aloud", "Last Reply in History…", "",
            "Add to Vocabulary…", "", "Speech Model", "History…", "",
            "Move HUD…", "Settings…", "About & Notices…", "", "Quit \(Branding.appName)",
        ])
    }

    @Test func moveHUDIsOfferedOnlyWhenTheAppSaysItCanOpen() {
        let controller = MenuBarController()
        controller.install()
        var opened = 0
        controller.onMoveHUD = { opened += 1 }

        controller.setMoveHUD(enabled: false)
        #expect(!controller.moveHUDMenuItem.isEnabled)
        controller.setMoveHUD(enabled: true)
        #expect(controller.moveHUDMenuItem.isEnabled)

        let item = controller.moveHUDMenuItem
        _ = item.target?.perform(item.action)
        #expect(opened == 1)
    }

    @Test func modeItemTitleShowsAModifierOnlyShortcut() {
        let title = MenuBarController.modeItemTitle(
            name: "Polish", triggers: descriptors("right_option"), inertReason: nil)

        #expect(title == "Polish — Right-⌥")
    }

    @Test func modeItemTitleShowsAChordShortcut() {
        let title = MenuBarController.modeItemTitle(
            name: "Email", triggers: descriptors("control+option+e"), inertReason: nil)

        #expect(title == "Email — ⌃⌥E")
    }

    @Test func modeItemShortcutMatchesTheSharedLabelSource() {
        for token in ["fn", "right_option", "right_command", "hyper", "control+option+e", "mouse2"] {
            guard let descriptor = try? KeyDescriptor(parsing: token) else {
                Issue.record("could not parse \(token)")
                continue
            }
            let title = MenuBarController.modeItemTitle(
                name: "Mode", triggers: [descriptor], inertReason: nil)
            #expect(title == "Mode — \(descriptor.displayString)")
        }
    }

    @Test func modeItemTitleListsEveryShortcut() {
        let title = MenuBarController.modeItemTitle(
            name: "Polish", triggers: descriptors("fn", "mouse4"), inertReason: nil)

        #expect(title == "Polish — Fn (Globe) or Mouse Button 4")
    }

    @Test func modeItemTitleIsBareWhenNoShortcutIsAssigned() {
        let title = MenuBarController.modeItemTitle(name: "Direct", triggers: [], inertReason: nil)

        #expect(title == "Direct")
    }

    @Test func modeItemTitleShowsAPhraseOnlyModesSpokenPhrase() {
        let title = MenuBarController.modeItemTitle(
            name: "Email", triggers: [], phrase: "as an email", inertReason: nil)

        #expect(title == "Email — say \"as an email\"")
    }

    @Test func modeItemTitleJoinsAKeyAndAPhrase() {
        let title = MenuBarController.modeItemTitle(
            name: "Pig Latin", triggers: descriptors("right_option"),
            phrase: "as pig latin", inertReason: nil)

        #expect(title == "Pig Latin — Right-⌥ · say \"as pig latin\"")
    }

    @Test func modeItemTitleKeepsShortcutAndInertReasonTogether() {
        let title = MenuBarController.modeItemTitle(
            name: "Email", triggers: descriptors("fn"),
            inertReason: "needs an AI service")

        #expect(title == "Email — Fn (Globe) · needs an AI service")
    }

    @Test func modeItemDimsTheShortcutButNotTheName() {
        let attributed = MenuBarController.modeItemAttributedTitle(
            name: "Polish", triggers: descriptors("right_option"), inertReason: nil)

        #expect(attributed.string == "Polish — Right-⌥")
        let nameColor = attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let shortcutColor = attributed.attribute(
            .foregroundColor, at: attributed.length - 1, effectiveRange: nil) as? NSColor
        #expect(nameColor == nil)
        #expect(shortcutColor == NSColor.secondaryLabelColor)
    }

    @Test func modeItemAttributedTitleIsBareWhenNoShortcutIsAssigned() {
        let attributed = MenuBarController.modeItemAttributedTitle(
            name: "Direct", triggers: [], inertReason: nil)

        #expect(attributed.string == "Direct")
        #expect(attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) == nil)
    }

    @Test func dictateWithMenuRendersEachModesShortcut() {
        let controller = MenuBarController()
        controller.install()

        var polish = Mode(id: "polish", name: "Polish")
        polish.triggerKeys = [.init(key: "right_option"), .init(key: "mouse4")]
        var direct = Mode(id: "direct", name: "Direct")
        direct.triggerKeys = []

        controller.setModes([polish, direct], automaticName: "Direct", overrideName: nil)

        let titles = controller.modeMenuItems.map { $0.attributedTitle?.string ?? $0.title }
        #expect(titles.contains("Polish — Right-⌥ or Mouse Button 4"))
        #expect(titles.contains("Direct"))
    }

    @Test func nextDictationListsTheAgentModeOnlyOnceAnAgentIsConnected() {
        var disabled = Mode(id: "off", name: "Off")
        disabled.enabled = false
        let modes = [Mode.direct, Mode.voiceCommands, Mode.agentMode, disabled]

        #expect(MenuBarController.nextDictationModes(modes, agentConnected: false).map(\.id) == [Mode.directId])
        #expect(MenuBarController.nextDictationModes(modes, agentConnected: true).map(\.id)
            == [Mode.directId, Mode.agentModeId])
    }

    @Test func statusIconIsTemplateSizedForTheMenuBar() {
        let image = MenuBarController.statusIcon

        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
    }

    @Test func updateAffordanceUsesAmberIndicator() {
        #expect(MenuBarController.updateTint.matches(.systemOrange))
        #expect(MenuBarController.updateIndicatorImage.isTemplate == false)
        #expect(MenuBarController.updateIndicatorImage.size == NSSize(width: 8, height: 8))
    }

    @Test func updateMenuItemCarriesIndicatorWhenAvailable() {
        let controller = MenuBarController()
        controller.install()

        controller.setUpdateAvailable(true)

        #expect(controller.updateItem.title == "Update Available…")
        #expect(controller.updateItem.image === MenuBarController.updateIndicatorImage)
    }

    @Test func errorAffordanceUsesRedIndicator() {
        #expect(MenuBarController.errorTint.matches(.systemRed))
        #expect(MenuBarController.errorIndicatorImage.isTemplate == false)
        #expect(MenuBarController.errorIndicatorImage.size == NSSize(width: 8, height: 8))
    }

    @Test func settingsMenuItemCarriesIndicatorWhileAProblemExists() {
        let controller = MenuBarController()
        controller.install()

        controller.setErrorBadge(true)

        #expect(controller.settingsItem.title == "Settings…")
        #expect(controller.settingsItem.image === MenuBarController.errorIndicatorImage)
    }

    @Test func settingsMenuItemDropsIndicatorWhenTheProblemClears() {
        let controller = MenuBarController()
        controller.install()
        controller.setErrorBadge(true)

        controller.setErrorBadge(false)

        #expect(controller.settingsItem.title == "Settings…")
        #expect(controller.settingsItem.image == nil)
    }

    @Test func settingsMenuItemMirrorsTheProblemToVoiceOver() {
        let controller = MenuBarController()
        controller.install()

        controller.setErrorBadge(true)
        #expect(controller.settingsItem.accessibilityLabel() == "Settings…, needs attention")

        controller.setErrorBadge(false)
        #expect(controller.settingsItem.accessibilityLabel() == nil)
    }

    @Test func checkForUpdatesItemAbsentWithoutAnUpdater() {
        let controller = MenuBarController()
        controller.install()

        let titles = controller.mainMenu?.items.map(\.title) ?? []
        #expect(!titles.contains("Check for Updates…"))
    }

    @Test func checkForUpdatesItemSitsBetweenSettingsAndAbout() {
        let controller = MenuBarController()
        controller.showsUpdateCheck = true
        controller.install()

        let titles = controller.mainMenu?.items.map(\.title) ?? []
        guard let settings = titles.firstIndex(of: "Settings…"),
              let check = titles.firstIndex(of: "Check for Updates…"),
              let about = titles.firstIndex(of: "About & Notices…")
        else {
            Issue.record("expected Settings…, Check for Updates…, and About & Notices… items")
            return
        }
        #expect(settings < check && check < about)
    }

    @Test func pasteLastDictationStaysDisabledWithNoResultUnderMenuValidation() {
        let controller = MenuBarController()
        controller.install()
        controller.setHasResult(false)

        controller.mainMenu?.update()

        #expect(controller.mainMenu?.autoenablesItems == false)
        #expect(controller.pasteLastMenuItem.isEnabled == false)
    }

    @Test func pasteLastDictationEnablesWhenAResultExists() {
        let controller = MenuBarController()
        controller.install()
        controller.setHasResult(true)

        controller.mainMenu?.update()

        #expect(controller.pasteLastMenuItem.isEnabled == true)
    }
}

private extension NSColor {
    func matches(_ other: NSColor) -> Bool {
        guard
            let left = usingColorSpace(.sRGB),
            let right = other.usingColorSpace(.sRGB)
        else { return false }

        return abs(left.redComponent - right.redComponent) < 0.001
            && abs(left.greenComponent - right.greenComponent) < 0.001
            && abs(left.blueComponent - right.blueComponent) < 0.001
            && abs(left.alphaComponent - right.alphaComponent) < 0.001
    }
}
