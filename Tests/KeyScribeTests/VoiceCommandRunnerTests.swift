import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct VoiceCommandRunnerTests {
    final class FakeSystem: VoiceCommandSystem {
        var ownBundleId: String? = "com.keyscribe.app.dev"
        var running: [VoiceCommandCatalog.App] = []
        var installed: [VoiceCommandCatalog.App] = []
        var tabs: [VoiceCommandCatalog.Tab] = []
        var openSucceeds = true
        var focusResult: TabFocusResult = .focused
        var notInstalled: Set<String> = []
        var whileFocusing: () -> Void = {}
        var tabsUnreadable = false
        var refused: [String] = []
        var unavailable: [String] = []
        var unanswered: [String] = []
        var defaultBrowsers: [String: String] = ["https": "com.google.Chrome"]
        private(set) var defaultBrowserQueries: [String] = []
        private(set) var opened: [String] = []
        private(set) var focused: [VoiceCommandCatalog.Tab] = []
        private(set) var openedURLs: [(String, String?)] = []
        private(set) var tabReads: [String?] = []
        private(set) var installedScans = 0
        var scriptResult: ScriptRun = .finished(status: 0, lastError: nil)
        private(set) var scriptRuns: [(program: String, arguments: [String])] = []
        private(set) var scriptChoices: [String?] = []
        var whileRunningScript: () -> Void = {}
        var suspendScript: (() async -> Void)?
        private(set) var shortcutRuns: [(target: String, input: String?)] = []
        private(set) var finishLate: (@MainActor (ScriptRun) -> Void)?
        private(set) var scriptCaptures: [ScriptOutputCapture?] = []
        var whileCapturing: (ScriptOutputCapture) -> Void = { _ in }

        func runningApps() -> [VoiceCommandCatalog.App] { running }
        func installedApps() async -> [VoiceCommandCatalog.App] { installedScans += 1; return installed }
        var whileReadingTabs: (() async -> Void)?
        func browserTabs(in browser: String?) async -> TabRead? {
            tabReads.append(browser)
            await whileReadingTabs?()
            if tabsUnreadable { return nil }
            if let browser, opened.contains(browser), let tabsOnceOpened { return TabRead(tabs: tabsOnceOpened) }
            return TabRead(tabs: tabs.filter { browser == nil || $0.browserBundleId == browser },
                           refused: refused.filter { browser == nil || $0 == browser },
                           unavailable: unavailable.filter { browser == nil || $0 == browser },
                           unanswered: unanswered.filter { browser == nil || $0 == browser })
        }
        func defaultBrowserId(for url: String) -> String? {
            defaultBrowserQueries.append(url)
            return URL(string: url)?.scheme.flatMap { defaultBrowsers[$0] }
        }
        func appName(forBundleId bundleId: String) -> String? {
            (running + installed).first { $0.bundleId == bundleId }?.name
        }
        func isRunning(bundleId: String) -> Bool { running.contains { $0.bundleId == bundleId } }
        func runningPid(bundleId: String) -> Int32? {
            if let pid = runningPids.first(where: { $0.value == bundleId })?.key { return pid }
            return running.firstIndex { $0.bundleId == bundleId }.map { Int32(10_000 + $0) }
        }
        func isInstalled(bundleId: String) -> Bool { !notInstalled.contains(bundleId) }
        func openApp(bundleId: String) async -> Bool { opened.append(bundleId); return openSucceeds }
        func focusTab(_ tab: VoiceCommandCatalog.Tab) async -> TabFocusResult {
            focused.append(tab)
            whileFocusing()
            return focusResult
        }
        func openURL(_ url: String, browser: String?) async -> Bool { openedURLs.append((url, browser)); return openSucceeds }
        var windowScan: VoiceCommandCatalog.WindowScan = .complete([])
        var windowFocusResults: [WindowFocusResult] = []
        var whileFocusingWindow: () -> Void = {}
        var runningPids: [Int32: String] = [:]
        private(set) var windowReads = 0
        private(set) var focusedWindows: [VoiceCommandCatalog.Window] = []
        private(set) var activatedPids: [Int32] = []
        func windows() async -> VoiceCommandCatalog.WindowScan { windowReads += 1; return windowScan }
        func focusWindow(_ window: VoiceCommandCatalog.Window, stillWanted: @escaping @MainActor () -> Bool) async -> WindowFocusResult {
            focusedWindows.append(window)
            whileFocusingWindow()
            guard stillWanted() else { return .cancelled }
            return windowFocusResults.isEmpty ? .focused : windowFocusResults.removeFirst()
        }
        var sidebar: SidebarRead = .listing(SidebarListing(items: [], isComplete: true))
        var sidebarOpenResult: SidebarOpenResult = .opened
        private(set) var sidebarReads: [String] = []
        private(set) var openedSidebarItems: [VoiceCommandCatalog.SidebarItem] = []
        var sidebarOnceOpened: SidebarRead?
        var tabBrowserIds: Set<String> = []
        var tabsOnceOpened: [VoiceCommandCatalog.Tab]?
        func tabBrowsers() async -> Set<String> { tabBrowserIds }
        var whileReadingSidebar: () -> Void = {}
        func sidebarItems(in bundleId: String) async -> SidebarRead {
            sidebarReads.append(bundleId)
            whileReadingSidebar()
            return opened.contains(bundleId) ? sidebarOnceOpened ?? sidebar : sidebar
        }
        func openSidebarItem(_ item: VoiceCommandCatalog.SidebarItem) async -> SidebarOpenResult {
            openedSidebarItems.append(item)
            return sidebarOpenResult
        }
        func isRunning(pid: Int32, bundleId: String) -> Bool {
            runningPids[pid] == bundleId || runningPid(bundleId: bundleId) == pid
        }
        func activate(pid: Int32) -> Bool { activatedPids.append(pid); return openSucceeds }
        func runScript(
            _ script: VoiceCommandScript, arguments: [String], choice: String?, capture: ScriptOutputCapture?,
            onLateFinish: @escaping @MainActor (ScriptRun) -> Void
        ) async -> ScriptRun {
            scriptChoices.append(choice)
            scriptCaptures.append(capture)
            if let capture { whileCapturing(capture) }
            if let shortcut = script.shortcut {
                shortcutRuns.append((shortcut.target, arguments.first))
            } else {
                scriptRuns.append((script.program, arguments))
            }
            finishLate = onLateFinish
            whileRunningScript()
            await suspendScript?()
            return scriptResult
        }
    }

    private let chrome = VoiceCommandCatalog.App(name: "Google Chrome", bundleId: "com.google.Chrome")
    private let textEdit = VoiceCommandCatalog.App(name: "TextEdit", bundleId: "com.apple.TextEdit")
    private let ghostty = VoiceCommandCatalog.App(name: "Ghostty", bundleId: "com.mitchellh.ghostty")
    private let gmail = VoiceCommandPlace(name: "Gmail", target: .url("https://mail.google.com/"))

    private func make() -> (VoiceCommandRunner, FakeSystem) {
        let system = FakeSystem()
        system.running = [chrome, textEdit, ghostty]
        return (VoiceCommandRunner(system: system), system)
    }

    @Test func theRunningTabBrowserIsTheFirstRunningAppTheCommandReadsTabsFrom() async {
        let system = FakeSystem()
        system.running = [textEdit, ghostty, chrome]
        system.tabBrowserIds = [chrome.bundleId, ghostty.bundleId]
        #expect(await VoiceCommandRunner(system: system, findsInApps: { true }).runningTabBrowser() == ghostty.name)
        system.tabBrowserIds = ["com.apple.Safari"]
        #expect(await VoiceCommandRunner(system: system, findsInApps: { true }).runningTabBrowser() == nil)
    }

    @Test func thereIsNoRunningTabBrowserWhileFindingInAppsIsOff() async {
        let system = FakeSystem()
        system.running = [chrome]
        system.tabBrowserIds = [chrome.bundleId]
        #expect(await VoiceCommandRunner(system: system, findsInApps: { false }).runningTabBrowser() == nil)
    }

    @Test func switchesToARunningApp() async {
        let (runner, system) = make()
        let outcome = await runner.run(transcript: "Switch to Ghostty.", places: [], origin: .init(bundleId: textEdit.bundleId))
        #expect(outcome == .done(summary: "Ghostty", command: "Brings Ghostty to the front."))
        #expect(system.opened.isEmpty)
        #expect(system.activatedPids == [system.runningPid(bundleId: ghostty.bundleId)])
        #expect(system.tabReads.isEmpty)
    }

    @Test func opensAnApp() async {
        let (runner, system) = make()
        let outcome = await runner.run(transcript: "Open Ghostty.", places: [], origin: .init(bundleId: textEdit.bundleId))
        #expect(outcome == .done(summary: "Ghostty", command: "Brings Ghostty to the front, opening it if needed."))
        #expect(system.opened == [ghostty.bundleId])
        #expect(system.activatedPids.isEmpty)
    }

    @Test func goBackReturnsToTheOriginAndToggles() async {
        let (runner, system) = make()
        _ = await runner.run(transcript: "switch to ghostty", places: [], origin: .init(bundleId: textEdit.bundleId))
        #expect(await runner.run(transcript: "go back", places: [], origin: .init(bundleId: ghostty.bundleId))
                == .done(summary: "TextEdit", command: "Returns to TextEdit."))
        #expect(await runner.run(transcript: "go back", places: [], origin: .init(bundleId: textEdit.bundleId))
                == .done(summary: "Ghostty", command: "Returns to Ghostty."))
        #expect(system.opened.isEmpty)
        #expect(system.activatedPids == [ghostty, textEdit, ghostty].map { system.runningPid(bundleId: $0.bundleId) })
    }

    @Test func goBackToAWindowOnAnotherDesktopFailsAndKeepsItsDestination() async {
        let (runner, system) = make()
        let origin = VoiceCommandOrigin(bundleId: textEdit.bundleId, pid: 42, windowId: "cg:7")
        system.runningPids = [42: textEdit.bundleId]
        _ = await runner.run(transcript: "switch to ghostty", places: [], origin: origin)
        let activated = system.activatedPids
        system.windowFocusResults = [.elsewhere]
        #expect(await runner.run(transcript: "go back", places: [], origin: .init(bundleId: ghostty.bundleId))
                == .failed(message: VoiceCommandRunner.windowElsewhereMessage, command: "Returns to TextEdit."))
        #expect(system.activatedPids == activated)
        #expect(runner.backTarget == origin)
    }

    @Test func repeatingACommandForTheFrontAppKeepsTheEarlierReturnDestination() async {
        let (runner, _) = make()
        _ = await runner.run(transcript: "switch to ghostty", places: [], origin: .init(bundleId: textEdit.bundleId))
        _ = await runner.run(transcript: "switch to ghostty", places: [], origin: .init(bundleId: ghostty.bundleId))
        #expect(await runner.run(transcript: "go back", places: [], origin: .init(bundleId: ghostty.bundleId))
                == .done(summary: "TextEdit", command: "Returns to TextEdit."))
    }

    @Test func aRecordedReturnDestinationIsWhereGoBackGoesAndItToggles() async {
        let (runner, system) = make()
        runner.recordReturn(to: .init(bundleId: textEdit.bundleId))
        #expect(await runner.run(transcript: "go back", places: [], origin: .init(bundleId: ghostty.bundleId))
                == .done(summary: "TextEdit", command: "Returns to TextEdit."))
        #expect(runner.backTarget == .init(bundleId: ghostty.bundleId))
        #expect(system.activatedPids == [system.runningPid(bundleId: textEdit.bundleId)])
    }

    @Test func ownAppIsNeverRecordedAsAReturnDestination() async {
        let (runner, _) = make()
        runner.recordReturn(to: .init(bundleId: textEdit.bundleId))
        runner.recordReturn(to: .init(bundleId: "com.keyscribe.app.dev"))
        #expect(runner.backTarget == .init(bundleId: textEdit.bundleId))
    }

    nonisolated static let terminal = FrontApp(bundle: "com.mitchellh.ghostty", pid: 9, name: "Ghostty", window: "cg:3")

    final class Sessions: @unchecked Sendable {
        var inFront: FrontSession?
        var result: AgentFocusResult = .exact
        var handles: [String: String] = ["a": "docs", "b": "backend"]
        var whileOpening: @MainActor () -> Void = {}
        var replay: SpokenResultOutput.Replay = .repeating("docs")
        var kept: SessionReturns.KeptReply = .kept("docs")
        private(set) var replays = 0
        private(set) var wholes: [Bool] = []
        private(set) var keeps = 0
        private(set) var opened: [String] = []
        private(set) var reads = 0
        private(set) var wantedAfterOpening: [Bool] = []
        var returns: SessionReturns {
            SessionReturns(
                inFront: { self.reads += 1; return self.inFront },
                open: { id, stillWanted in
                    self.opened.append(id)
                    self.whileOpening()
                    self.wantedAfterOpening.append(stillWanted())
                    return self.result
                },
                handle: { self.handles[$0] },
                replay: { whole in
                    self.replays += 1
                    self.wholes.append(whole)
                    return self.replay
                },
                keepReply: { self.keeps += 1; return self.kept })
        }
    }

    @Test func repeatThatReplaysTheLastSummaryAndSaysWhenThereIsNone() async {
        let (runner, system) = make()
        #expect(await runner.run(transcript: "repeat that", places: [], origin: nil, stillWanted: { true })
                == .failed(message: "There\u{2019}s nothing to repeat yet.", command: "Replays the last spoken reply."))
        let sessions = Sessions()
        runner.returnToSessions(sessions.returns)
        #expect(await runner.run(transcript: "Say that again.", places: [], origin: nil, stillWanted: { true })
                == .done(summary: "docs", command: "Replays the last spoken reply."))
        sessions.replay = .off
        #expect(await runner.run(transcript: "repeat that", places: [], origin: nil, stillWanted: { true })
                == .failed(message: "Read Agent Replies Aloud is off.", command: "Replays the last spoken reply."))
        #expect(await runner.run(transcript: "repeat that", places: [], origin: nil, stillWanted: { false }) == .abandoned)
        #expect(sessions.replays == 2)
        #expect(system.activatedPids.isEmpty)
    }

    @Test func readTheWholeReplyAsksForTheWholeLastReplyNotItsSummary() async {
        let (runner, _) = make()
        let sessions = Sessions()
        runner.returnToSessions(sessions.returns)
        #expect(await runner.run(transcript: "read the whole reply", places: [], origin: nil, stillWanted: { true })
                == .done(summary: "docs", command: "Reads the last reply in full, without its code, links or ids."))
        #expect(await runner.run(transcript: "repeat that", places: [], origin: nil, stillWanted: { true })
                == .done(summary: "docs", command: "Replays the last spoken reply."))
        #expect(sessions.wholes == [true, false])
    }

    @Test func thatSoundedWrongKeepsTheLastReplyAndSaysWhenThereIsNone() async {
        let (runner, system) = make()
        let command = "Keeps the last spoken reply\u{2019}s audio, text and report with its History entry."
        #expect(await runner.run(transcript: "that sounded wrong", places: [], origin: nil, stillWanted: { true })
                == .failed(message: "There\u{2019}s no reply in History to keep yet.", command: command))
        let sessions = Sessions()
        runner.returnToSessions(sessions.returns)
        #expect(await runner.run(transcript: "That sounded wrong.", places: [], origin: nil, stillWanted: { true })
                == .done(summary: "Kept the reply from docs", command: command))
        sessions.kept = .reportOnly("docs")
        #expect(await runner.run(transcript: "that sounded wrong", places: [], origin: nil, stillWanted: { true })
                == .done(summary: "Kept the text and report of the reply from docs; its audio was already gone", command: command))
        sessions.kept = .notSaved("docs")
        #expect(await runner.run(transcript: "that sounded wrong", places: [], origin: nil, stillWanted: { true })
                == .failed(message: "The reply from docs wasn\u{2019}t saved in History, so it can\u{2019}t be kept.", command: command))
        sessions.kept = .failed
        #expect(await runner.run(transcript: "that sounded garbled", places: [], origin: nil, stillWanted: { true })
                == .failed(message: "Couldn\u{2019}t keep the last reply.", command: command))
        #expect(await runner.run(transcript: "that sounded wrong", places: [], origin: nil, stillWanted: { false }) == .abandoned)
        #expect(sessions.keeps == 4)
        #expect(system.activatedPids.isEmpty)
    }

    @Test func goBackToASessionStopsWhenTheStopCheckFailsDuringTheOpen() async {
        let (runner, system) = make()
        let sessions = Sessions()
        runner.returnToSessions(sessions.returns)
        let destination = VoiceCommandOrigin(bundleId: ghostty.bundleId, session: "a")
        runner.recordReturn(to: destination)
        let flag = Flag()
        sessions.whileOpening = { flag.wanted = false }
        #expect(await runner.run(transcript: "go back", places: [], origin: .init(bundleId: textEdit.bundleId), stillWanted: { flag.wanted })
                == .abandoned)
        #expect(sessions.wantedAfterOpening == [false])
        #expect(runner.backTarget == destination)
        #expect(system.activatedPids.isEmpty)
    }

    @Test func goBackToAnAppRemembersTheSessionItLeft() async {
        let (runner, _) = make()
        let sessions = Sessions()
        sessions.inFront = FrontSession(id: "b", app: Self.terminal)
        runner.returnToSessions(sessions.returns)
        runner.recordReturn(to: .init(bundleId: textEdit.bundleId))
        #expect(await runner.run(transcript: "go back", places: [], origin: .init(bundleId: ghostty.bundleId, pid: 9, windowId: "cg:3"))
                == .done(summary: "TextEdit", command: "Returns to TextEdit."))
        #expect(runner.backTarget == .init(bundleId: ghostty.bundleId, pid: 9, windowId: "cg:3", session: "b"))
    }

    @Test func switchingAppsRemembersTheSessionItLeftButRunningAScriptReadsNothing() async {
        let (runner, _) = make()
        let sessions = Sessions()
        sessions.inFront = FrontSession(id: "b", app: Self.terminal)
        runner.returnToSessions(sessions.returns)
        _ = await runner.run(transcript: "switch to chrome", places: [], origin: .init(bundleId: ghostty.bundleId, pid: 9))
        #expect(runner.backTarget == .init(bundleId: ghostty.bundleId, pid: 9, session: "b"))
        #expect(sessions.reads == 1)
        _ = await runner.run(transcript: "run deploy prod", places: [], scripts: [deploy], origin: .init(bundleId: ghostty.bundleId))
        #expect(sessions.reads == 1)
    }

    @Test func aSessionShownInAnotherAppOrProcessThanTheOriginIsNotAttachedToIt() async {
        let (runner, _) = make()
        let sessions = Sessions()
        sessions.inFront = FrontSession(id: "b", app: Self.terminal)
        runner.returnToSessions(sessions.returns)
        _ = await runner.run(transcript: "switch to chrome", places: [], origin: .init(bundleId: textEdit.bundleId))
        #expect(runner.backTarget == .init(bundleId: textEdit.bundleId))
        _ = await runner.run(transcript: "switch to textedit", places: [], origin: .init(bundleId: ghostty.bundleId, pid: 10))
        #expect(runner.backTarget == .init(bundleId: ghostty.bundleId, pid: 10))
    }

    @Test func aSessionShownInAnotherWindowOfTheSameTerminalIsNotAttachedToTheOrigin() async {
        let (runner, _) = make()
        let sessions = Sessions()
        sessions.inFront = FrontSession(id: "b", app: FrontApp(bundle: ghostty.bundleId, pid: 9, name: "Ghostty", window: "cg:5"))
        runner.returnToSessions(sessions.returns)
        _ = await runner.run(transcript: "switch to chrome", places: [], origin: .init(bundleId: ghostty.bundleId, pid: 9, windowId: "cg:3"))
        #expect(runner.backTarget == .init(bundleId: ghostty.bundleId, pid: 9, windowId: "cg:3"))
        _ = await runner.run(transcript: "switch to textedit", places: [], origin: .init(bundleId: ghostty.bundleId, pid: 9, windowId: "cg:5"))
        #expect(runner.backTarget == .init(bundleId: ghostty.bundleId, pid: 9, windowId: "cg:5", session: "b"))
        sessions.inFront = FrontSession(id: "b", app: FrontApp(bundle: ghostty.bundleId, pid: 9, name: "Ghostty"))
        _ = await runner.run(transcript: "switch to chrome", places: [], origin: .init(bundleId: ghostty.bundleId, pid: 9, windowId: "cg:5"))
        #expect(runner.backTarget == .init(bundleId: ghostty.bundleId, pid: 9, windowId: "cg:5"))
    }

    final class Flag: @unchecked Sendable { var wanted = true }

    @Test func goBackToASessionOpensItAndTogglesToTheSessionItLeft() async {
        let (runner, system) = make()
        let sessions = Sessions()
        sessions.inFront = FrontSession(id: "b", app: Self.terminal)
        runner.returnToSessions(sessions.returns)
        runner.recordReturn(to: .init(bundleId: ghostty.bundleId, pid: 9, windowId: "cg:3", session: "a"))
        #expect(await runner.run(transcript: "go back", places: [], origin: .init(bundleId: ghostty.bundleId, pid: 9, windowId: "cg:3"))
                == .done(summary: "docs", command: "Returns to docs."))
        #expect(sessions.opened == ["a"])
        #expect(system.activatedPids.isEmpty)
        #expect(runner.backTarget == .init(bundleId: ghostty.bundleId, pid: 9, windowId: "cg:3", session: "b"))
    }

    @Test func goBackToASessionThatEndedReturnsToItsWindow() async {
        let (runner, system) = make()
        let sessions = Sessions()
        sessions.handles = [:]
        runner.returnToSessions(sessions.returns)
        runner.recordReturn(to: .init(bundleId: textEdit.bundleId, session: "a"))
        #expect(await runner.run(transcript: "go back", places: [], origin: .init(bundleId: ghostty.bundleId))
                == .done(summary: "TextEdit", command: "Returns to TextEdit."))
        #expect(sessions.opened.isEmpty)
        #expect(system.activatedPids == [system.runningPid(bundleId: textEdit.bundleId)])
    }

    @Test func goBackToASessionWhoseTabWasNotSelectedKeepsTheDestination() async {
        let (runner, _) = make()
        let sessions = Sessions()
        sessions.result = .app("Ghostty")
        runner.returnToSessions(sessions.returns)
        let destination = VoiceCommandOrigin(bundleId: ghostty.bundleId, session: "a")
        runner.recordReturn(to: destination)
        #expect(await runner.run(transcript: "go back", places: [], origin: .init(bundleId: textEdit.bundleId))
                == .failed(message: "Brought Ghostty forward; docs\u{2019}s tab not found", command: "Returns to docs."))
        #expect(runner.backTarget == destination)
    }

    @Test func goBackToASessionNothingCouldShowReturnsToItsWindow() async {
        let (runner, system) = make()
        let sessions = Sessions()
        sessions.result = .none
        runner.returnToSessions(sessions.returns)
        runner.recordReturn(to: .init(bundleId: textEdit.bundleId, session: "a"))
        #expect(await runner.run(transcript: "go back", places: [], origin: .init(bundleId: ghostty.bundleId))
                == .done(summary: "TextEdit", command: "Returns to TextEdit."))
        #expect(system.activatedPids == [system.runningPid(bundleId: textEdit.bundleId)])
    }

    @Test func withoutSessionSupportASessionDestinationReturnsToItsWindow() async {
        let (runner, system) = make()
        runner.recordReturn(to: .init(bundleId: textEdit.bundleId, session: "a"))
        #expect(await runner.run(transcript: "go back", places: [], origin: .init(bundleId: ghostty.bundleId))
                == .done(summary: "TextEdit", command: "Returns to TextEdit."))
        #expect(system.activatedPids == [system.runningPid(bundleId: textEdit.bundleId)])
    }

    @Test func goBackWithNothingToReturnToFails() async {
        let (runner, system) = make()
        #expect(await runner.run(transcript: "go back", places: [], origin: .init(bundleId: textEdit.bundleId))
                == .failed(message: "Nothing to go back to."))
        #expect(system.opened.isEmpty)
    }

    @Test func goBackToAnAppThatQuitFails() async {
        let (runner, system) = make()
        _ = await runner.run(transcript: "switch to ghostty", places: [], origin: .init(bundleId: textEdit.bundleId))
        system.running.removeAll { $0 == textEdit }
        #expect(await runner.run(transcript: "go back", places: [], origin: nil) == .failed(message: "Nothing to go back to."))
    }

    @Test func ownAppIsNeverAnOrigin() async {
        let (runner, system) = make()
        _ = await runner.run(transcript: "switch to ghostty", places: [], origin: .init(bundleId: "com.keyscribe.app.dev"))
        #expect(await runner.run(transcript: "go back", places: [], origin: nil) == .failed(message: "Nothing to go back to."))
        #expect(system.activatedPids == [system.runningPid(bundleId: ghostty.bundleId)])
    }

    @Test func aFailedCommandDoesNotMoveTheBackTarget() async {
        let (runner, system) = make()
        _ = await runner.run(transcript: "switch to ghostty", places: [], origin: .init(bundleId: textEdit.bundleId))
        _ = await runner.run(transcript: "switch to banana", places: [], origin: .init(bundleId: ghostty.bundleId))
        #expect(runner.backTarget == .init(bundleId: textEdit.bundleId))
        system.openSucceeds = false
        _ = await runner.run(transcript: "switch to chrome", places: [], origin: .init(bundleId: ghostty.bundleId))
        #expect(runner.backTarget == .init(bundleId: textEdit.bundleId))
    }

    @Test func aURLPlaceFocusesAnOpenTab() async {
        let (runner, system) = make()
        let tab = VoiceCommandCatalog.Tab(browserBundleId: chrome.bundleId, window: 1, tab: 2, url: "https://mail.google.com/mail/u/0/", title: "Inbox")
        system.tabs = [tab]
        #expect(await runner.run(transcript: "switch to gmail", places: [gmail], origin: nil) == .done(summary: "Gmail · Google Chrome", command: "Focuses the open tab \u{201C}Inbox\u{201D} in Google Chrome."))
        #expect(system.focused == [tab])
        #expect(system.opened.isEmpty)
        #expect(system.activatedPids == [system.runningPid(bundleId: chrome.bundleId)])
        #expect(system.openedURLs.isEmpty)
    }

    @Test(arguments: [TabFocusResult.focused, .gone])
    func aCommandLostWhileTheTabIsFocusedDoesNothingMore(_ result: TabFocusResult) async {
        let (runner, system) = make()
        system.tabs = [VoiceCommandCatalog.Tab(browserBundleId: chrome.bundleId, window: 1, tab: 1, url: "https://mail.google.com/", title: "Inbox")]
        system.focusResult = result
        var wanted = true
        system.whileFocusing = { wanted = false }
        #expect(await runner.run(transcript: "switch to gmail", places: [gmail], origin: .init(bundleId: textEdit.bundleId),
                                 stillWanted: { wanted }) == .abandoned)
        #expect(system.opened.isEmpty)
        #expect(system.openedURLs.isEmpty)
        #expect(runner.backTarget == nil)
    }

    @Test func tabRevalidationComparesAddressesCaseSensitively() throws {
        func same(_ candidate: String, _ wanted: String) throws -> Bool {
            let source = BrowserScripting.sameURLHandler
                + "return sameURL(\(PinnedAppleScript.literal(candidate)), \(PinnedAppleScript.literal(wanted)))"
            var error: NSDictionary?
            let result = try #require(NSAppleScript(source: source)?.executeAndReturnError(&error))
            #expect(error == nil)
            return result.booleanValue
        }
        #expect(try same("https://example.com/Project?View=All#Top", "https://example.com/Project?View=All#Top"))
        #expect(try !same("https://example.com/project?view=all#top", "https://example.com/Project?View=All#Top"))
    }

    @Test func theFocusScriptLeavesActivationToTheRunner() {
        let tab = VoiceCommandCatalog.Tab(browserBundleId: chrome.bundleId, window: 1, tab: 1, url: "https://mail.google.com/", title: "")
        let source = BrowserScripting.focusSource(tab, selecting: "set active tab index of window w to t")
        #expect(!source.contains("activate"))
        #expect(source.hasPrefix(BrowserScripting.sameURLHandler))
    }

    @Test func aURLPlaceOpensWhenNoTabMatches() async {
        let (runner, system) = make()
        #expect(await runner.run(transcript: "open gmail", places: [gmail], origin: nil) == .done(summary: "Gmail", command: "No open tab matches, so it opens https://mail.google.com/."))
        #expect(system.openedURLs.map(\.0) == ["https://mail.google.com/"])
    }

    @Test func switchingToAURLPlaceWithNoOpenTabOpensNothing() async {
        let (runner, system) = make()
        #expect(await runner.run(transcript: "switch to gmail", places: [gmail], origin: nil)
                == .failed(message: "No matching tab is open. Say \u{201C}open Gmail\u{201D} to open the saved link."))
        #expect(system.openedURLs.isEmpty)
        #expect(system.opened.isEmpty)
    }

    @Test func aTabSearchFocusesTheBestTitleInItsBrowserOnly() async {
        let (runner, system) = make()
        let inbox = VoiceCommandCatalog.Tab(browserBundleId: chrome.bundleId, window: 1, tab: 2, url: "https://mail.google.com/", title: "Inbox - Gmail")
        let other = VoiceCommandCatalog.Tab(browserBundleId: "com.brave.Browser", window: 1, tab: 1, url: "https://x.example/", title: "Gmail")
        system.tabs = [other, inbox]
        let search = VoiceCommandPlace(name: "Chrome", target: .tabSearch, browser: chrome.bundleId)
        #expect(await runner.run(transcript: "switch to chrome gmail", places: [search], origin: nil)
                == .done(summary: "Inbox - Gmail · Google Chrome", command: "Focuses the open tab \u{201C}Inbox - Gmail\u{201D} in Google Chrome."))
        #expect(system.tabReads == [chrome.bundleId])
        #expect(system.focused == [inbox])
        #expect(system.opened.isEmpty)
        #expect(system.activatedPids == [system.runningPid(bundleId: chrome.bundleId)])
    }

    @Test func aSavedPlaceOpensAfterOpen() async {
        let (runner, system) = make()
        let editor = VoiceCommandPlace(name: "Editor", target: .app(bundleId: textEdit.bundleId))
        #expect(await runner.run(transcript: "Open editor.", places: [editor], origin: nil)
                == .done(summary: "Editor", command: "Brings TextEdit to the front, opening it if needed."))
        #expect(system.opened == [textEdit.bundleId])
    }

    @Test func anAppLinkPlaceOpensInItsAppWithoutReadingTabs() async {
        let (runner, system) = make()
        system.defaultBrowsers["slack"] = "com.example.chat"
        let channel = VoiceCommandPlace(name: "Web Hooks", target: .url("slack://channel?team=T1&id=C1"))
        #expect(await runner.run(transcript: "open web hooks", places: [channel], origin: nil)
                == .done(summary: "Web Hooks", command: "Opens slack://channel?team=T1&id=C1 in the app that handles it."))
        #expect(system.openedURLs.map(\.0) == ["slack://channel?team=T1&id=C1"])
        #expect(system.openedURLs.map(\.1) == [nil])
        #expect(system.tabReads.isEmpty)
    }

    @Test func anAppLinkNoInstalledAppHandlesFailsWithoutOpening() async {
        let (runner, system) = make()
        let channel = VoiceCommandPlace(name: "Web Hooks", target: .url("slack://channel?team=T1&id=C1"))
        guard case .failed(let message, _, _, _) = await runner.run(transcript: "open web hooks", places: [channel], origin: nil) else {
            Issue.record("expected a failure"); return
        }
        #expect(message == "No app on this Mac opens slack: links.")
        #expect(system.openedURLs.isEmpty)
    }

    @Test func aTabThatCannotBeFocusedFallsBackToOpening() async {
        let (runner, system) = make()
        system.tabs = [VoiceCommandCatalog.Tab(browserBundleId: chrome.bundleId, window: 1, tab: 1, url: "https://mail.google.com/", title: "Inbox")]
        system.focusResult = .gone
        #expect(await runner.run(transcript: "open gmail", places: [gmail], origin: nil)
                == .done(summary: "Gmail · Google Chrome", command: "No open tab matches, so it opens https://mail.google.com/."))
        #expect(system.openedURLs.map(\.0) == ["https://mail.google.com/"])
    }

    @Test func switchingToATabThatClosedOpensNothing() async {
        let (runner, system) = make()
        system.tabs = [VoiceCommandCatalog.Tab(browserBundleId: chrome.bundleId, window: 1, tab: 1, url: "https://mail.google.com/", title: "Inbox")]
        system.focusResult = .gone
        #expect(await runner.run(transcript: "switch to gmail", places: [gmail], origin: nil)
                == .failed(message: "No matching tab is open. Say \u{201C}open Gmail\u{201D} to open the saved link.",
                           command: "Focuses the open tab \u{201C}Inbox\u{201D} in Google Chrome."))
        #expect(system.openedURLs.isEmpty)
        #expect(system.opened.isEmpty)
    }

    @Test func aBrowserThatDoesNotAnswerGetsNoCompetingOpen() async {
        let (runner, system) = make()
        system.tabs = [VoiceCommandCatalog.Tab(browserBundleId: chrome.bundleId, window: 1, tab: 1, url: "https://mail.google.com/", title: "Inbox")]
        system.focusResult = .noResponse
        #expect(await runner.run(transcript: "switch to gmail", places: [gmail], origin: .init(bundleId: textEdit.bundleId))
                == .failed(message: "Google Chrome did not respond, so Gmail was not opened again.",
                           command: "Focuses the open tab \u{201C}Inbox\u{201D} in Google Chrome."))
        #expect(system.openedURLs.isEmpty)
        #expect(runner.backTarget == nil)
    }

    @Test func tabsThatCouldNotBeReadOpenNothing() async {
        let (runner, system) = make()
        system.tabsUnreadable = true
        #expect(await runner.run(transcript: "switch to gmail", places: [gmail], origin: nil)
                == .failed(message: "The browser did not list its open tabs, so no tab was opened."))
        #expect(system.openedURLs.isEmpty)
    }

    @Test func aBrowserThatRefusedControlOpensNoDuplicateTab() async {
        let (runner, system) = make()
        system.refused = [chrome.bundleId]
        #expect(await runner.run(transcript: "open gmail", places: [gmail], origin: nil)
                == .failed(message: "\(Branding.appName) is not allowed to control Google Chrome, so nothing was opened. Allow it in System Settings \u{2192} Privacy & Security \u{2192} Automation.",
                           action: .openAutomationSettings))
        #expect(system.openedURLs.isEmpty)
    }

    @Test func aRefusalFromABrowserThatWouldNotOpenThePlaceIsIgnored() async {
        let (runner, system) = make()
        system.refused = ["com.apple.Safari"]
        #expect(await runner.run(transcript: "open gmail", places: [gmail], origin: nil)
                == .done(summary: "Gmail", command: "No open tab matches, so it opens https://mail.google.com/."))
        #expect(system.openedURLs.map(\.0) == ["https://mail.google.com/"])
    }

    @Test func aRefusalIsCheckedAgainstTheBrowserThatOpensThatAddress() async {
        let (runner, system) = make()
        let plain = VoiceCommandPlace(name: "Wiki", target: .url("http://wiki.example/"))
        system.defaultBrowsers = ["https": "com.google.Chrome", "http": "com.apple.Safari"]
        system.refused = [chrome.bundleId]
        #expect(await runner.run(transcript: "open wiki", places: [plain], origin: nil)
                == .done(summary: "Wiki", command: "No open tab matches, so it opens http://wiki.example/."))
        #expect(system.defaultBrowserQueries == ["http://wiki.example/"])
    }

    @Test(arguments: [nil, "com.google.Chrome"])
    func aBrowserWhoseTabsCouldNotBeListedOpensNoDuplicate(browser: String?) async {
        let (runner, system) = make()
        let place = VoiceCommandPlace(name: "Gmail", target: .url("https://mail.google.com/"), browser: browser)
        system.unavailable = [chrome.bundleId]
        #expect(await runner.run(transcript: "open gmail", places: [place], origin: nil)
                == .failed(message: "Google Chrome did not list its open tabs, so no tab was opened."))
        #expect(system.openedURLs.isEmpty)
    }

    @Test func aScriptRetryStopsOnceTheCommandHasGivenUp() {
        var current = true
        var tried: [String] = []
        let answer: Int? = BrowserScripting.firstAnswer(["first", "retry"], isCurrent: { current }) { source in
            tried.append(source)
            current = false
            return nil
        }
        #expect(answer == nil)
        #expect(tried == ["first"])
    }

    @Test func onlyAppsWhoseScriptingDictionaryHasTabsAreAskedForTabs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("keyscribe-sdef-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func makeApp(_ name: String, sdef: String?) throws -> URL {
            let app = root.appendingPathComponent("\(name).app")
            let resources = app.appendingPathComponent("Contents/Resources")
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            var plist: [String: String] = ["CFBundleIdentifier": "test.\(name)", "CFBundlePackageType": "APPL"]
            if let sdef {
                plist["OSAScriptingDefinition"] = "\(name).sdef"
                try sdef.write(to: resources.appendingPathComponent("\(name).sdef"), atomically: true, encoding: .utf8)
            }
            try (plist as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"))
            return app
        }
        let browser = try makeApp("Browser", sdef: #"<dictionary><suite name="S"><class name="tab" code="Ctab"/></suite></dictionary>"#)
        let reordered = try makeApp("Reordered", sdef: #"<dictionary><suite name="S"><class code="Ctab" name="tab"/></suite></dictionary>"#)
        let wrapped = try makeApp("Wrapped", sdef: "<dictionary>\n<suite name=\"S\">\n<class\n    name = \"tab\"\n    code=\"Ctab\"/>\n</suite>\n</dictionary>")
        let tabsOnly = try makeApp("TabsOnly", sdef: #"<dictionary><suite name="tab"><class name="tabs" code="Ctbs"/></suite></dictionary>"#)
        let automation = try makeApp("Automation", sdef: #"<dictionary><suite name="S"><command name="execute"/></suite></dictionary>"#)
        let unscriptable = try makeApp("Plain", sdef: nil)
        #expect(LiveVoiceCommandSystem.hasScriptableTabs(browser))
        #expect(LiveVoiceCommandSystem.hasScriptableTabs(reordered))
        #expect(LiveVoiceCommandSystem.hasScriptableTabs(wrapped))
        #expect(!LiveVoiceCommandSystem.hasScriptableTabs(tabsOnly))
        #expect(!LiveVoiceCommandSystem.hasScriptableTabs(automation))
        #expect(!LiveVoiceCommandSystem.hasScriptableTabs(unscriptable))
    }

    @Test func aHungBrowserDoesNotHoldBackAnotherBrowser() async {
        let tab = VoiceCommandCatalog.Tab(browserBundleId: "b", window: 1, tab: 1, url: "https://b.example/", title: "B")
        let system = LiveVoiceCommandSystem(roots: [], handlers: { [] })
        let (started, signal) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let reply: @Sendable (String, () -> Bool) -> BrowserTabsReply = { browser, _ in
            if browser == "a" {
                signal.yield()
                signal.finish()
                release.wait()
                return .tabs([])
            }
            return .tabs([tab])
        }
        let any = Task { await system.collectTabs(.init(readable: ["a", "b"]), read: reply) }
        for await _ in started { break }
        let b = await system.collectTabs(.init(readable: ["b"]), read: reply)
        #expect(b == TabRead(tabs: [tab]))
        #expect(await any.value == TabRead(tabs: [tab], unavailable: ["a"]))
    }

    @Test func eachBrowserKeepsItsOwnReadOutcomeAfterConsent() async {
        let tab = VoiceCommandCatalog.Tab(browserBundleId: "a", window: 1, tab: 1, url: "https://a.example/", title: "A")
        let consent = await AutomationConsent.settle(
            ["a", "b", "c", "d", "e"], queue: DeadlineQueue(label: "test.browser-consent"),
            verdict: { browser, asking in
                switch browser {
                case "a": asking ? .allowed : .needsAsking
                case "d": .denied
                case "e": .needsAsking
                default: .allowed
                }
            })
        let system = LiveVoiceCommandSystem(roots: [], handlers: { [] })
        let read = await system.collectTabs(consent) { browser, _ in
            switch browser {
            case "a": return .tabs([tab])
            case "b": return .refused
            case "c": return .unavailable
            default:
                Issue.record("Read tabs without consent from \(browser)")
                return .tabs([])
            }
        }
        #expect(read == TabRead(tabs: [tab], refused: ["b", "d"], unavailable: ["c"], unanswered: ["e"]))
    }

    @Test func eitherNameOfAnAppReachesItRunningOrNotWithoutReadingWindows() async {
        let code = VoiceCommandCatalog.App(
            name: "Visual Studio Code", bundleId: "com.microsoft.VSCode", spokenNames: ["Visual Studio Code", "Code"])
        let done = VoiceCommandOutcome.done(
            summary: "Visual Studio Code", command: "Brings Visual Studio Code to the front, opening it if needed.")
        for running in [true, false] {
            let (runner, system) = make()
            system.installed = [running ? VoiceCommandCatalog.App(name: "Code Copy", bundleId: code.bundleId) : code]
            system.running = running ? [code] : []
            for name in ["code", "visual studio code"] {
                #expect(await runner.run(transcript: "open \(name)", places: [], origin: nil) == done)
            }
            #expect(system.windowReads == 0)
        }
    }

    @Test func installedAppsIncludeOneLevelOfAppFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("keyscribe-apps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func makeApp(_ path: String, id: String) throws {
            let contents = root.appendingPathComponent(path).appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist: NSDictionary = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
            try plist.write(to: contents.appendingPathComponent("Info.plist"))
        }
        try makeApp("Top.app", id: "test.top")
        try makeApp("Developer Tools/Nested.app", id: "test.nested")
        try makeApp("Developer Tools/Deeper/TooDeep.app", id: "test.deep")
        try makeApp("Top.app/Contents/Helpers/Helper.app", id: "test.helper")
        let found = LiveVoiceCommandSystem.scanInstalledApps(in: [root], excluding: nil)
        #expect(found.map(\.bundleId) == ["test.nested", "test.top"])
    }

    @Test func aBrowserScopedPlaceReadsOnlyThatBrowser() async {
        let (runner, system) = make()
        let safariMail = VoiceCommandPlace(name: "Gmail", target: .url("https://mail.google.com/"), browser: "com.apple.Safari")
        _ = await runner.run(transcript: "switch to gmail", places: [safariMail], origin: nil)
        #expect(system.tabReads == ["com.apple.Safari"])
    }

    @Test func aChosenBrowserThatIsMissingIsNeverSwappedForAnother() async {
        let (runner, system) = make()
        let safariMail = VoiceCommandPlace(name: "Gmail", target: .url("https://mail.google.com/"), browser: "com.apple.Safari")
        system.notInstalled = ["com.apple.Safari"]
        #expect(await runner.run(transcript: "open gmail", places: [safariMail], origin: nil)
                == .failed(message: "The browser chosen for Gmail is not installed."))
        #expect(system.openedURLs.isEmpty)
    }

    @Test func aCommandNoLongerWantedRunsNothing() async {
        let (runner, system) = make()
        #expect(await runner.run(transcript: "switch to ghostty", places: [], origin: nil, stillWanted: { false }) == .abandoned)
        #expect(system.opened.isEmpty)
    }

    @Test func phrasesTheGrammarSettlesNeverScanInstalledApps() async {
        let (runner, system) = make()
        _ = await runner.run(transcript: "hello", places: [], origin: nil)
        _ = await runner.run(transcript: "go back", places: [], origin: nil)
        #expect(system.installedScans == 0)
    }

    @Test(arguments: ["cancel", "Never mind.", "please cancel"])
    func cancelAloneRunsNothing(transcript: String) async {
        let (runner, system) = make()
        let note = VoiceCommandScript(name: "Cancel", run: ["/bin/cancel"])
        #expect(await runner.run(transcript: transcript, places: [gmail], scripts: [note], origin: nil) == .cancelled)
        #expect(system.scriptRuns.isEmpty)
        #expect(system.opened.isEmpty)
    }

    @Test func aSavedNameAloneTeachesItsVerbAndRunsNothing() async {
        let (runner, system) = make()
        let note = VoiceCommandScript(name: "New note", run: ["/bin/note", "{text}"])
        #expect(await runner.run(transcript: "new note buy milk", places: [], scripts: [note], origin: nil)
                == .failed(message: "Say \u{201C}run new note buy milk\u{201D} to run it."))
        #expect(await runner.run(transcript: "Gmail.", places: [gmail], origin: nil)
                == .failed(message: "Say \u{201C}open gmail\u{201D} to open it."))
        #expect(system.scriptRuns.isEmpty)
        #expect(system.opened.isEmpty)
        #expect(system.installedScans == 0)
    }

    @Test func failuresExplainThemselves() async {
        let (runner, _) = make()
        #expect(await runner.run(transcript: "hello", places: [], origin: nil)
                == .failed(message: "Not a command. Say \u{201C}open\u{201D} an app or place, \u{201C}switch to\u{201D} one that\u{2019}s already open, \u{201C}run\u{201D} a script or shortcut, or \u{201C}go back\u{201D}.",
                           kind: .unrecognizedCommand))
        #expect(await runner.run(transcript: "switch to banana", places: [], origin: nil)
                == .failed(message: "No matching app, place, or window found for \u{201C}banana\u{201D}.", kind: .nothingMatched))
    }

    @Test func onlyAGrammarMissIsMarkedUnrecognizedAndOnlyAMissMatchedNothing() async {
        let (runner, system) = make()
        guard case .failed(_, _, _, let kind) = await runner.run(.notACommand, origin: nil) else {
            Issue.record("expected a failure"); return
        }
        #expect(kind == .unrecognizedCommand)
        guard case .failed(_, _, _, let other) = await runner.run(transcript: "switch to banana", places: [], origin: nil) else {
            Issue.record("expected a failure"); return
        }
        #expect(other == .nothingMatched)
        system.openSucceeds = false
        guard case .failed(_, _, _, let failedToOpen) = await runner.run(transcript: "switch to chrome", places: [], origin: nil) else {
            Issue.record("expected a failure"); return
        }
        #expect(failedToOpen == .other)
    }

    @Test func anAppThatWillNotOpenFails() async {
        let (runner, system) = make()
        system.openSucceeds = false
        #expect(await runner.run(transcript: "open chrome", places: [], origin: nil)
                == .failed(message: "Could not switch to Google Chrome.",
                           command: "Brings Google Chrome to the front, opening it if needed."))
        #expect(await runner.run(transcript: "switch to chrome", places: [], origin: nil)
                == .failed(message: "Could not switch to Google Chrome.", command: "Brings Google Chrome to the front."))
    }

    private let deploy = VoiceCommandScript(name: "Deploy", run: ["~/bin/deploy", "--env", "{text}"])

    @Test func aScriptRunsWithTheSpokenTextAsOneArgument() async {
        let (runner, system) = make()
        #expect(await runner.run(transcript: "Run deploy staging two.", places: [], scripts: [deploy], origin: nil)
            == .done(summary: "Deploy", command: "~/bin/deploy --env 'staging two'"))
        #expect(system.scriptRuns.map(\.program) == ["~/bin/deploy"])
        #expect(system.scriptRuns.map(\.arguments) == [["--env", "staging two"]])
        #expect(system.installedScans == 0)
        #expect(system.opened.isEmpty)
    }

    private func failureMessage(_ outcome: VoiceCommandOutcome) -> String? {
        if case .failed(let message, _, _, _) = outcome { return message }
        return nil
    }

    @Test func anInterpreterGivenTheTextIsRefusedWhenInvokedWhileOtherActionsStillRun() async {
        let (runner, system) = make()
        let shell = VoiceCommandScript(name: "Shell", run: ["/usr/bin/nice", "/bin/sh", "-c", "{text}"])
        let outcome = await runner.run(transcript: "run shell ls", places: [], scripts: [shell, deploy], origin: nil)
        #expect(failureMessage(outcome) == "Shell was not run. With {text}, “sh” could run spoken words as code. "
            + "Put the logic in an executable script file and choose that file instead.")
        #expect(system.scriptRuns.isEmpty)
        #expect(await runner.run(transcript: "run deploy prod", places: [], scripts: [shell, deploy], origin: nil)
            == .done(summary: "Deploy", command: "~/bin/deploy --env prod"))
    }

    @Test func aSymlinkToAnInterpreterIsRefusedAtLaunch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keyscribe-symlink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let link = dir.appendingPathComponent("helper")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/bin/zsh"))
        let (runner, system) = make()
        let helper = VoiceCommandScript(name: "Helper", run: [link.path, "-c", "{text}"])
        let outcome = await runner.run(transcript: "run helper ls", places: [], scripts: [helper], origin: nil)
        #expect(failureMessage(outcome)?.hasPrefix("Helper was not run. With {text}, “zsh”") == true)
        #expect(system.scriptRuns.isEmpty)
    }

    @Test func aScriptThatIsStillRunningIsReportedAsStarted() async {
        let (runner, system) = make()
        system.scriptResult = .stillRunning
        #expect(await runner.run(transcript: "run deploy prod", places: [], scripts: [deploy], origin: nil)
            == .started(summary: "Deploy", command: "~/bin/deploy --env prod"))
    }

    @Test func aStartedScriptReportsHowItLaterFinished() async {
        let (runner, system) = make()
        system.scriptResult = .stillRunning
        var late: [VoiceCommandOutcome] = []
        _ = await runner.run(
            transcript: "run deploy prod", places: [], scripts: [deploy], origin: nil, onLateResult: { late.append($0) })
        system.finishLate?(.finished(status: 3, lastError: "timed out"))
        #expect(late == [.failed(message: "Deploy failed (exit 3): timed out", command: "~/bin/deploy --env prod")])
    }

    private let journal = VoiceCommandScript(
        name: "Journal", shortcut: VoiceCommandShortcut(name: "Journal Entry", identifier: "6E98", input: "{text}"))

    @Test func aShortcutRunsByIdentifierWithTheSpokenTextAsInput() async {
        let (runner, system) = make()
        #expect(await runner.run(transcript: "run journal buy milk", places: [], scripts: [journal], origin: nil)
            == .done(summary: "Journal",
                     command: "Runs the shortcut \u{201C}Journal Entry\u{201D} with \u{201C}buy milk\u{201D} as its input."))
        #expect(system.shortcutRuns.map(\.target) == ["6E98"])
        #expect(system.shortcutRuns.map(\.input) == ["buy milk"])
        #expect(system.scriptRuns.isEmpty)
    }

    @Test func aFailingShortcutReportsItsErrorWithoutAnExitStatus() async {
        let (runner, system) = make()
        system.scriptResult = .finished(status: 1, lastError: "Error: The shortcut could not be found.")
        #expect(await runner.run(transcript: "run journal buy milk", places: [], scripts: [journal], origin: nil)
            == .failed(message: "Journal failed: Error: The shortcut could not be found.",
                       command: "Runs the shortcut \u{201C}Journal Entry\u{201D} with \u{201C}buy milk\u{201D} as its input."))
    }

    @Test func aFailingScriptReportsItsExitStatusAndLastErrorLine() async {
        let (runner, system) = make()
        system.scriptResult = .finished(status: 2, lastError: "no such environment")
        #expect(await runner.run(transcript: "run deploy prod", places: [], scripts: [deploy], origin: nil)
            == .failed(message: "Deploy failed (exit 2): no such environment", command: "~/bin/deploy --env prod"))
        system.scriptResult = .finished(status: 1, lastError: nil)
        #expect(await runner.run(transcript: "run deploy prod", places: [], scripts: [deploy], origin: nil)
            == .failed(message: "Deploy failed (exit 1).", command: "~/bin/deploy --env prod"))
    }

    @Test func aMissingProgramIsNamed() async {
        let (runner, system) = make()
        system.scriptResult = .notRunnable
        #expect(await runner.run(transcript: "run deploy prod", places: [], scripts: [deploy], origin: nil)
            == .failed(
                message: "~/bin/deploy is not a program that can be run. Check the path, and that the file is executable.",
                command: "~/bin/deploy --env prod"))
    }

    @Test func aScriptWithoutItsTextDoesNotRun() async {
        let (runner, system) = make()
        #expect(await runner.run(transcript: "run deploy", places: [], scripts: [deploy], origin: nil)
            == .failed(message: "Say what to pass to Deploy after its name."))
        #expect(system.scriptRuns.isEmpty)
    }

    @Test func anAbandonedCommandNeverRunsTheScript() async {
        let (runner, system) = make()
        #expect(await runner.run(transcript: "run deploy prod", places: [], scripts: [deploy], origin: nil, stillWanted: { false })
            == .abandoned)
        #expect(system.scriptRuns.isEmpty)
    }

    @Test func aScriptDoesNotMoveTheBackTarget() async {
        let (runner, _) = make()
        _ = await runner.run(transcript: "switch to ghostty", places: [], origin: .init(bundleId: textEdit.bundleId))
        _ = await runner.run(transcript: "run deploy prod", places: [], scripts: [deploy], origin: .init(bundleId: ghostty.bundleId))
        #expect(runner.backTarget == .init(bundleId: textEdit.bundleId))
    }

    @Test func anUnknownRunTargetNeverSearchesOrOpensApps() async {
        let (runner, system) = make()
        #expect(await runner.run(transcript: "run ghostty", places: [], scripts: [deploy], origin: nil)
            == .failed(message: "No script or shortcut is called \u{201C}ghostty\u{201D}.", kind: .nothingMatched))
        #expect(system.installedScans == 0)
        #expect(system.opened.isEmpty)
        #expect(system.scriptRuns.isEmpty)
    }
}
