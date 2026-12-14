import Testing
@testable import KeyScribeKit

struct OwnedWindowTests {
    let app: Int32 = 67915
    let browser: Int32 = 57268
    let owners: [UInt32: Int32] = [520: 57268, 558: 67915, 559: 67915, 700: 400, 800: 300]

    func onScreen(_ id: UInt32, layer: Int = 0) -> OwnedWindow.OnScreen {
        OwnedWindow.OnScreen(id: id, owner: owners[id], layer: layer)
    }

    func pick(_ id: UInt32, _ frontToBack: [OwnedWindow.OnScreen]) -> OwnedWindow {
        OwnedWindow.pick(id, pid: app, owner: { owners[$0] }, frontToBack: { frontToBack })
    }

    @Test func keepsAWindowItsProcessOwns() {
        #expect(pick(558, [onScreen(559), onScreen(558)]) == .owned(558))
    }

    @Test func takesTheFrontmostWindowWhenTheElementsWindowBelongsToAnotherProcess() {
        #expect(pick(520, [onScreen(800, layer: 25), onScreen(558), onScreen(520), onScreen(559)]) == .owned(558))
    }

    @Test func keepsAForeignWindowTheUserIsReallyIn() {
        #expect(pick(520, [onScreen(520), onScreen(558)]) == .foreign(520))
        #expect(pick(520, [onScreen(520, layer: 8), onScreen(558)]) == .foreign(520))
    }

    @Test func keepsTheForeignWindowWhenTheFrontmostOneIsNotTheProcesssEither() {
        #expect(pick(520, [onScreen(700), onScreen(558)]) == .foreign(520))
        #expect(pick(520, [onScreen(800, layer: 3)]) == .foreign(520))
        #expect(pick(520, []) == .foreign(520))
    }

    @Test func treatsAWindowWithNoKnownOwnerAsNotTheProcesss() {
        #expect(pick(999, [onScreen(558)]) == .owned(558))
        #expect(pick(999, []) == .foreign(999))
    }

    @Test func asksNothingMoreWhenTheWindowIsTheProcesss() {
        var asked = false
        #expect(OwnedWindow.pick(558, pid: app, owner: { owners[$0] }, frontToBack: { asked = true; return [] }) == .owned(558))
        #expect(!asked)
    }

    @Test func aForeignPressWindowStillDivertsAnInsertWhenTheWindowChanges() {
        let pressed = pick(520, [onScreen(700)])
        let later = pick(521, [onScreen(700)])
        let captured = TargetSnapshot(bundleId: "app", pid: app, focusedWindowId: pressed.windowId, focusedWindowIsForeign: pressed.isForeign)
        let current = TargetSnapshot(bundleId: "app", pid: app, focusedWindowId: later.windowId, focusedWindowIsForeign: later.isForeign)
        #expect(decideInsertion(captured: captured, current: current) == .clipboardFallback(reason: .focusChanged))
        #expect(decideInsertion(captured: captured, current: captured) == .insert)
    }

    @Test func aPressInAForeignPanelDivertsAnInsertOnceThePanelClosesOverTheAppsWindow() {
        let pressed = pick(520, [onScreen(520, layer: 8), onScreen(558)])
        let later = pick(558, [onScreen(558)])
        let captured = TargetSnapshot(bundleId: "app", pid: app, focusedWindowId: pressed.windowId, focusedWindowIsForeign: pressed.isForeign)
        let current = TargetSnapshot(bundleId: "app", pid: app, focusedWindowId: later.windowId, focusedWindowIsForeign: later.isForeign)
        #expect(decideInsertion(captured: captured, current: current) == .clipboardFallback(reason: .focusChanged))
    }
}
