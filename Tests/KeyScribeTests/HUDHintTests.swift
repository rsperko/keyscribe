import AppKit
import Testing
@testable import KeyScribeApp

@MainActor
struct HUDHintTests {
    private func expectKey(_ window: NSWindow, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let reason: Comment = "the screen is locked or this session is not on the console, so the HUD cannot take keyboard focus"
        if SessionLockMonitor.isSessionLocked() { try Test.cancel(reason, sourceLocation: sourceLocation) }
        let becameKey = await waitFor {
            if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
            return window.isKeyWindow
        }
        if !becameKey && SessionLockMonitor.isSessionLocked() { try Test.cancel(reason, sourceLocation: sourceLocation) }
        #expect(becameKey, sourceLocation: sourceLocation)
    }

    @Test func theCornerHintTakesNoWidthFromTheTitle() {
        let title = "No conversation focused in the front window"
        let width: CGFloat = 220
        let bare = HUDHeaderText(primary: title, secondary: nil)
        let hinted = HUDHeaderText(primary: title, secondary: nil, hint: .corner("Esc to cancel"))
        #expect(HUDHeaderText.height(of: hinted, width: width) == HUDHeaderText.height(of: bare, width: width))
    }

    @Test func modeGuidanceYieldsToAShortcutAndNeverSurvivesTheNextPresentation() {
        let hud = testHUD()
        defer { hud.render(.hidden) }
        hud.canCancel = { true }
        hud.render(.ready(mode: "Edit Selection"), hint: .detail("Select text before you dictate."))
        #expect(hud.hint == .detail("Select text before you dictate."))
        hud.render(.transcribing(mode: "Edit Selection"), hint: .detail("Mode guidance"))
        #expect(hud.hint == .corner("Esc to cancel"))
        hud.render(.complete(outcome: .inserted, mode: "Edit Selection"))
        #expect(hud.hint == nil)
    }

    @Test func aRefusedShortcutShowsRecoveryAfterFocusLeavesAndAShortcutAfterItReturns() async throws {
        let registrar = FakeChordRegistrar()
        registrar.refuses = true
        let hud = testHUD(escape: registrar)
        defer { hud.render(.hidden) }
        hud.canCancel = { true }
        hud.render(.transcribing(mode: "Plain Dictation"), hint: .corner("Mode guidance"))
        let window = try #require(hud.panelContentView?.window)
        try await expectKey(window)
        #expect(hud.hint == .corner("Esc to cancel"))
        window.orderOut(nil)
        window.orderFrontRegardless()
        #expect(await waitFor { !window.isKeyWindow })
        #expect(hud.hint == .detail("Click the HUD, then press Esc to cancel."))
        try await expectKey(window)
        #expect(hud.hint == .corner("Esc to cancel"))
    }

    @Test func aClaimedEscapeWorksAfterFocusLeavesAndIsReleasedWhenWorkCannotBeCancelled() {
        let registrar = FakeChordRegistrar()
        let hud = testHUD(escape: registrar)
        defer { hud.render(.hidden) }
        var cancellable = true
        var cancels = 0
        hud.canCancel = { cancellable }
        hud.onEscapeCancel = { cancels += 1 }
        hud.setKeyFocusFree(true)
        hud.render(.recording(mode: "Plain Dictation", level: 0, latchedTrigger: "Right-⌘"))
        hud.relinquishKeyFocus()
        #expect(hud.hint == .corner("Esc to cancel"))
        registrar.lastRegistrations.first?.onPressed()
        #expect(cancels == 1)
        cancellable = false
        hud.refreshHints()
        #expect(hud.hint == nil)
        #expect(registrar.lastRegistrations.isEmpty)
        #expect(!hud.panelCanBecomeKey)
    }

    @Test func anOrdinaryTakeCannotBeClickedBackToKeyOnceItCanNoLongerBeCancelled() {
        let hud = testHUD()
        defer { hud.render(.hidden) }
        var cancellable = true
        hud.canCancel = { cancellable }
        hud.render(.transcribing(mode: "Plain Dictation"))
        #expect(hud.panelCanBecomeKey)
        cancellable = false
        hud.refreshHints()
        #expect(!hud.panelCanBecomeKey)
    }

    @Test func aChoiceAlreadyTakenByAClickNoLongerClaimsEscape() throws {
        let registrar = FakeChordRegistrar()
        let hud = testHUD(escape: registrar)
        defer { hud.render(.hidden) }
        var pending = true
        hud.canDismissChoice = { _ in pending }
        let choice = try #require(HUDPreview.state(named: "choice"))
        hud.render(choice)
        #expect(registrar.lastRegistrations.map(\.keyCode) == [EscapeClaim.keyCode])
        #expect(hud.hint == .corner("Esc to cancel"))
        pending = false
        hud.refreshHints()
        #expect(registrar.lastRegistrations.isEmpty)
        #expect(hud.hint == nil)
    }

    @Test func aRefusedClaimIsNotRetriedOnEveryFocusChange() async throws {
        let registrar = FakeChordRegistrar()
        registrar.refuses = true
        var attempts = 0
        registrar.onUpdate = { if !$0.isEmpty { attempts += 1 } }
        let hud = testHUD(escape: registrar)
        defer { hud.render(.hidden) }
        hud.canCancel = { true }
        hud.render(.transcribing(mode: "Plain Dictation"))
        let afterRender = attempts
        let window = try #require(hud.panelContentView?.window)
        try await expectKey(window)
        window.orderOut(nil)
        window.orderFrontRegardless()
        #expect(await waitFor { !window.isKeyWindow })
        try await expectKey(window)
        window.orderOut(nil)
        window.orderFrontRegardless()
        #expect(await waitFor { !window.isKeyWindow })
        #expect(attempts == afterRender)
        #expect(afterRender == 1)
    }

    @Test func recoveryTextDoesNotChangeTheHUDHeightWhenFocusMoves() async throws {
        let registrar = FakeChordRegistrar()
        registrar.refuses = true
        let hud = testHUD(escape: registrar)
        defer { hud.render(.hidden) }
        hud.canCancel = { true }
        hud.render(.transcribing(mode: "Plain Dictation"))
        let window = try #require(hud.panelContentView?.window)
        try await expectKey(window)
        let focused = window.frame
        window.orderOut(nil)
        window.orderFrontRegardless()
        #expect(await waitFor { !window.isKeyWindow })
        #expect(hud.hint == .detail("Click the HUD, then press Esc to cancel."))
        #expect(window.frame == focused)
    }

    @Test func theHintStaysDrawnWhileTheHUDFadesOut() {
        let hud = testHUD()
        hud.canCancel = { true }
        hud.render(.transcribing(mode: "Plain Dictation"))
        hud.render(.hidden)
        #expect(hud.hint == nil)
        #expect(hud.drawnHint == .corner("Esc to cancel"))
    }

    @Test func recoveryAndModeGuidanceGrowThePlateAboveTheDrawer() throws {
        let registrar = FakeChordRegistrar()
        registrar.refuses = true
        let hud = testHUD(escape: registrar)
        defer { hud.render(.hidden) }
        hud.render(try #require(HUDPreview.state(named: "help-short")), hint: .corner("Mode guidance"))
        #expect(hud.hint == .detail("Click Close to close this help."))
        let state = try #require(HUDPreview.state(named: "help-short"))
        #expect(state.listHeaderSlot(hints: HUDHintLayout(shown: hud.hint)) > state.listHeaderSlot)
    }
}
