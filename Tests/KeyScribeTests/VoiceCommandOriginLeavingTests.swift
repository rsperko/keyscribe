import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

struct VoiceCommandOriginLeavingTests {
    let bundle = "com.google.Chrome.app.x"
    let app: Int32 = 67915
    let owners: [UInt32: Int32] = [520: 57268, 558: 67915, 559: 67915]

    func origin(axWindow: UInt32, focused: UInt32?, own: [UInt32]) -> VoiceCommandOrigin {
        let window = OwnedWindow.pick(axWindow, pid: app, owner: { owners[$0] }, focused: { focused }, ownWindows: { own })
        return VoiceCommandOrigin(bundleId: bundle, pid: app, windowId: window.map { "cg:\($0)" })
    }

    func shown(pid: Int32, window: String) -> FrontSession {
        FrontSession(id: "conversation", app: FrontApp(bundle: bundle, pid: Int(pid), name: "App", window: window))
    }

    @Test func anOriginWhoseWindowBelongsToAnotherProcessIsNotReadAsLeaving() {
        let origin = origin(axWindow: 520, focused: 558, own: [558, 559])
        #expect(origin.windowId == "cg:558")
        #expect(origin.leaving(shown(pid: app, window: "cg:558")).session == "conversation")
    }

    @Test func aWindowChangeWithinTheSameProcessIsStillReadAsLeaving() {
        let origin = origin(axWindow: 558, focused: 558, own: [558, 559])
        #expect(origin.leaving(shown(pid: app, window: "cg:559")).session == nil)
    }

    @Test func anUnknownOriginWindowFallsBackToThePidCheck() {
        let origin = origin(axWindow: 520, focused: nil, own: [558, 559])
        #expect(origin.windowId == nil)
        #expect(origin.leaving(shown(pid: app, window: "cg:559")).session == "conversation")
        #expect(origin.leaving(shown(pid: 57268, window: "cg:520")).session == nil)
    }
}
