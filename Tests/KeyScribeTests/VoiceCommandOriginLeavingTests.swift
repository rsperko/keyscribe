import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct VoiceCommandOriginLeavingTests {
    let bundle = "com.google.Chrome.app.x"
    let app: Int32 = 67915
    let owners: [UInt32: Int32] = [520: 57268, 558: 67915, 559: 67915, 700: 400]

    func origin(axWindow: UInt32, frontmost: UInt32) -> VoiceCommandOrigin? {
        let onScreen = [frontmost, 520].map { OwnedWindow.OnScreen(id: $0, owner: owners[$0]) }
        let picked = OwnedWindow.pick(axWindow, pid: app, owner: { owners[$0] }, frontToBack: { onScreen })
        return DictationController.origin(of: TargetSnapshot(
            bundleId: bundle, pid: app, focusedWindowId: picked.windowId, focusedWindowIsForeign: picked.isForeign))
    }

    func shown(pid: Int32, window: String) -> FrontSession {
        FrontSession(id: "conversation", app: FrontApp(bundle: bundle, pid: Int(pid), name: "App", window: window))
    }

    @Test func anOriginWhoseWindowBelongsToAnotherProcessIsNotReadAsLeaving() {
        let origin = origin(axWindow: 520, frontmost: 558)
        #expect(origin?.windowId == "cg:558")
        #expect(origin?.leaving(shown(pid: app, window: "cg:558")).session == "conversation")
    }

    @Test func aWindowChangeWithinTheSameProcessIsStillReadAsLeaving() {
        #expect(origin(axWindow: 558, frontmost: 558)?.leaving(shown(pid: app, window: "cg:559")).session == nil)
        #expect(origin(axWindow: 520, frontmost: 558)?.leaving(shown(pid: app, window: "cg:559")).session == nil)
    }

    @Test func anOriginWindowNoneOfTheProcesssWindowsExplainsFallsBackToThePidCheck() {
        let origin = origin(axWindow: 520, frontmost: 700)
        #expect(origin?.windowId == nil)
        #expect(origin?.leaving(shown(pid: app, window: "cg:559")).session == "conversation")
        #expect(origin?.leaving(shown(pid: 57268, window: "cg:520")).session == nil)
    }
}
