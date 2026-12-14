import Testing
@testable import KeyScribeKit

struct OwnedWindowTests {
    let app: Int32 = 67915
    let browser: Int32 = 57268
    let owners: [UInt32: Int32] = [520: 57268, 558: 67915, 559: 67915, 700: 400]

    func pick(_ id: UInt32, frontmost: UInt32?) -> OwnedWindow {
        OwnedWindow.pick(id, pid: app, owner: { owners[$0] }, frontmost: { frontmost })
    }

    @Test func keepsAWindowItsProcessOwns() {
        #expect(pick(558, frontmost: 559) == .owned(558))
    }

    @Test func takesTheFrontmostWindowWhenTheElementsWindowBelongsToAnotherProcess() {
        #expect(pick(520, frontmost: 558) == .owned(558))
    }

    @Test func keepsAForeignWindowTheUserIsReallyIn() {
        #expect(pick(520, frontmost: 520) == .foreign(520))
    }

    @Test func keepsTheForeignWindowWhenTheFrontmostOneIsNotTheProcesssEither() {
        #expect(pick(520, frontmost: 700) == .foreign(520))
        #expect(pick(520, frontmost: nil) == .foreign(520))
    }

    @Test func treatsAWindowWithNoKnownOwnerAsNotTheProcesss() {
        #expect(pick(999, frontmost: 558) == .owned(558))
        #expect(pick(999, frontmost: nil) == .foreign(999))
    }

    @Test func asksNothingMoreWhenTheWindowIsTheProcesss() {
        var asked = false
        #expect(OwnedWindow.pick(558, pid: app, owner: { owners[$0] }, frontmost: { asked = true; return nil }) == .owned(558))
        #expect(!asked)
    }

    @Test func aForeignPressWindowStillDivertsAnInsertWhenTheWindowChanges() {
        let pressed = pick(520, frontmost: 700)
        let later = pick(521, frontmost: 700)
        let captured = TargetSnapshot(bundleId: "app", pid: app, focusedWindowId: pressed.windowId, focusedWindowIsForeign: pressed.isForeign)
        let current = TargetSnapshot(bundleId: "app", pid: app, focusedWindowId: later.windowId, focusedWindowIsForeign: later.isForeign)
        #expect(decideInsertion(captured: captured, current: current) == .clipboardFallback(reason: .focusChanged))
        #expect(decideInsertion(captured: captured, current: captured) == .insert)
    }
}
