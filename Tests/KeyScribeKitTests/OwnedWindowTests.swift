import Testing
@testable import KeyScribeKit

struct OwnedWindowTests {
    let app: Int32 = 67915
    let browser: Int32 = 57268
    var owners: [UInt32: Int32] { [520: browser, 558: app, 559: app] }

    func pick(_ id: UInt32, focused: UInt32? = nil, own: [UInt32] = []) -> UInt32? {
        OwnedWindow.pick(id, pid: app, owner: { owners[$0] }, focused: { focused }, ownWindows: { own })
    }

    @Test func keepsAWindowItsProcessOwns() {
        #expect(pick(558, focused: 520, own: [558, 559]) == 558)
    }

    @Test func takesTheFocusedWindowWhenTheElementsWindowBelongsToAnotherProcess() {
        #expect(pick(520, focused: 558, own: [558, 559]) == 558)
    }

    @Test func takesTheOnlyOnScreenWindowOfTheProcessWhenTheFocusedOneIsForeignToo() {
        #expect(pick(520, focused: 520, own: [558]) == 558)
    }

    @Test func leavesTheWindowUnknownWhenItsOwnWindowsAreAmbiguous() {
        #expect(pick(520, focused: nil, own: [558, 559]) == nil)
        #expect(pick(520, focused: nil, own: []) == nil)
    }

    @Test func treatsAWindowWithNoKnownOwnerAsNotTheProcesss() {
        #expect(pick(999, focused: nil, own: [558]) == 558)
    }

    @Test func asksNothingMoreWhenTheWindowIsTheProcesss() {
        var asked = false
        let picked = OwnedWindow.pick(558, pid: app, owner: { owners[$0] }, focused: { asked = true; return nil }, ownWindows: { asked = true; return [] })
        #expect(picked == 558)
        #expect(!asked)
    }
}
