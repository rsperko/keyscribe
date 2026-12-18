import ApplicationServices
import Foundation
import Testing
@testable import KeyScribeApp

struct AXApplicationTests {
    @Test func ourOwnProcessIsNeverAskedOffTheMainThread() async {
        let asked = await Task.detached { AXApplication.element(getpid()) != nil }.value
        #expect(!asked)
    }

    @Test @MainActor func ourOwnProcessIsAskedOnTheMainThread() {
        #expect(AXApplication.element(getpid()) != nil)
    }

    @Test func anotherProcessIsAskedFromAnyThread() async {
        let asked = await Task.detached { AXApplication.element(getpid() + 1) != nil }.value
        #expect(asked)
    }

    @Test @MainActor func aReadOfOurOwnProcessRunsOnTheMainThreadWhereItCanBeAsked() async {
        let (main, asked) = await AXApplication.read(getpid()) { (Thread.isMainThread, AXApplication.element(getpid()) != nil) }
        #expect(main && asked)
    }

    @Test @MainActor func aReadOfAnotherProcessRunsOffTheMainThread() async {
        let main = await AXApplication.read(getpid() + 1) { Thread.isMainThread }
        #expect(!main)
    }

    @Test func ourOwnProcessReadOffTheMainThreadAnswersNothingRatherThanAsking() async {
        let windows = await Task.detached { AppWindows.read(pid: getpid()) { true } }.value
        let state = await Task.detached { ContextProbe.focusedState(pid: getpid()) }.value
        #expect(windows == .noResponse)
        #expect(state.windowId == nil && state.security == .unknown)
    }
}
