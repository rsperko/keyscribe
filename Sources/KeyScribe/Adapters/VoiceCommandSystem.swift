import AppKit
import ApplicationServices
import Carbon
import KeyScribeKit
import OSAKit

struct VoiceCommandOrigin: Equatable, Sendable {
    let bundleId: String
    var pid: Int32?
    var windowId: String?
    var session: String?

    init(bundleId: String, pid: Int32? = nil, windowId: String? = nil, session: String? = nil) {
        self.bundleId = bundleId
        self.pid = pid
        self.windowId = windowId.flatMap { $0.hasPrefix("cg:") ? $0 : nil }
        self.session = session
    }

    func leaving(_ shown: FrontSession?) -> VoiceCommandOrigin {
        var origin = self
        origin.session = nil
        guard let shown, shown.app.bundle == bundleId, pid.map({ Int($0) == shown.app.pid }) ?? true else { return origin }
        if let windowId, shown.app.window != windowId { return origin }
        origin.session = shown.id
        return origin
    }
}

struct SessionReturns {
    var inFront: @MainActor () async -> FrontSession?
    var open: @MainActor (String, _ stillWanted: @escaping @MainActor @Sendable () -> Bool) async -> AgentFocusResult
    var handle: @MainActor (String) -> String?
    var replay: @MainActor (_ whole: Bool) -> SpokenResultOutput.Replay = { _ in .nothingHeard }
    var keepReply: @MainActor () -> KeptReply = { .nothingHeard }

    enum KeptReply: Equatable { case kept(String), reportOnly(String), notSaved(String), nothingHeard, failed }
}

enum VoiceCommandFailureKind: Equatable, Sendable {
    case unrecognizedCommand
    case nothingMatched
    case other
}

enum VoiceCommandRetryReason: Equatable, Sendable {
    case unrecognizedAnswer
    case invalidSelection
}

enum VoiceCommandOutcome: Equatable, Sendable {
    case done(summary: String, command: String, report: ScriptReport.Message? = nil)
    case started(summary: String, command: String)
    case failed(message: String, command: String? = nil, action: HUDErrorAction? = nil, kind: VoiceCommandFailureKind = .other)
    case needsChoice(VoiceCommandPendingChoice)
    case cancelled
    case abandoned
}

struct VoiceCommandChoiceRow: Equatable, Sendable {
    let number: Int
    let name: String
    let detail: String
    let identity: String
}

struct VoiceCommandPendingChoice: Equatable, Sendable {
    let id: Int
    let choice: VoiceCommandChoice
    let request: String
    let origin: VoiceCommandOrigin?
    let rows: [VoiceCommandChoiceRow]
    let places: [VoiceCommandPlace]
    let scripts: [VoiceCommandScript]
}

struct VoiceCommandSelection: Equatable, Sendable {
    let name: String
    let request: String
    let outcome: VoiceCommandOutcome
}

enum VoiceCommandAnswer: Equatable, Sendable {
    case selected(VoiceCommandSelection)
    case cancelled(request: String)
    case retry(message: String, reason: VoiceCommandRetryReason)
    case command(VoiceCommandOutcome)
}

struct TabRead: Equatable, Sendable {
    var tabs: [VoiceCommandCatalog.Tab]
    var refused: [String] = []
    var unavailable: [String] = []
    var unanswered: [String] = []

    func problem(in browser: String?) -> VoiceCommandResolution? {
        if let refused = refused.first(where: { browser == nil || $0 == browser }) { return .browserNotAllowed(refused) }
        if let unanswered = unanswered.first(where: { browser == nil || $0 == browser }) { return .browserAwaitingPermission(unanswered) }
        if let unavailable = unavailable.first(where: { browser == nil || $0 == browser }) { return .needsTabs(browser: unavailable) }
        return nil
    }
}

enum BrowserTabsReply: Equatable, Sendable {
    case tabs([VoiceCommandCatalog.Tab])
    case refused
    case unavailable
}

struct ScriptError: Equatable, Sendable, ExpressibleByStringLiteral {
    var line: String
    var blocksAutomation = false

    init(line: String, blocksAutomation: Bool = false) {
        self.line = line
        self.blocksAutomation = blocksAutomation
    }

    init(stringLiteral line: String) {
        self.line = line
    }
}

enum ScriptRun: Equatable, Sendable {
    case finished(status: Int32, lastError: ScriptError?, report: ScriptReport = ScriptReport())
    case stillRunning
    case notRunnable
    case couldNotStart(String)
}

enum SidebarRead: Equatable, Sendable {
    case listing(SidebarListing)
    case unreadable(SidebarProblem)
}

enum SidebarOpenResult: Equatable, Sendable {
    case opened
    case unconfirmed
    case gone
    case noResponse
}

enum TabFocusResult: Equatable, Sendable {
    case focused
    case gone
    case noResponse
}

@MainActor
protocol VoiceCommandSystem: AnyObject {
    var ownBundleId: String? { get }
    func defaultBrowserId(for url: String) -> String?
    func runningApps() -> [VoiceCommandCatalog.App]
    func installedApps() async -> [VoiceCommandCatalog.App]
    func browserTabs(in browser: String?) async -> TabRead?
    func tabBrowsers() async -> Set<String>
    func appName(forBundleId bundleId: String) -> String?
    func isRunning(bundleId: String) -> Bool
    func runningPid(bundleId: String) -> Int32?
    func isInstalled(bundleId: String) -> Bool
    func openApp(bundleId: String) async -> Bool
    func focusTab(_ tab: VoiceCommandCatalog.Tab) async -> TabFocusResult
    func sidebarItems(in bundleId: String) async -> SidebarRead
    func openSidebarItem(_ item: VoiceCommandCatalog.SidebarItem) async -> SidebarOpenResult
    func windows() async -> VoiceCommandCatalog.WindowScan
    func focusWindow(_ window: VoiceCommandCatalog.Window, stillWanted: @escaping @MainActor () -> Bool) async -> WindowFocusResult
    func isRunning(pid: Int32, bundleId: String) -> Bool
    func activate(pid: Int32) -> Bool
    func openURL(_ url: String, browser: String?) async -> Bool
    func runScript(
        _ script: VoiceCommandScript, arguments: [String], choice: String?, capture: ScriptOutputCapture?,
        onLateFinish: @escaping @MainActor (ScriptRun) -> Void
    ) async -> ScriptRun
}

enum VoiceCommandProgress: Equatable, Sendable {
    case opening(String)
    case looking(String)

    var text: String {
        switch self {
        case .opening(let app): "Opening \(app)\u{2026}"
        case .looking(let app): "Looking in \(app)\u{2026}"
        }
    }
}

@MainActor
protocol VoiceCommandRunning: AnyObject {
    var onProgress: (@MainActor (VoiceCommandProgress) -> Void)? { get set }
    func run(
        transcript: String, places: [VoiceCommandPlace], scripts: [VoiceCommandScript], origin: VoiceCommandOrigin?,
        stillWanted: @escaping @MainActor () -> Bool, onLateResult: @escaping @MainActor (VoiceCommandOutcome) -> Void
    ) async -> VoiceCommandOutcome
    var pendingChoice: VoiceCommandPendingChoice? { get }
    func recordReturn(to origin: VoiceCommandOrigin)
    func returnToSessions(_ sessions: SessionReturns?)
    func claimChoice() -> Int?
    func resumeChoice(_ id: Int) -> Bool
    func choiceSecondsLeft(_ id: Int) -> Double?
    func expireChoice(_ id: Int) -> Bool
    func dismissChoice(_ id: Int?)
    func takeChoice(_ id: Int) -> VoiceCommandPendingChoice?
    func answer(
        _ transcript: String, choice id: Int, places: [VoiceCommandPlace], scripts: [VoiceCommandScript],
        origin: VoiceCommandOrigin?, stillWanted: @escaping @MainActor () -> Bool,
        onLateResult: @escaping @MainActor (VoiceCommandOutcome) -> Void
    ) async -> VoiceCommandAnswer
    func runChoice(
        _ pending: VoiceCommandPendingChoice, candidate identity: String, places: [VoiceCommandPlace],
        scripts: [VoiceCommandScript], stillWanted: @escaping @MainActor () -> Bool,
        onLateResult: @escaping @MainActor (VoiceCommandOutcome) -> Void
    ) async -> VoiceCommandSelection?
    func runningTabBrowser() async -> String?
}

extension VoiceCommandRunning {
    func runningTabBrowser() async -> String? { nil }
    var pendingChoice: VoiceCommandPendingChoice? { nil }
    func recordReturn(to origin: VoiceCommandOrigin) {}
    func returnToSessions(_ sessions: SessionReturns?) {}
    func claimChoice() -> Int? { nil }
    func resumeChoice(_ id: Int) -> Bool { false }
    func choiceSecondsLeft(_ id: Int) -> Double? { nil }
    func expireChoice(_ id: Int) -> Bool { false }
    func dismissChoice(_ id: Int?) {}
    func takeChoice(_ id: Int) -> VoiceCommandPendingChoice? { nil }
    func answer(
        _ transcript: String, choice id: Int, places: [VoiceCommandPlace], scripts: [VoiceCommandScript],
        origin: VoiceCommandOrigin?, stillWanted: @escaping @MainActor () -> Bool,
        onLateResult: @escaping @MainActor (VoiceCommandOutcome) -> Void
    ) async -> VoiceCommandAnswer {
        .command(await run(transcript: transcript, places: places, scripts: scripts, origin: origin,
                           stillWanted: stillWanted, onLateResult: onLateResult))
    }
    func runChoice(
        _ pending: VoiceCommandPendingChoice, candidate identity: String, places: [VoiceCommandPlace],
        scripts: [VoiceCommandScript], stillWanted: @escaping @MainActor () -> Bool,
        onLateResult: @escaping @MainActor (VoiceCommandOutcome) -> Void
    ) async -> VoiceCommandSelection? { nil }
}

@MainActor
final class VoiceCommandRunner: VoiceCommandRunning {
    static let choiceIdleSeconds: Double = 30

    static let launchWaitSeconds: Double = 6
    static let emptySidebarSettleReads = 2
    private static let launchReadInterval: Double = 0.5

    var onProgress: (@MainActor (VoiceCommandProgress) -> Void)?

    private let system: VoiceCommandSystem
    private let findsInApps: @MainActor () -> Bool
    private let isPreview: Bool
    private let scriptCapture: ScriptOutputCapture?
    private let pause: (Double) async -> Void
    private let now: () -> Double
    private let idleSeconds: Double
    private(set) var backTarget: VoiceCommandOrigin?
    private var sessions: SessionReturns?
    private var live: (choice: VoiceCommandPendingChoice, phase: ChoicePhase)?
    private var lastChoiceId = 0

    private enum ChoicePhase: Equatable {
        case waiting(until: Double)
        case answering
    }

    var pendingChoice: VoiceCommandPendingChoice? { live?.choice }

    func runningTabBrowser() async -> String? {
        guard findsInApps() else { return nil }
        let tabBrowsers = await system.tabBrowsers()
        return system.runningApps().first { tabBrowsers.contains($0.bundleId) }?.name
    }

    init(
        system: VoiceCommandSystem = LiveVoiceCommandSystem.shared,
        findsInApps: @escaping @MainActor () -> Bool = { false },
        isPreview: Bool = false,
        scriptCapture: ScriptOutputCapture? = nil,
        pause: @escaping (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
        now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
        idleSeconds: Double = VoiceCommandRunner.choiceIdleSeconds
    ) {
        self.system = system
        self.findsInApps = findsInApps
        self.isPreview = isPreview
        self.scriptCapture = scriptCapture
        self.pause = pause
        self.now = now
        self.idleSeconds = idleSeconds
    }

    func resolve(
        _ transcript: String, places: [VoiceCommandPlace], scripts: [VoiceCommandScript] = [],
        stillWanted: @escaping @MainActor () -> Bool = { true }
    ) async -> VoiceCommandResolution {
        let reach = Self.reach(of: transcript, places: places, scripts: scripts)
        if Self.isSavedPhrase(transcript, places: places, scripts: scripts) {
            let running = reach == .running ? system.runningApps() : []
            return await reading(await catalog(places: places, scripts: scripts, running: running), reach: reach, stillWanted: stillWanted) {
                VoiceCommandResolver.resolve(transcript, catalog: $0)
            }
        }
        let withoutApps = VoiceCommandResolver.resolve(
            transcript, catalog: VoiceCommandCatalog(scripts: scripts, tabs: [], windows: .complete([])))
        guard case .noMatch = withoutApps else { return withoutApps }
        let running = system.runningApps()
        let installed = VoiceCommandCatalog.reconciling(installed: await system.installedApps(), with: running)
        let catalog = await catalog(places: places, scripts: scripts, running: running, installed: installed)
        return await reading(catalog, reach: reach, stillWanted: stillWanted) { VoiceCommandResolver.resolve(transcript, catalog: $0) }
    }

    static func reach(of transcript: String, places: [VoiceCommandPlace], scripts: [VoiceCommandScript]) -> VoiceCommandReach {
        VoiceCommandResolver.reach(transcript, catalog: VoiceCommandCatalog(places: places, scripts: scripts))
    }

    private func catalog(
        places: [VoiceCommandPlace], scripts: [VoiceCommandScript], running: [VoiceCommandCatalog.App] = [],
        installed: [VoiceCommandCatalog.App] = []
    ) async -> VoiceCommandCatalog {
        var catalog = VoiceCommandCatalog(places: places, scripts: scripts, runningApps: running, installedApps: installed)
        catalog.findsInApps = findsInApps()
        if catalog.findsInApps { catalog.tabBrowsers = await system.tabBrowsers() }
        return catalog
    }

    private func reading(
        _ start: VoiceCommandCatalog, reach: VoiceCommandReach, stillWanted: @escaping @MainActor () -> Bool,
        _ resolve: (VoiceCommandCatalog) -> VoiceCommandResolution
    ) async -> VoiceCommandResolution {
        var catalog = start
        var tabRead: TabRead?
        var unopened: String?
        while true {
            let resolution = resolve(catalog)
            switch resolution {
            case .needsWindows where catalog.windows == nil:
                catalog.windows = await system.windows()
            case .needsTabs(let browser) where catalog.tabs == nil:
                if let browser, isPreview, wouldStart(browser, reach: reach) { unopened = browser }
                guard let read = await tabs(in: browser, reach: reach, stillWanted: stillWanted) else { return resolution }
                if let browser, let problem = read.problem(in: browser) { return problem }
                catalog.tabs = read.tabs
                tabRead = read
            case .needsSidebar(let app) where catalog.sidebarItems == nil && !isPreview:
                switch await sidebar(of: app, reach: reach, stillWanted: stillWanted) {
                case .listing(let listing):
                    catalog.sidebarItems = listing.items
                case .unreadable(let problem):
                    return .sidebarUnreadable(app: app, problem)
                }
            default:
                if let tabRead, case .action(.place(_, .openURL(let url, let opener))) = resolution,
                   let destination = opener ?? system.defaultBrowserId(for: url),
                   let problem = tabRead.problem(in: destination) { return problem }
                if case .noTabMatch(let text, let browser?) = resolution, browser == unopened {
                    return .uncheckedUntilOpened(app: browser, find: text)
                }
                switch resolution {
                case .closed(.link(_, checkedTabs: true)), .noTabMatch(_, nil):
                    return tabRead?.problem(in: nil) ?? resolution
                default:
                    return resolution
                }
            }
        }
    }

    // Opening something in an app that is not open starts it, then waits a bounded time for it to fill.
    // A command abandoned meanwhile opens nothing more and stops waiting. A sidebar that stays empty for a
    // few reads is taken as empty rather than as still loading, so it reports what it shows.
    private func sidebar(of app: String, reach: VoiceCommandReach, stillWanted: @escaping @MainActor () -> Bool) async -> SidebarRead {
        let first = await system.sidebarItems(in: app)
        guard case .unreadable(.notRunning) = first, reach == .opening, stillWanted(), await launch(app) else { return first }
        let deadline = now() + Self.launchWaitSeconds
        var empties = 0
        while true {
            await pause(Self.launchReadInterval)
            guard stillWanted() else { return first }
            guard now() < deadline else { break }
            let read = await system.sidebarItems(in: app)
            switch read {
            case .listing(let listing) where !listing.items.isEmpty:
                return read
            case .listing:
                empties += 1
                if empties >= Self.emptySidebarSettleReads { return read }
            case .unreadable(.notRunning), .unreadable(.noSidebar), .unreadable(.windowUnknown):
                empties = 0
            case .unreadable:
                return read
            }
        }
        return .unreadable(.notReady)
    }

    // Reported only once the command is committed to acting, so the progress never covers a cancellable state.
    private func launch(_ app: String) async -> Bool {
        let shown = name(of: app)
        onProgress?(.opening(shown))
        guard await system.openApp(bundleId: app) else { return false }
        onProgress?(.looking(shown))
        return true
    }

    // Only an empty list is worth waiting out while a browser starts; a refusal or a failed read will not change.
    private func tabs(in browser: String?, reach: VoiceCommandReach, stillWanted: @escaping @MainActor () -> Bool) async -> TabRead? {
        guard let browser, !isPreview, wouldStart(browser, reach: reach) else { return await system.browserTabs(in: browser) }
        var read: TabRead? = TabRead(tabs: [])
        guard stillWanted(), await launch(browser) else { return read }
        let deadline = now() + Self.launchWaitSeconds
        while true {
            await pause(Self.launchReadInterval)
            guard stillWanted(), now() < deadline else { break }
            read = await system.browserTabs(in: browser)
            guard let current = read, current.tabs.isEmpty, current.problem(in: browser) == nil else { break }
        }
        return read
    }

    private func wouldStart(_ browser: String, reach: VoiceCommandReach) -> Bool {
        reach == .opening && findsInApps() && !system.isRunning(bundleId: browser)
    }

    nonisolated static func uncheckedMessage(app: String) -> String {
        "\(app) isn\u{2019}t running, so the preview can\u{2019}t check its tabs."
    }

    func run(
        transcript: String, places: [VoiceCommandPlace], scripts: [VoiceCommandScript] = [],
        origin: VoiceCommandOrigin?, stillWanted: @escaping @MainActor () -> Bool = { true },
        onLateResult: @escaping @MainActor (VoiceCommandOutcome) -> Void = { _ in }
    ) async -> VoiceCommandOutcome {
        live = nil
        let resolution = await resolve(transcript, places: places, scripts: scripts, stillWanted: stillWanted)
        guard stillWanted() else { return .abandoned }
        if case .ambiguous(let choice) = resolution, choice.isOffered {
            return .needsChoice(offer(choice, request: transcript, origin: origin, places: places, scripts: scripts))
        }
        return await run(resolution, origin: origin, asking: Asking(request: transcript, places: places, scripts: scripts),
                         reach: Self.reach(of: transcript, places: places, scripts: scripts),
                         stillWanted: stillWanted, onLateResult: onLateResult)
    }

    struct Asking {
        let request: String
        let places: [VoiceCommandPlace]
        let scripts: [VoiceCommandScript]
    }

    private func offer(
        _ choice: VoiceCommandChoice, request: String, origin: VoiceCommandOrigin?, places: [VoiceCommandPlace],
        scripts: [VoiceCommandScript]
    ) -> VoiceCommandPendingChoice {
        lastChoiceId += 1
        let rows = choice.candidates.enumerated().map { index, candidate in
            VoiceCommandChoiceRow(
                number: index + 1, name: candidate.name,
                detail: candidate.detail(appName: system.appName(forBundleId:), among: choice.candidates),
                identity: candidate.identity)
        }
        let pending = VoiceCommandPendingChoice(
            id: lastChoiceId, choice: choice, request: request, origin: origin, rows: rows, places: places, scripts: scripts)
        live = (pending, .waiting(until: now() + idleSeconds))
        return pending
    }

    private func deadline(of id: Int) -> Double? {
        guard let live, live.choice.id == id, case .waiting(let until) = live.phase else { return nil }
        return until
    }

    func claimChoice() -> Int? {
        guard let live, let until = deadline(of: live.choice.id) else { return nil }
        guard now() < until else { self.live = nil; return nil }
        self.live?.phase = .answering
        return live.choice.id
    }

    func resumeChoice(_ id: Int) -> Bool {
        guard live?.choice.id == id, live?.phase == .answering else { return false }
        live?.phase = .waiting(until: now() + idleSeconds)
        return true
    }

    func choiceSecondsLeft(_ id: Int) -> Double? {
        deadline(of: id).map { max(0, $0 - now()) }
    }

    func expireChoice(_ id: Int) -> Bool {
        guard let until = deadline(of: id), now() >= until else { return false }
        live = nil
        return true
    }

    func dismissChoice(_ id: Int? = nil) {
        guard let live, id == nil || live.choice.id == id else { return }
        self.live = nil
    }

    func takeChoice(_ id: Int) -> VoiceCommandPendingChoice? {
        guard let live, live.choice.id == id else { return nil }
        self.live = nil
        return live.choice
    }

    func answer(
        _ transcript: String, choice id: Int, places: [VoiceCommandPlace], scripts: [VoiceCommandScript],
        origin: VoiceCommandOrigin?, stillWanted: @escaping @MainActor () -> Bool = { true },
        onLateResult: @escaping @MainActor (VoiceCommandOutcome) -> Void = { _ in }
    ) async -> VoiceCommandAnswer {
        guard let live, live.choice.id == id, live.phase == .answering else {
            return .command(await run(transcript: transcript, places: places, scripts: scripts, origin: origin,
                                      stillWanted: stillWanted, onLateResult: onLateResult))
        }
        let pending = live.choice
        if VoiceCommandGrammar.parse(transcript) == .help {
            return .retry(message: Self.choiceHelp, reason: .invalidSelection)
        }
        switch VoiceCommandChoiceAnswer.parse(transcript, count: pending.rows.count) {
        case .select(let index):
            self.live = nil
            let selection = await runChoice(
                pending, candidate: pending.rows[index].identity, places: places, scripts: scripts,
                stillWanted: stillWanted, onLateResult: onLateResult)
            return selection.map(VoiceCommandAnswer.selected) ?? .command(.abandoned)
        case .cancel:
            self.live = nil
            return .cancelled(request: pending.request)
        case .invalidSelection:
            return .retry(message: pending.choice.retryMessage, reason: .invalidSelection)
        case .unrecognized:
            guard VoiceCommandGrammar.parse(transcript) != nil else {
                return .retry(message: pending.choice.retryMessage, reason: .unrecognizedAnswer)
            }
            return .command(await run(transcript: transcript, places: places, scripts: scripts, origin: origin,
                                      stillWanted: stillWanted, onLateResult: onLateResult))
        }
    }

    func runChoice(
        _ pending: VoiceCommandPendingChoice, candidate identity: String, places: [VoiceCommandPlace],
        scripts: [VoiceCommandScript], stillWanted: @escaping @MainActor () -> Bool = { true },
        onLateResult: @escaping @MainActor (VoiceCommandOutcome) -> Void = { _ in }
    ) async -> VoiceCommandSelection? {
        if live?.choice.id == pending.id { live = nil }
        guard let candidate = pending.choice.candidates.first(where: { $0.identity == identity }) else { return nil }
        let resolution: VoiceCommandResolution
        if case .app(let app) = candidate, !system.isInstalled(bundleId: app.bundleId), !system.isRunning(bundleId: app.bundleId) {
            resolution = .unavailable(app.name)
        } else {
            let reach = pending.choice.reach
            let catalog = await catalog(places: places, scripts: scripts, running: system.runningApps())
            resolution = await reading(catalog, reach: reach, stillWanted: stillWanted) {
                VoiceCommandResolver.resolve(candidate, text: pending.choice.text, reach: reach, catalog: $0)
            }
        }
        guard stillWanted() else { return VoiceCommandSelection(name: candidate.name, request: pending.request, outcome: .abandoned) }
        let outcome = await run(resolution, origin: pending.origin,
                                asking: Asking(request: pending.request, places: places, scripts: scripts),
                                reach: pending.choice.reach, stillWanted: stillWanted, onLateResult: onLateResult)
        return VoiceCommandSelection(name: candidate.name, request: pending.request, outcome: outcome)
    }

    func run(
        _ resolution: VoiceCommandResolution, origin: VoiceCommandOrigin?, asking: Asking? = nil,
        reach: VoiceCommandReach = .opening, stillWanted: @escaping @MainActor () -> Bool = { true },
        onLateResult: @escaping @MainActor (VoiceCommandOutcome) -> Void = { _ in }
    ) async -> VoiceCommandOutcome {
        let origin = origin.flatMap { $0.bundleId == system.ownBundleId ? nil : $0 }
        switch resolution {
        case .notACommand:
            return .failed(message: "Not a command. \(Self.notACommandHint)",
                           kind: .unrecognizedCommand)
        case .scriptNotFound(let target):
            return .failed(message: Self.notFoundMessage(target), kind: .nothingMatched)
        case .needsVerb(let open, let run):
            return .failed(message: Self.needsVerbMessage(open: open, run: run))
        case .cancelled:
            return .cancelled
        case .help:
            return .abandoned
        case .noMatch(let target):
            return .failed(message: Self.noMatchMessage(target), kind: .nothingMatched)
        case .closed(let closed):
            return .failed(message: closedMessage(closed))
        case .uncheckedUntilOpened(let app, _):
            return .failed(message: Self.uncheckedMessage(app: name(of: app)))
        case .noTabMatch(let target, let browser):
            return .failed(message: Self.noTabMatchMessage(target, browser: browser.map { system.appName(forBundleId: $0) ?? $0 }),
                           kind: .nothingMatched)
        case .needsWindows, .windowsIncomplete:
            return .failed(message: Self.windowsIncompleteMessage)
        case .windowsNeedAccessibility:
            return .failed(message: Self.windowsNeedAccessibilityMessage, action: .openAccessibilitySettings)
        case .ambiguous(let choice):
            return .failed(message: choice.tooManyMessage)
        case .unavailable(let name):
            return .failed(message: Self.unavailableMessage(name))
        case .needsSidebar(let app):
            return .failed(message: Self.sidebarNoResponseMessage(name(of: app)))
        case .sidebarUnreadable(let app, let problem):
            return .failed(
                message: Self.sidebarMessage(problem, app: name(of: app)),
                action: problem == .needsAccessibility ? .openAccessibilitySettings : nil)
        case .noSidebarMatch(let target, let app):
            return .failed(message: Self.noSidebarMatchMessage(target, app: name(of: app)))
        case .needsTabs(let browser):
            let name = browser.flatMap(system.appName(forBundleId:)) ?? "The browser"
            return .failed(message: "\(name) did not list its open tabs, so no tab was opened.")
        case .browserAwaitingPermission(let browser):
            return .failed(message: Self.awaitingPermissionMessage(browser: name(of: browser)))
        case .browserNotAllowed(let browser):
            return .failed(
                message: Self.notAllowedMessage(browser: system.appName(forBundleId: browser) ?? browser), action: .openAutomationSettings)
        case .scriptNeedsText(let name):
            return .failed(message: Self.needsTextMessage(script: name))
        case .takesNoText(let name):
            return .failed(message: Self.takesNoTextMessage(name))
        case .action(let action):
            return await execute(
                action, origin: origin, asking: asking, reach: reach, stillWanted: stillWanted, onLateResult: onLateResult)
        }
    }

    private func execute(
        _ action: VoiceCommandAction, origin: VoiceCommandOrigin?, asking: Asking?, reach: VoiceCommandReach,
        stillWanted: @escaping @MainActor () -> Bool, onLateResult: @escaping @MainActor (VoiceCommandOutcome) -> Void
    ) async -> VoiceCommandOutcome {
        let summary = action.summary(appName: system.appName(forBundleId:))
        var command = action.command(appName: system.appName(forBundleId:), reach: reach)
        let succeeded: Bool
        if case .goBack = action { return await goBack(to: origin, stillWanted: stillWanted) }
        if case .repeatSummary = action { return replay(action, stillWanted: stillWanted) }
        if case .readReply = action { return replay(action, stillWanted: stillWanted) }
        if case .keepReply = action { return keepReply(stillWanted: stillWanted) }
        let origin = if case .script = action { origin } else { await departure(from: origin) }
        guard stillWanted() else { return .abandoned }
        switch action {
        case .goBack, .repeatSummary, .readReply, .keepReply:
            return .abandoned
        case .window(let window):
            switch await system.focusWindow(window, stillWanted: stillWanted) {
            case .focused:
                succeeded = true
            case .alreadyFrontmost:
                return .done(summary: summary, command: command)
            case .gone:
                return .failed(message: Self.windowGoneMessage, command: command)
            case .elsewhere:
                return .failed(message: Self.windowElsewhereMessage, command: command)
            case .noResponse, .failed:
                return .failed(message: Self.windowNotForwardMessage(window.appName), command: command)
            case .cancelled:
                return .abandoned
            }
            guard stillWanted() else { return .abandoned }
        case .tab(let tab):
            let focus = await system.focusTab(tab)
            guard focus == .noResponse || stillWanted() else { return .abandoned }
            switch focus {
            case .focused:
                guard let activated = bringForward(tab) else { return .failed(message: Self.tabGoneMessage, command: command) }
                succeeded = activated
            case .noResponse:
                let browser = system.appName(forBundleId: tab.browserBundleId) ?? "The browser"
                return .failed(message: "\(browser) did not respond, so the tab was not brought forward.", command: command)
            case .gone:
                return .failed(message: Self.tabGoneMessage, command: command)
            }
        case .sidebarItem(let item):
            guard findsInApps() else { return .failed(message: Self.sidebarTurnedOffMessage) }
            switch await system.openSidebarItem(item) {
            case .opened:
                succeeded = true
            case .unconfirmed:
                let app = name(of: item.bundleId)
                command = "Pressed \u{201C}\(item.name)\u{201D} in \(app)\u{2019}s sidebar, but could not confirm that it opened."
                return .done(summary: summary, command: command, report: ScriptReport.Message(
                    level: .info, text: "Could not confirm that \u{201C}\(item.name)\u{201D} opened in \(app)."))
            case .gone:
                return .failed(message: Self.sidebarItemGoneMessage(item.name, app: name(of: item.bundleId)), command: command)
            case .noResponse:
                return .failed(message: Self.sidebarNoResponseMessage(name(of: item.bundleId)), command: command)
            }
        case .app(let app):
            guard let opened = await bringForward(app.bundleId, reach: reach) else {
                return .failed(message: closedMessage(.app(bundleId: app.bundleId, say: "open \(app.name)", find: nil)), command: command)
            }
            succeeded = opened
        case .place(let place, .app(let bundleId)):
            guard let opened = await bringForward(bundleId, reach: reach) else {
                return .failed(message: closedMessage(.app(bundleId: bundleId, say: "open \(place.name)", find: nil)), command: command)
            }
            succeeded = opened
        case .place(let place, .tab(let tab)):
            let focus = await system.focusTab(tab)
            guard focus == .noResponse || stillWanted() else { return .abandoned }
            switch focus {
            case .focused:
                guard let activated = bringForward(tab) else { return .failed(message: Self.tabGoneMessage, command: command) }
                succeeded = activated
            case .noResponse:
                let browser = system.appName(forBundleId: tab.browserBundleId) ?? "The browser"
                return .failed(message: "\(browser) did not respond, so \(place.name) was not opened again.", command: command)
            case .gone:
                guard case .url(let url) = place.target else {
                    return .failed(message: "Could not switch to \(summary).", command: command)
                }
                guard reach == .opening else {
                    return .failed(message: closedMessage(.link(say: "open \(place.name)", checkedTabs: true)), command: command)
                }
                if let refusal = browserRefusal(place.browser, place: place) { return refusal }
                command = VoiceCommandAction.place(place, .openURL(url, browser: place.browser))
                    .command(appName: system.appName(forBundleId:))
                succeeded = await system.openURL(url, browser: place.browser)
            }
        case .place(let place, .openURL(let url, let browser)):
            guard reach == .opening else {
                return .failed(message: closedMessage(.link(say: "open \(place.name)", checkedTabs: !place.isAppLink)), command: command)
            }
            if let refusal = browserRefusal(browser, place: place) { return refusal }
            if place.isAppLink, system.defaultBrowserId(for: url) == nil {
                let scheme = URL(string: url)?.scheme ?? url
                return .failed(message: "No app on this Mac opens \(scheme): links.", command: command)
            }
            succeeded = await system.openURL(url, browser: browser)
        case .script(let script, let arguments, let choice):
            if let refusal = script.executionRefusal(resolvedProgram: ScriptLauncher.resolvedPath(script.program)) {
                return .failed(message: "\(script.name) was not run. \(refusal)", command: command)
            }
            let run = await system.runScript(script, arguments: arguments, choice: choice, capture: scriptCapture) { late in
                onLateResult(Self.outcome(of: late, script: script, command: command))
            }
            if case .finished(0, _, let report) = run, !script.isShortcut, !report.options.isEmpty {
                guard stillWanted() else { return .abandoned }
                return offerOptions(report.options, script: script, arguments: arguments, origin: origin,
                                    asking: asking, command: command)
            }
            return Self.outcome(of: run, script: script, command: command)
        }
        guard succeeded else { return .failed(message: "Could not switch to \(summary).", command: command) }
        if let origin, origin.bundleId != Self.appBundleId(of: action) { backTarget = origin }
        return .done(summary: summary, command: command)
    }

    private static func appBundleId(of action: VoiceCommandAction) -> String? {
        switch action {
        case .app(let app): return app.bundleId
        case .place(_, .app(let bundleId)): return bundleId
        case .sidebarItem(let item): return item.bundleId
        default: return nil
        }
    }

    // Nil means the app is not running, which only `.running` reports instead of starting it.
    private func bringForward(_ bundleId: String, reach: VoiceCommandReach) async -> Bool? {
        if reach == .opening { return await system.openApp(bundleId: bundleId) }
        guard let pid = system.runningPid(bundleId: bundleId) else { return nil }
        return system.activate(pid: pid)
    }

    // A focused tab's browser is raised by its process, never by bundle, so one that quit is not restarted.
    private func bringForward(_ tab: VoiceCommandCatalog.Tab) -> Bool? {
        guard let pid = tab.pid ?? system.runningPid(bundleId: tab.browserBundleId),
              system.isRunning(pid: pid, bundleId: tab.browserBundleId) else { return nil }
        return system.activate(pid: pid)
    }

    private func closedMessage(_ closed: VoiceCommandClosed) -> String {
        Self.closedMessage(closed, appName: name(of:))
    }

    nonisolated static func closedMessage(_ closed: VoiceCommandClosed, appName: (String) -> String) -> String {
        switch closed {
        case .app(let bundleId, let say, nil):
            return "\(appName(bundleId)) isn\u{2019}t running. Say \u{201C}\(say)\u{201D} to start it."
        case .app(let bundleId, let say, let find?):
            return "\(appName(bundleId)) isn\u{2019}t running. Say \u{201C}\(say)\u{201D} to start it and find \(find)."
        case .link(let say, true):
            return "No matching tab is open. Say \u{201C}\(say)\u{201D} to open the saved link."
        case .link(let say, false):
            return "\u{201C}Switch to\u{201D} only uses what\u{2019}s already open. Say \u{201C}\(say)\u{201D} to open the saved link."
        }
    }

    func recordReturn(to origin: VoiceCommandOrigin) {
        guard origin.bundleId != system.ownBundleId else { return }
        backTarget = origin
    }

    func returnToSessions(_ sessions: SessionReturns?) {
        self.sessions = sessions
    }

    private func departure(from origin: VoiceCommandOrigin?) async -> VoiceCommandOrigin? {
        guard let origin, let sessions else { return origin }
        return origin.leaving(await sessions.inFront())
    }

    private func replay(_ action: VoiceCommandAction, stillWanted: @MainActor () -> Bool) -> VoiceCommandOutcome {
        let command = action.detail(appName: { _ in nil })
        guard let sessions else { return .failed(message: Self.nothingToRepeat, command: command) }
        guard stillWanted() else { return .abandoned }
        switch sessions.replay(action == .readReply) {
        case .repeating(let name): return .done(summary: name.isEmpty ? "Reply" : name, command: command)
        case .nothingHeard: return .failed(message: Self.nothingToRepeat, command: command)
        case .off: return .failed(message: "Read Agent Replies Aloud is off.", command: command)
        }
    }

    static let nothingToRepeat = "There\u{2019}s nothing to repeat yet."

    private func keepReply(stillWanted: @MainActor () -> Bool) -> VoiceCommandOutcome {
        let command = VoiceCommandAction.keepReply.detail(appName: { _ in nil })
        guard let sessions else { return .failed(message: Self.nothingToKeep, command: command) }
        guard stillWanted() else { return .abandoned }
        switch sessions.keepReply() {
        case .kept(let name): return .done(summary: "Kept the reply from \(Self.named(name))", command: command)
        case .reportOnly(let name):
            return .done(summary: "Kept the text and report of the reply from \(Self.named(name)); its audio was already gone", command: command)
        case .notSaved(let name):
            return .failed(message: "The reply from \(Self.named(name)) wasn\u{2019}t saved in History, so it can\u{2019}t be kept.", command: command)
        case .nothingHeard: return .failed(message: Self.nothingToKeep, command: command)
        case .failed: return .failed(message: "Couldn\u{2019}t keep the last reply.", command: command)
        }
    }

    static let nothingToKeep = "There\u{2019}s no reply in History to keep yet."

    private static func named(_ name: String) -> String { name.isEmpty ? "the agent" : name }

    private func goBack(to origin: VoiceCommandOrigin?, stillWanted: @escaping @MainActor () -> Bool) async -> VoiceCommandOutcome {
        let nothing = VoiceCommandOutcome.failed(message: "Nothing to go back to.")
        guard let back = backTarget else { return nothing }
        guard stillWanted() else { return .abandoned }
        let origin = await departure(from: origin)
        guard stillWanted() else { return .abandoned }
        if let session = back.session, let sessions, let handle = sessions.handle(session) {
            let command = "Returns to \(handle)."
            let result = await sessions.open(session, stillWanted)
            guard stillWanted() else { return .abandoned }
            switch result {
            case .exact, .requested:
                backTarget = origin
                return .done(summary: handle, command: command)
            case .none:
                break
            case .app, .pane, .unsupported, .notAllowed, .connectorOutdated, .refused, .conversationNotShown:
                return .failed(message: result.historySummary(handle: handle), command: command)
            }
        }
        let name = system.appName(forBundleId: back.bundleId) ?? back.bundleId
        let command = "Returns to \(name)."
        let failure = VoiceCommandOutcome.failed(message: "Could not go back.", command: command)
        if let pid = back.pid, let windowId = back.windowId {
            let window = VoiceCommandCatalog.Window(bundleId: back.bundleId, appName: name, pid: pid, id: windowId, title: "")
            switch await system.focusWindow(window, stillWanted: stillWanted) {
            case .focused:
                guard stillWanted() else { return .abandoned }
                backTarget = origin
                return .done(summary: name, command: command)
            case .alreadyFrontmost:
                return .done(summary: name, command: command)
            case .gone:
                break
            case .elsewhere:
                return .failed(message: Self.windowElsewhereMessage, command: command)
            case .noResponse, .failed:
                return failure
            case .cancelled:
                return .abandoned
            }
        }
        let succeeded: Bool
        if let pid = back.pid {
            guard system.isRunning(pid: pid, bundleId: back.bundleId) else { return nothing }
            guard stillWanted() else { return .abandoned }
            succeeded = system.activate(pid: pid)
        } else {
            guard let pid = system.runningPid(bundleId: back.bundleId) else { return nothing }
            guard stillWanted() else { return .abandoned }
            succeeded = system.activate(pid: pid)
        }
        guard succeeded else { return failure }
        backTarget = origin
        return .done(summary: name, command: command)
    }

    nonisolated static func noMatchMessage(_ target: String) -> String {
        "No matching app, place, or window found for \u{201C}\(target)\u{201D}."
    }

    nonisolated static func noTabMatchMessage(_ target: String, browser: String?) -> String {
        "No open tab\(browser.map { " in \($0)" } ?? "") matches \u{201C}\(target)\u{201D}."
    }

    nonisolated static let windowsIncompleteMessage = "Could not check all open windows. Nothing was opened. Try again."
    nonisolated static let windowsNeedAccessibilityMessage =
        "Accessibility is off, so open windows could not be checked. Nothing was opened."
    nonisolated static let windowGoneMessage = "That window is no longer open."

    private func name(of app: String) -> String { system.appName(forBundleId: app) ?? app }

    nonisolated static func sidebarNotRunningMessage(_ app: String) -> String {
        "\(app) is not open, so its sidebar was not checked. Open it, then try again."
    }

    nonisolated static func sidebarNeedsAccessibilityMessage(_ app: String) -> String {
        "Accessibility is off, so \(app)\u{2019}s sidebar could not be checked. Nothing was opened."
    }

    nonisolated static func noSidebarMessage(_ app: String) -> String {
        "No sidebar was found in \(app)\u{2019}s front window, so nothing was opened."
    }

    nonisolated static func sidebarMessage(_ problem: SidebarProblem, app: String) -> String {
        switch problem {
        case .notRunning: sidebarNotRunningMessage(app)
        case .needsAccessibility: sidebarNeedsAccessibilityMessage(app)
        case .noSidebar: noSidebarMessage(app)
        case .windowUnknown: sidebarWindowUnknownMessage(app)
        case .noResponse: sidebarNoResponseMessage(app)
        case .notReady: "Opened \(app), but its sidebar isn\u{2019}t ready yet. Try again."
        case .turnedOff: sidebarTurnedOffMessage
        }
    }

    nonisolated static let sidebarTurnedOffMessage =
        "Opening sidebar items is turned off. Turn on \u{201C}Find items in apps\u{201D} in Settings ▸ Modes ▸ Voice Commands."

    nonisolated static func sidebarWindowUnknownMessage(_ app: String) -> String {
        "\(app)\u{2019}s front window could not be identified, so nothing was opened."
    }

    nonisolated static func sidebarNoResponseMessage(_ app: String) -> String {
        "\(app) did not respond, so nothing was opened."
    }

    nonisolated static func noSidebarMatchMessage(_ target: String, app: String) -> String {
        "Nothing shown in \(app)\u{2019}s sidebar matches \u{201C}\(target)\u{201D}. Only items the sidebar shows can be found; expand a section or scroll the sidebar, then try again."
    }

    nonisolated static func sidebarItemGoneMessage(_ item: String, app: String) -> String {
        "\(item) is no longer in \(app)\u{2019}s sidebar, so nothing was opened."
    }
    nonisolated static let tabGoneMessage = "That tab is no longer open."
    nonisolated static let windowElsewhereMessage = "That window is now on another desktop, so it was not brought forward."

    nonisolated static func windowNotForwardMessage(_ app: String) -> String {
        "Could not bring that window forward in \(app). Try again."
    }

    static func unavailableMessage(_ name: String) -> String {
        "\(name) is no longer available, so nothing was run."
    }

    static func needsTextMessage(script: String) -> String {
        "Say what to pass to \(script) after its name."
    }

    static func takesNoTextMessage(_ name: String) -> String {
        "\(name) does not take words after its name. Say only its name."
    }

    static func isSavedPhrase(_ transcript: String, places: [VoiceCommandPlace], scripts: [VoiceCommandScript]) -> Bool {
        VoiceCommandResolver.savedMatch(transcript, catalog: VoiceCommandCatalog(places: places, scripts: scripts)) != nil
    }

    static let notACommandHint = "S" + VoiceCommandPhrase.guidance.dropFirst() + "."

    static func needsVerbMessage(open: String?, run: String?) -> String {
        let ways = [open.map { "\u{201C}\($0)\u{201D} to open it" }, run.map { "\u{201C}\($0)\u{201D} to run it" }].compactMap { $0 }
        return "Say " + ways.joined(separator: " or ") + "."
    }

    static let cancelledMessage = "Cancelled. Nothing ran."
    static let choiceHelp = "Say a number, like \u{201C}two\u{201D} or \u{201C}the second one\u{201D}, or say \u{201C}cancel\u{201D}."

    static func notFoundMessage(_ target: String) -> String {
        "No script or shortcut is called \u{201C}\(target)\u{201D}."
    }

    private func offerOptions(
        _ options: [ScriptReport.Option], script: VoiceCommandScript, arguments: [String], origin: VoiceCommandOrigin?,
        asking: Asking?, command: String
    ) -> VoiceCommandOutcome {
        let candidates = options.map {
            VoiceCommandCandidate.option(VoiceCommandScriptOption(script: script, arguments: arguments, value: $0.value, label: $0.label))
        }
        let choice = VoiceCommandChoice(family: .navigation, target: script.name, matches: candidates)
        guard choice.isOffered else {
            return .failed(message: "\(script.name) offered \(options.count) choices, more than can be listed.", command: command)
        }
        let asking = asking ?? Asking(request: script.name, places: [], scripts: [script])
        return .needsChoice(offer(choice, request: asking.request, origin: origin, places: asking.places, scripts: asking.scripts))
    }

    static func outcome(of run: ScriptRun, script: VoiceCommandScript, command: String) -> VoiceCommandOutcome {
        var run = run
        if script.isShortcut, case .finished(let status, let lastError, _) = run {
            run = .finished(status: status, lastError: lastError)
        }
        switch run {
        case .finished(0, _, let report) where !report.options.isEmpty:
            return .failed(message: "\(script.name) took too long to offer a choice.", command: command)
        case .finished(0, _, let report):
            return .done(summary: script.name, command: command, report: report.message)
        case .stillRunning:
            return .started(summary: script.name, command: command)
        case .finished(_, let lastError?, _) where lastError.blocksAutomation:
            return .failed(
                message: "\(script.name) couldn\u{2019}t control another app. Check Automation access for \(Branding.appName). Error: \(lastError.line)",
                command: command, action: .openAutomationSettings)
        case .finished(let status, let lastError, let report):
            let exit = script.isShortcut ? "" : " (exit \(status))"
            let reason = report.message?.text ?? lastError?.line
            return .failed(message: "\(script.name) failed\(exit)" + (reason.map { ": \($0)" } ?? "."), command: command)
        case .notRunnable where script.isShortcut:
            return .failed(message: "Shortcuts could not be started from \(Branding.appName) on this Mac.", command: command)
        case .notRunnable:
            return .failed(
                message: "\(script.program) is not a program that can be run. Check the path, and that the file is executable.",
                command: command)
        case .couldNotStart(let reason):
            return .failed(message: "Could not run \(script.name): \(reason)", command: command)
        }
    }

    static func awaitingPermissionMessage(browser: String) -> String {
        "\(browser) is waiting for you to allow \(Branding.appName) to control it. Answer the prompt, then try again."
    }

    static func notAllowedMessage(browser: String) -> String {
        "\(Branding.appName) is not allowed to control \(browser), so nothing was opened. Allow it in System Settings \u{2192} Privacy & Security \u{2192} Automation."
    }

    private func browserRefusal(_ browser: String?, place: VoiceCommandPlace) -> VoiceCommandOutcome? {
        guard let browser, !system.isInstalled(bundleId: browser) else { return nil }
        return .failed(message: "The browser chosen for \(place.name) is not installed.")
    }
}

@MainActor
final class LiveVoiceCommandSystem: VoiceCommandSystem {
    static let shared = LiveVoiceCommandSystem()

    struct InstalledScan: Sendable {
        let apps: [VoiceCommandCatalog.App]
        let browsers: [VoiceCommandCatalog.App]
        let tabBrowsers: Set<String>
        let generation: Int
        let completedAt: ContinuousClock.Instant
    }

    private var snapshot: InstalledScan?
    private var scanning: Task<InstalledScan, Never>?
    private var generations = 0
    private let roots: [URL]
    private let handlers: @Sendable () -> [URL]
    private let windowScan: (@MainActor () async -> VoiceCommandCatalog.WindowScan)?
    private let now: () -> ContinuousClock.Instant
    private static let installedTTL: Duration = .seconds(60)
    private var browserScripts: [String: DeadlineQueue] = [:]
    private static let accessibility = DeadlineQueue(label: "com.keyscribe.voice-commands.accessibility")
    private static let windowReadDeadline: TimeInterval = 1
    private static let tabReadDeadline: TimeInterval = 1.5
    private static let focusDeadline: TimeInterval = 2
    private static let sidebarReadDeadline: TimeInterval = 3
    private static let sidebarOpenDeadline: TimeInterval = 3

    init(
        roots: [URL] = LiveVoiceCommandSystem.applicationRoots,
        handlers: @escaping @Sendable () -> [URL] = LiveVoiceCommandSystem.httpsHandlerURLs,
        windowScan: (@MainActor () async -> VoiceCommandCatalog.WindowScan)? = nil,
        now: @escaping () -> ContinuousClock.Instant = { .now }
    ) {
        self.roots = roots
        self.handlers = handlers
        self.windowScan = windowScan
        self.now = now
    }

    var ownBundleId: String? { Bundle.main.bundleIdentifier }

    func defaultBrowserId(for url: String) -> String? {
        URL(string: url).flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }.flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    func runningApps() -> [VoiceCommandCatalog.App] {
        InstalledApps.runningApps().filter { $0.bundleId != ownBundleId }
    }

    func installedApps() async -> [VoiceCommandCatalog.App] {
        await installedSnapshot().apps
    }

    func installedSnapshot() async -> InstalledScan {
        if let snapshot, now() - snapshot.completedAt < Self.installedTTL { return snapshot }
        if let scanning { return await scanning.value }
        let own = ownBundleId
        let (roots, handlers) = (roots, self.handlers)
        let running = InstalledApps.runningBundleURLs()
        generations += 1
        let generation = generations
        let task = Task { @MainActor in
            let found = await Task.detached(priority: .userInitiated) {
                let registered: @Sendable (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
                let apps = Self.scanInstalledApps(in: roots, excluding: own, registered: registered)
                let browsers = Self.scanBrowsers(handlers(), excluding: own, running: running, registered: registered)
                return (apps, browsers)
            }.value
            let scan = InstalledScan(
                apps: found.0, browsers: found.1.browsers, tabBrowsers: found.1.tabBrowsers,
                generation: generation, completedAt: self.now())
            self.snapshot = scan
            self.scanning = nil
            return scan
        }
        scanning = task
        return await task.value
    }

    nonisolated static let applicationRoots = [
        URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
    ]

    nonisolated static func httpsHandlerURLs() -> [URL] {
        URL(string: "https://example.com").map { NSWorkspace.shared.urlsForApplications(toOpen: $0) } ?? []
    }

    nonisolated static func scanBrowsers(
        _ handlers: [URL], excluding own: String?, running: [String: URL], registered: (String) -> URL? = { _ in nil }
    ) -> (browsers: [VoiceCommandCatalog.App], tabBrowsers: Set<String>) {
        var copies: [String: [URL]] = [:]
        for url in handlers {
            guard let bundleId = infoPlist(of: url)?["CFBundleIdentifier"] as? String, bundleId != own else { continue }
            copies[bundleId, default: []].append(url)
        }
        var tabBrowsers = Set<String>()
        let browsers = copies.compactMap { bundleId, urls -> VoiceCommandCatalog.App? in
            guard let url = running[bundleId] ?? registered(bundleId) ?? urls.min(by: { $0.path < $1.path }) else { return nil }
            if hasScriptableTabs(url) { tabBrowsers.insert(bundleId) }
            return AppNames.app(at: url, bundleId: bundleId)
                ?? AppNaming.app(bundleId: bundleId, names: [url.deletingPathExtension().lastPathComponent])
        }
        return (sortedByName(browsers), tabBrowsers)
    }

    nonisolated private static func sortedByName(_ apps: [VoiceCommandCatalog.App]) -> [VoiceCommandCatalog.App] {
        apps.sorted { a, b in
            let byName = a.name.localizedCaseInsensitiveCompare(b.name)
            return byName != .orderedSame ? byName == .orderedAscending : a.bundleId < b.bundleId
        }
    }

    nonisolated private static func infoPlist(of app: URL) -> [String: Any]? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
    }

    nonisolated static func scanInstalledApps(
        in roots: [URL], excluding own: String?, registered: (String) -> URL? = { _ in nil }
    ) -> [VoiceCommandCatalog.App] {
        let fm = FileManager.default
        func children(of dir: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        }
        func isFolder(_ url: URL) -> Bool {
            url.pathExtension.isEmpty && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        var copies: [String: [URL]] = [:]
        for root in roots {
            let entries = children(of: root)
            let candidates = entries + entries.filter(isFolder).flatMap(children(of:))
            for url in candidates where url.pathExtension == "app" {
                guard let bundleId = Bundle(url: url)?.bundleIdentifier, bundleId != own else { continue }
                copies[bundleId, default: []].append(url)
            }
        }
        let apps = copies.compactMap { bundleId, urls -> VoiceCommandCatalog.App? in
            guard let url = registered(bundleId) ?? urls.min(by: { $0.path < $1.path }) else { return nil }
            return AppNames.app(at: url, bundleId: bundleId)
                ?? AppNaming.app(bundleId: bundleId, names: [url.deletingPathExtension().lastPathComponent])
        }
        return sortedByName(apps)
    }

    func appName(forBundleId bundleId: String) -> String? {
        InstalledApps.name(forBundleId: bundleId)
    }

    func isRunning(bundleId: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).isEmpty
    }

    func runningPid(bundleId: String) -> Int32? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first { !$0.isTerminated }?.processIdentifier
    }

    func isInstalled(bundleId: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) != nil
    }

    func openApp(bundleId: String) async -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            return true
        } catch {
            Log.context.error("voice command: could not open \(bundleId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func openURL(_ url: String, browser: String?) async -> Bool {
        guard let target = URL(string: url), let scheme = target.scheme?.lowercased(),
              scheme == "https" || scheme == "http" || (browser == nil && VoiceCommandPlace.isAppLink(url))
        else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            if let browser {
                guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser) else {
                    Log.context.error("voice command: browser \(browser, privacy: .public) is not installed")
                    return false
                }
                _ = try await NSWorkspace.shared.open([target], withApplicationAt: app, configuration: configuration)
            } else {
                _ = try await NSWorkspace.shared.open(target, configuration: configuration)
            }
            return true
        } catch {
            Log.context.error("voice command: could not open a URL: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    nonisolated static let shortcutsTool = "/usr/bin/shortcuts"

    func runScript(
        _ script: VoiceCommandScript, arguments: [String], choice: String?, capture: ScriptOutputCapture?,
        onLateFinish: @escaping @MainActor (ScriptRun) -> Void
    ) async -> ScriptRun {
        let late: @Sendable (ScriptRun) -> Void = { run in Task { @MainActor in onLateFinish(run) } }
        guard let shortcut = script.shortcut else {
            return await ScriptLauncher.run(
                program: script.program, arguments: arguments,
                environment: choice.map { [ScriptLauncher.choiceVariable: $0] } ?? [:], capture: capture, onLateFinish: late)
        }
        let input = arguments.first
        return await ScriptLauncher.run(
            program: Self.shortcutsTool, arguments: Self.shortcutArguments(shortcut, input: input), input: input,
            capture: capture, onLateFinish: late)
    }

    nonisolated static func shortcutArguments(_ shortcut: VoiceCommandShortcut, input: String?) -> [String] {
        ["run", shortcut.target] + (input == nil ? [] : ["--input-path", "-"])
    }

    nonisolated static let shortcutListDeadline: TimeInterval = 10

    func shortcuts() async -> [VoiceCommandShortcut]? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let output = Self.readOutput(
                    program: Self.shortcutsTool, arguments: ["list", "--show-identifiers"], within: Self.shortcutListDeadline)
                continuation.resume(returning: output.map {
                    VoiceCommandShortcut.parseList($0)
                        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                })
            }
        }
    }

    nonisolated static func readOutput(program: String, arguments: [String], within seconds: TimeInterval) -> String? {
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("keyscribe-output-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: outputURL.path, contents: nil),
              let output = try? FileHandle(forWritingTo: outputURL) else { return nil }
        defer {
            try? output.close()
            try? FileManager.default.removeItem(at: outputURL)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return nil }
        guard exited.wait(timeout: .now() + seconds) == .success else {
            process.terminate()
            return nil
        }
        guard process.terminationStatus == 0, let data = try? Data(contentsOf: outputURL) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func tabBrowsers() async -> Set<String> {
        await installedSnapshot().tabBrowsers
    }

    func browserTabs(in browser: String?) async -> TabRead? {
        let scan = await installedSnapshot()
        let browsers = Self.runningTabBrowsers(in: scan, running: Self.runningIds()).filter { browser == nil || $0 == browser }
        guard !browsers.isEmpty else { return TabRead(tabs: []) }
        let consent = await AutomationConsent.settle(browsers)
        guard !Task.isCancelled else { return nil }
        let pids = Dictionary(uniqueKeysWithValues: consent.readable.compactMap { id in runningPid(bundleId: id).map { (id, $0) } })
        let read = await collectTabs(consent) { browser, isCurrent in
            guard let pid = pids[browser] else { return .tabs([]) }
            return BrowserScripting.tabs(of: browser, pid: pid, isCurrent: isCurrent)
        }
        guard !Task.isCancelled else { return nil }
        for bundleId in read.refused {
            Log.context.error("voice command: \(bundleId, privacy: .public) refused Automation")
        }
        for bundleId in read.unavailable {
            Log.context.error("voice command: \(bundleId, privacy: .public) tabs could not be read")
        }
        return read
    }

    private func scripts(for bundleId: String) -> DeadlineQueue {
        if let queue = browserScripts[bundleId] { return queue }
        let queue = DeadlineQueue(label: "com.keyscribe.voice-commands.applescript.\(bundleId)",
                                  backlog: TimeInterval(BrowserScripting.replyTimeout))
        browserScripts[bundleId] = queue
        return queue
    }

    func collectTabs(
        _ consent: AutomationConsent.Settled, read: @escaping @Sendable (String, () -> Bool) -> BrowserTabsReply
    ) async -> TabRead {
        let replies = await withTaskGroup(of: (String, BrowserTabsReply).self) { group in
            for bundleId in consent.readable {
                let queue = scripts(for: bundleId)
                group.addTask {
                    switch await queue.run(within: Self.tabReadDeadline, { read(bundleId, $0) }) {
                    case .finished(let reply): (bundleId, reply)
                    case .expired: (bundleId, .unavailable)
                    }
                }
            }
            var replies: [String: BrowserTabsReply] = [:]
            for await (bundleId, reply) in group { replies[bundleId] = reply }
            return replies
        }
        var result = TabRead(tabs: [], unanswered: consent.unanswered)
        for bundleId in consent.readable {
            switch replies[bundleId] {
            case .tabs(let tabs): result.tabs += tabs
            case .refused: result.refused.append(bundleId)
            case .unavailable, nil: result.unavailable.append(bundleId)
            }
        }
        result.refused += consent.refused
        return result
    }

    func focusTab(_ tab: VoiceCommandCatalog.Tab) async -> TabFocusResult {
        guard let pid = tab.pid ?? runningPid(bundleId: tab.browserBundleId) else { return .gone }
        switch await scripts(for: tab.browserBundleId).run(within: Self.focusDeadline, { BrowserScripting.focus(tab, pid: pid, isCurrent: $0) }) {
        case .expired:
            Log.context.error("voice command: \(tab.browserBundleId, privacy: .public) did not answer the tab focus in time")
            return .noResponse
        case .finished(false):
            return .gone
        case .finished(true):
            return .focused
        }
    }

    func sidebarItems(in bundleId: String) async -> SidebarRead {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first(where: { !$0.isTerminated })
        else { return .unreadable(.notRunning) }
        let pid = app.processIdentifier
        let electron = SidebarAccess.usesElectron(app)
        let started = DispatchTime.now()
        guard case .finished(let read) = await Self.accessibility.run(within: Self.sidebarReadDeadline, { isCurrent in
            SidebarAccess.read(pid: pid, bundleId: bundleId, electron: electron, isCurrent: isCurrent)
        }) else {
            Log.context.error("voice command: \(bundleId, privacy: .public) did not list its sidebar in time")
            return .unreadable(.noResponse)
        }
        let ms = (DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
        switch read {
        case .listing(let listing):
            Log.context.debug("voice command: read \(listing.items.count, privacy: .public) sidebar entries (complete: \(listing.isComplete, privacy: .public)) from \(bundleId, privacy: .public) in \(ms, privacy: .public)ms")
        case .unreadable(let problem):
            Log.context.error("voice command: \(bundleId, privacy: .public) sidebar unreadable (\(String(describing: problem), privacy: .public), \(ms, privacy: .public)ms)")
        }
        return read
    }

    func openSidebarItem(_ item: VoiceCommandCatalog.SidebarItem) async -> SidebarOpenResult {
        guard isRunning(pid: item.pid, bundleId: item.bundleId) else { return .gone }
        _ = activate(pid: item.pid)
        guard case .finished(let result) = await Self.accessibility.run(within: Self.sidebarOpenDeadline, { isCurrent in
            SidebarAccess.open(item, isCurrent: isCurrent)
        }) else {
            Log.context.error("voice command: \(item.bundleId, privacy: .public) did not open a sidebar entry in time")
            return .noResponse
        }
        return result
    }

    func windows() async -> VoiceCommandCatalog.WindowScan {
        if let windowScan { return await windowScan() }
        let processes = AppWindows.processes(excluding: ProcessInfo.processInfo.processIdentifier, named: runningApps())
        let trusted = AXIsProcessTrusted()
        let started = DispatchTime.now()
        guard case .finished(let scan) = await Self.accessibility.run(within: Self.windowReadDeadline, { isCurrent in
            AppWindows.collect(processes, trusted: trusted, isCurrent: isCurrent) { AppWindows.read(pid: $0.pid, isCurrent: isCurrent) }
        }) else {
            Log.context.error("voice command: open windows could not be read in time (\(processes.count, privacy: .public) apps)")
            return .incomplete
        }
        let ms = (DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
        switch scan {
        case .complete(let windows):
            Log.context.debug("voice command: read \(windows.count, privacy: .public) windows from \(processes.count, privacy: .public) apps in \(ms, privacy: .public)ms")
        case .incomplete:
            Log.context.error("voice command: an app did not list its windows (\(processes.count, privacy: .public) apps, \(ms, privacy: .public)ms)")
        case .needsAccessibility:
            Log.context.error("voice command: open windows need Accessibility")
        }
        return scan
    }

    func focusWindow(_ window: VoiceCommandCatalog.Window, stillWanted: @escaping @MainActor () -> Bool) async -> WindowFocusResult {
        guard let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated,
              app.bundleIdentifier == window.bundleId else { return .gone }
        let deadline = Date().addingTimeInterval(Self.focusDeadline)
        func withinDeadline<T: Sendable>(_ work: @escaping @Sendable (_ isCurrent: () -> Bool) -> T) async -> DeadlineResult<T> {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return .expired }
            return await Self.accessibility.run(within: left, work)
        }
        guard case .finished(let location) = await withinDeadline({ AppWindows.locate(window, isCurrent: $0) }) else {
            Log.context.error("voice command: \(window.bundleId, privacy: .public) did not answer the window focus in time")
            return .noResponse
        }
        guard stillWanted() else { return .cancelled }
        switch location {
        case .absent: return .gone
        case .elsewhere: return .elsewhere
        case .noResponse:
            Log.context.error("voice command: \(window.bundleId, privacy: .public) did not list its windows for focus")
            return .noResponse
        case .found(let handle, let minimized, let focused):
            if focused, !minimized, !app.isHidden, NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid {
                return .alreadyFrontmost
            }
            guard let number = CGWindowID(window.id.dropFirst(3)) else { return .failed }
            let steps = AppWindows.liveSteps(
                handle, number: number, app: app, withinDeadline: { deadline.timeIntervalSinceNow > 0 }
            ) { work in
                guard case .finished(let step) = await withinDeadline(work) else { return .noResponse }
                return step
            }
            let result = await AppWindows.bringForward(
                isHidden: app.isHidden, isMinimized: minimized, steps: steps, stillWanted: stillWanted)
            if result == .noResponse || result == .failed {
                Log.context.error("voice command: \(window.bundleId, privacy: .public) window could not be confirmed in front")
            }
            return result
        }
    }

    func isRunning(pid: Int32, bundleId: String) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return !app.isTerminated && app.bundleIdentifier == bundleId
    }

    func activate(pid: Int32) -> Bool {
        AppActivation.bringForward(pid: pid)
    }

    func frontTab(ofBrowser bundleId: String) async -> (url: String, title: String)? {
        let scan = await installedSnapshot()
        guard let pid = runningPid(bundleId: bundleId), scan.tabBrowsers.contains(bundleId),
              await AutomationConsent.settle([bundleId]).readable == [bundleId],
              case .finished(let tab) = await scripts(for: bundleId).run(within: Self.tabReadDeadline, {
                  BrowserScripting.frontTab(of: bundleId, pid: pid, isCurrent: $0).map { FrontTab(url: $0.url, title: $0.title) }
              }), let tab else { return nil }
        return (tab.url, tab.title)
    }

    private struct FrontTab: Sendable {
        let url: String
        let title: String
    }

    private static func runningIds() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    nonisolated static func runningTabBrowsers(in scan: InstalledScan, running: Set<String>) -> [String] {
        scan.tabBrowsers.filter { running.contains($0) }.sorted()
    }

    nonisolated static func hasScriptableTabs(_ app: URL) -> Bool {
        guard let name = infoPlist(of: app)?["OSAScriptingDefinition"] as? String,
              let parser = XMLParser(contentsOf: app.appendingPathComponent("Contents/Resources").appendingPathComponent(name))
        else { return false }
        let finder = TabClassFinder()
        parser.delegate = finder
        parser.parse()
        return finder.found
    }

}

private final class TabClassFinder: NSObject, XMLParserDelegate {
    private(set) var found = false

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        guard elementName == "class", attributes["name"] == "tab" else { return }
        found = true
        parser.abortParsing()
    }
}

enum BrowserScripting {
    static let replyTimeout = 3

    enum Shape: CaseIterable {
        case chromium, safari

        var titleProperty: String {
            switch self {
            case .chromium: "title"
            case .safari: "name"
            }
        }
    }

    static func tabs(of bundleId: String, pid: Int32, isCurrent: () -> Bool) -> BrowserTabsReply {
        for shape in Shape.allCases {
            guard isCurrent() else { return .unavailable }
            switch PinnedAppleScript.run(tabsSource(of: bundleId, shape: shape), pid: pid, isCurrent: isCurrent) {
            case .refused:
                return .refused
            case .gone:
                return .tabs([])
            case .failed(let code) where code == PinnedAppleScript.timedOut:
                return .unavailable
            case .failed:
                continue
            case .value(let result):
                guard result.numberOfItems == 2, let urls = result.atIndex(1), let titles = result.atIndex(2) else { continue }
                return .tabs(parse(urls: urls, titles: titles, bundleId: bundleId, pid: pid))
            }
        }
        return .unavailable
    }

    static func tabsSource(of bundleId: String, shape: Shape) -> String {
        PinnedAppleScript.pinned(to: bundleId, timeout: replyTimeout, """
        return {URL of every tab of every window, \(shape.titleProperty) of every tab of every window}
        """)
    }

    static func frontTabSource(of bundleId: String, shape: Shape) -> String {
        let tabRef = shape == .chromium ? "active tab of front window" : "current tab of front window"
        return PinnedAppleScript.pinned(to: bundleId, timeout: replyTimeout, "return {URL of \(tabRef), \(shape.titleProperty) of \(tabRef)}")
    }

    static func focus(_ tab: VoiceCommandCatalog.Tab, pid: Int32, isCurrent: () -> Bool) -> Bool {
        let bodies = [
            "set active tab index of window w to t",
            "set current tab of window w to tab t of window w",
        ]
        return firstAnswer(bodies.map { focusSource(tab, selecting: $0) }, isCurrent: isCurrent) { source in
            switch PinnedAppleScript.run(source, pid: pid, isCurrent: isCurrent) {
            case .value(let result): return result.booleanValue
            case .gone: return false
            case .refused, .failed: return nil
            }
        } ?? false
    }

    static func firstAnswer<T>(_ sources: [String], isCurrent: () -> Bool, run: (String) -> T?) -> T? {
        for source in sources {
            guard isCurrent() else { return nil }
            if let answer = run(source) { return answer }
        }
        return nil
    }

    static func focusSource(_ tab: VoiceCommandCatalog.Tab, selecting body: String) -> String {
        sameURLHandler + PinnedAppleScript.pinned(to: tab.browserBundleId, timeout: replyTimeout, """
            set wanted to \(PinnedAppleScript.literal(tab.url))
            set found to missing value
            if (count of windows) \u{2265} \(tab.window) then
                if (count of tabs of window \(tab.window)) \u{2265} \(tab.tab) then
                    if my sameURL(URL of tab \(tab.tab) of window \(tab.window), wanted) then set found to {\(tab.window), \(tab.tab)}
                end if
            end if
            if found is missing value then
                repeat with w from 1 to count of windows
                    repeat with t from 1 to count of tabs of window w
                        if my sameURL(URL of tab t of window w, wanted) then
                            set found to {w, t}
                            exit repeat
                        end if
                    end repeat
                    if found is not missing value then exit repeat
                end repeat
            end if
            if found is missing value then return false
            set w to item 1 of found
            set t to item 2 of found
            \(body)
            set index of window w to 1
            return true
        """)
    }

    static let sameURLHandler = """
        on sameURL(candidate, wanted)
            considering case
                return candidate is wanted
            end considering
        end sameURL

        """

    static func frontTab(of bundleId: String, pid: Int32, isCurrent: () -> Bool) -> (url: String, title: String)? {
        firstAnswer(Shape.allCases.map { frontTabSource(of: bundleId, shape: $0) }, isCurrent: isCurrent) { source in
            guard case .value(let result) = PinnedAppleScript.run(source, pid: pid, isCurrent: isCurrent), result.numberOfItems == 2,
                  let url = result.atIndex(1)?.stringValue, !url.isEmpty else { return nil }
            return (url, result.atIndex(2)?.stringValue ?? "")
        }
    }

    private static func parse(
        urls: NSAppleEventDescriptor, titles: NSAppleEventDescriptor, bundleId: String, pid: Int32
    ) -> [VoiceCommandCatalog.Tab] {
        var tabs: [VoiceCommandCatalog.Tab] = []
        guard urls.numberOfItems > 0 else { return tabs }
        for w in 1...urls.numberOfItems {
            guard let windowURLs = urls.atIndex(w), windowURLs.numberOfItems > 0 else { continue }
            let windowTitles = titles.atIndex(w)
            for t in 1...windowURLs.numberOfItems {
                guard let url = windowURLs.atIndex(t)?.stringValue, !url.isEmpty else { continue }
                let title = windowTitles?.atIndex(t)?.stringValue ?? ""
                tabs.append(VoiceCommandCatalog.Tab(browserBundleId: bundleId, window: w, tab: t, url: url, title: title, pid: pid))
            }
        }
        return tabs
    }

}
