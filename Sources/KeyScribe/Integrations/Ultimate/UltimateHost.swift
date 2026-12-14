import AppKit
import ApplicationServices
import Foundation
import KeyScribeKit

@MainActor
final class UltimateHost: AgentHost {
    nonisolated static let kind = AgentKind(
        id: "ultimate", displayName: "Ultimate", connectorName: "Ultimate extension",
        symbol: AgentSymbol(glyph: "U", colors: ["#7953B8"], darkColors: ["#B9A2F2"], artwork: "ultimate"))
    nonisolated static let integration: AgentHostIntegration = {
        var integration = AgentHostIntegration(kind: kind, make: { UltimateHost() })
        integration.connector = { UltimateConnector(agentsDir: $0, pluginName: $1) }
        integration.addresses = UltimateAddress.reader(for: kind)
        integration.withSetups = { setups in UltimateHost(enrolled: { setups.setups?.enrolled(agent: kind.id).map(\.folder) ?? [] }) }
        return integration
    }()

    struct Running: Equatable, Sendable {
        var home: String
        var project: UltimateProjects.Project?
        var lock: UltimateProjects.Lock
    }

    struct Report: Equatable {
        var conversation: String?
        var pageConversation: String?
        var on: Bool
        var newConversation: Bool
        var problem: String?
        var disconnected: String?
        var focused: Bool?
        var seq: Int?
        var choices: [Int] = []

        var claimsFocus: Bool { on || newConversation || problem != nil || disconnected != nil }

        var described: String {
            var parts = ["conversation \(conversation ?? "none")", "page \(pageConversation ?? "none")"]
            parts.append((focused ?? claimsFocus) ? "focused" : "not focused")
            if newConversation { parts.append("new conversation") }
            if let disconnected { parts.append("disconnected \(disconnected)") }
            if !choices.isEmpty { parts.append("choices \(choices.map(String.init).joined(separator: " "))") }
            if let problem { parts.append("problem: \(problem)") }
            if let seq { parts.append("seq \(seq)") }
            return parts.joined(separator: ", ")
        }
    }

    enum Listing: Equatable, Sendable {
        case connector([UltimateProjects.Conversation])
        case file([UltimateProjects.Conversation]?, connectorFailed: Bool)
    }

    typealias ReadProjects = @Sendable (_ setups: [String]) async -> [Running]
    typealias ReadConversations = @Sendable (_ home: String, _ port: Int) async -> Listing
    typealias ShowConversation = @Sendable (_ port: Int, _ conversation: Int) async -> PageChange
    enum PageRead: Equatable, Sendable {
        case answered(Report)
        case declined
        case silent
        case unfocused(AgentPageView)
    }

    typealias ReadFront = @Sendable (_ port: Int, _ conversation: String?) async -> PageRead

    enum PageChange: Equatable, Sendable {
        case changed
        case refused(String)
        case unanswered
    }
    typealias Retitle = @Sendable (_ port: Int, _ conversation: Int, _ title: String) async -> Bool

    private let home: String
    private let enrolled: @MainActor () -> [String]
    private let readProjects: ReadProjects
    private let readConversations: ReadConversations
    private let readPage: ReadFront
    private let show: ShowConversation
    private let retitle: Retitle
    private let frontApp: @MainActor () -> AgentHostApp?
    private let documentURL: @Sendable (AgentHostApp) async -> URL?
    private let activate: @MainActor (AgentHostApp, @escaping @MainActor () -> Bool) async -> Bool
    private let openPage: @MainActor (URL) -> Bool
    private var running: [String: Running] = [:]
    private var stopped: [String: (project: Running, report: Report?, at: Date)] = [:]
    private var lastFocused: [String: Report] = [:]
    static let restartWithin: TimeInterval = 120
    private var listed: [String: [UltimateProjects.Conversation]] = [:]
    private var listedByConnector: Set<String> = []
    private var reports: [String: Report] = [:]
    private var lastClaim: [String: Date] = [:]
    private var away: [String: [String: AgentPageView]] = [:]
    private var awayAt: [String: [String: UInt64]] = [:]
    private(set) var latestFrontRead: FrontReadTrace?
    private var reportedAt: [String: UInt64] = [:]
    private let now: @MainActor () -> Date
    static let pageReportsWithin: TimeInterval = 15
    private var lastWindow: [String: AgentHostApp] = [:]
    private var lastShown: [String: (conversation: String, bundle: String)] = [:]
    private var rememberTasks: [String: Task<Void, Never>] = [:]

    init(
        home: String = FileManager.default.homeDirectoryForCurrentUser.path,
        enrolled: (@MainActor () -> [String])? = nil,
        readProjects: @escaping ReadProjects = UltimateHost.readProjects,
        readConversations: @escaping ReadConversations = { await UltimateHost.readConversations($0, port: $1) },
        readFront: @escaping ReadFront = { await UltimateHost.readFront(port: $0, conversation: $1) },
        show: @escaping ShowConversation = UltimateHost.show,
        retitle: @escaping Retitle = UltimateHost.retitle,
        frontApp: @escaping @MainActor () -> AgentHostApp? = UltimateHost.frontApp,
        documentURL: @escaping @Sendable (AgentHostApp) async -> URL? = UltimateHost.documentURL,
        activate: @escaping @MainActor (AgentHostApp, @escaping @MainActor () -> Bool) async -> Bool = UltimateHost.activate,
        openPage: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.now = now
        self.home = home
        let usual = (home as NSString).appendingPathComponent(UltimateProjects.setupFolderName)
        self.enrolled = enrolled ?? { [usual] }
        self.readProjects = readProjects
        self.readConversations = readConversations
        self.readPage = readFront
        self.show = show
        self.retitle = retitle
        self.frontApp = frontApp
        self.documentURL = documentURL
        self.activate = activate
        self.openPage = openPage
    }

    private var setups: [String] {
        var seen: Set<String> = []
        return enrolled().map { ConnectorFolders.canonical(URL(fileURLWithPath: $0)).path }.filter { seen.insert($0).inserted }
    }

    var isEnabled: Bool { setups.contains { FileManager.default.fileExists(atPath: $0) } }

    var takesImages: Bool { true }

    func deliveryRoute(at location: AgentHostLocation) -> AgentHostDeliveryRoute { .connector }

    func scan() async -> AgentHostScan {
        let started = now()
        let found = await readProjects(setups)
        let before = running
        running = Dictionary(found.map { ($0.home, $0) }, uniquingKeysWith: { first, _ in first })
        for (home, project) in before where running[home] == nil { stopped[home] = (project, lastFocused[home], now()) }
        stopped = stopped.filter { running[$0.key] == nil && now().timeIntervalSince($0.value.at) < Self.restartWithin }
        lastFocused = lastFocused.filter { running[$0.key] != nil || stopped[$0.key] != nil }
        var sessions: [AgentSession] = []
        var titles: [String: String] = [:]
        var sidebarTitles: [String: String] = [:]
        var workspaces: [String: String] = [:]
        var carried: Set<AgentHostLocation> = []
        var problem: String?
        let read = readConversations
        let lists = await withTaskGroup(of: (String, Listing).self) { group in
            for project in found { group.addTask { (project.home, await read(project.home, project.lock.port)) } }
            var lists: [String: Listing] = [:]
            for await (home, listing) in group { lists[home] = listing }
            return lists
        }
        for project in found {
            var conversations: [UltimateProjects.Conversation]?
            switch lists[project.home] {
            case .connector(let rows)?:
                conversations = rows
                listedByConnector.insert(project.home)
            case .file(let rows, let connectorFailed)? where !(connectorFailed && listedByConnector.contains(project.home)):
                conversations = rows
                if rows != nil { listedByConnector.remove(project.home) }
            default:
                conversations = nil
            }
            if conversations == nil, let kept = listed[project.home] {
                conversations = kept
                carried.formUnion(kept.map { location(project.home, $0.id) })
                problem = problem ?? "\(name(project)) didn\u{2019}t list its conversations. Try again in a moment."
            }
            guard let conversations else { continue }
            listed[project.home] = conversations
            for conversation in conversations {
                let location = location(project.home, conversation.id)
                sessions.append(AgentSession(
                    agent: Self.kind.id, id: conversation.id, pid: nil, cwd: conversation.folder,
                    explicitName: "\(Self.kind.displayName) \(conversation.id)", state: .idle,
                    startedAt: conversation.activeAt, host: location, alias: "\(Self.kind.displayName) \(conversation.id)",
                    prominence: conversation.prominence))
                if let title = conversation.sidebarTitle { sidebarTitles[location.conversationKey] = title }
                if let handle = conversation.handle { titles[location.conversationKey] = handle }
                if let name = project.project?.name { workspaces[location.conversationKey] = name }
            }
        }
        listed = listed.filter { running[$0.key] != nil }
        listedByConnector = listedByConnector.filter { running[$0] != nil }
        let reportedSince = Set(lastClaim.filter { $0.value >= started }.keys)
        reports = reports.filter { running[$0.key] != nil || reportedSince.contains($0.key) }
        lastClaim = lastClaim.filter { running[$0.key] != nil || reportedSince.contains($0.key) }
        away = away.filter { running[$0.key] != nil || reportedSince.contains($0.key) }
        awayAt = awayAt.filter { away[$0.key] != nil }
        reportedAt = reportedAt.filter { reports[$0.key] != nil }
        lastWindow = lastWindow.filter { running[$0.key] != nil }
        lastShown = lastShown.filter { running[$0.key] != nil }
        for (instance, task) in rememberTasks where running[instance] == nil {
            task.cancel()
            rememberTasks[instance] = nil
        }
        return .found(sessions, titles: titles, shownInstead: sidebarTitles, carried: carried, problem: problem, workspaces: workspaces)
    }

    private func name(_ project: Running) -> String {
        project.project.map { "Ultimate for \($0.name)" } ?? "An Ultimate project"
    }

    private func location(_ home: String, _ id: String) -> AgentHostLocation {
        AgentHostLocation(host: Self.kind.id, instance: home, native: id)
    }

    func observe(_ event: AgentEvent) {
        guard case .shown(let session, let on, _, let newConversation, let problem, let pageConversation, _, let disconnected, let away, let seq, let choices) = event
        else { return }
        guard let location = Self.location(of: session) else {
            Log.agents.info("\(Self.kind.displayName, privacy: .public) page report was not recorded: invalid conversation identity")
            return
        }
        let wasClaiming = reports[location.instance]?.claimsFocus == true
        let report = Report(
            conversation: on ? location.native : nil, pageConversation: pageConversation,
            on: on, newConversation: newConversation, problem: problem,
            disconnected: on ? nil : disconnected.flatMap(Self.location(of:)).flatMap { $0.instance == location.instance ? $0.native : nil },
            seq: seq, choices: choices)
        reports[location.instance] = report.claimsFocus ? report : nil
        reportedAt[location.instance] = report.claimsFocus ? DispatchTime.now().uptimeNanoseconds : nil
        self.away[location.instance] = away.map { Dictionary($0.map { (Self.pageKey($0.pageConversation), $0.view) }, uniquingKeysWith: { first, _ in first }) }
        let at = DispatchTime.now().uptimeNanoseconds
        awayAt[location.instance] = away.map { Dictionary($0.map { (Self.pageKey($0.pageConversation), at) }, uniquingKeysWith: { first, _ in first }) }
        if report.claimsFocus {
            lastClaim[location.instance] = now()
            lastFocused[location.instance] = report
        }
        if !wasClaiming, report.claimsFocus {
            let instance = location.instance
            rememberTasks[instance]?.cancel()
            rememberTasks[instance] = Task { @MainActor [weak self] in
                _ = await self?.verifiedPage(requireClaim: true)
                self?.rememberTasks[instance] = nil
            }
        }
        if let problem { Log.agents.info("\(Self.kind.displayName, privacy: .public) page: \(problem, privacy: .public)") }
    }

    nonisolated static func location(of native: String) -> AgentHostLocation? {
        guard let at = native.firstIndex(of: "@"), Int(native[..<at]) != nil else { return nil }
        return AgentHostLocation(host: kind.id, instance: String(native[native.index(after: at)...]), native: String(native[..<at]))
    }

    nonisolated static func isLocalPage(_ url: URL) -> Bool {
        url.scheme == "http" && ["127.0.0.1", "localhost", pageHost, "[::1]"].contains(url.host) && url.port != nil
    }

    nonisolated static func conversation(in url: URL) -> String? {
        guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "conversation" })?.value,
              !value.isEmpty, value.allSatisfy(\.isNumber)
        else { return nil }
        return value
    }

    private static func pageKey(_ conversation: String?) -> String { conversation ?? "" }

    private static func matches(_ report: Report, urlConversation: String?) -> Bool {
        guard report.claimsFocus else { return false }
        guard let urlConversation else { return report.pageConversation == nil }
        return (report.pageConversation ?? report.conversation ?? report.disconnected) == urlConversation
    }

    private var restarting: [Running] {
        stopped.values.filter { now().timeIntervalSince($0.at) < Self.restartWithin }.map(\.project)
    }

    private typealias Page = (app: AgentHostApp, project: Running, urlConversation: String?, answering: Bool, report: Report?)

    private func verifiedPage(requireClaim: Bool) async -> Page? {
        let restarting = requireClaim ? [] : self.restarting
        guard !running.isEmpty || !restarting.isEmpty || !requireClaim && isEnabled else { return nil }
        if requireClaim, !reports.contains(where: { running[$0.key] != nil && $0.value.claimsFocus }) { return nil }
        guard let app = frontApp(), let window = app.window else { return nil }
        let url = await documentURL(app)
        guard !Task.isCancelled, let after = frontApp(), after.pid == app.pid, after.window == window else { return nil }
        guard let url, Self.isLocalPage(url) else { return nil }
        var found = after
        if let project = running.values.first(where: { $0.lock.port == url.port }) {
            found.instance = project.home
            lastWindow[project.home] = found
            lastShown[project.home] = Self.conversation(in: url).map { ($0, found.bundle) }
            return (found, project, Self.conversation(in: url), true, nil)
        }
        guard !requireClaim, let port = url.port else { return nil }
        if let project = restarting.first(where: { $0.lock.port == port }) {
            found.instance = project.home
            return (found, project, Self.conversation(in: url), false, stopped[project.home]?.report)
        }
        guard url.host == Self.pageHost, isEnabled else { return nil }
        found.instance = ""
        return (found, Running(home: "", project: nil, lock: .init(pid: 0, port: port)), Self.conversation(in: url), false, nil)
    }

    func appShowing(_ location: AgentHostLocation) -> String? {
        guard let shown = lastShown[location.instance], shown.conversation == location.native else { return nil }
        return shown.bundle
    }

    nonisolated static let pageHost = "ultimate.localhost"

    var readsFront: Bool { true }

    func freshFocusInFront(reporting: @escaping @MainActor (AgentHostFocus) -> Void) async -> AgentHostFocus? {
        guard let page = await verifiedPage(requireClaim: false) else { return nil }
        guard page.answering else { return focus(on: page) }
        reporting(focus(on: page))
        let claimed = lastClaim[page.project.home]
        let asked = DispatchTime.now().uptimeNanoseconds
        var trace = FrontReadTrace(lastReport: lastReport(of: page), askedAt: asked)
        func publish(_ published: FrontReadTrace) {
            if (latestFrontRead?.askedAt ?? 0) <= asked { latestFrontRead = published }
        }
        var asking = trace
        asking.answer = "no answer yet"
        asking.dropped = "pending: the page had not answered when the take stopped waiting"
        publish(asking)
        let read = await readPage(page.project.lock.port, page.urlConversation)
        trace.tookMs = Int((DispatchTime.now().uptimeNanoseconds - asked) / 1_000_000)
        trace.answer = Self.described(read)
        if case .answered(let report) = read { trace.answeredConversation = report.on }
        var pending = trace
        pending.dropped = "pending: the window and its address were still being checked when the take stopped waiting"
        publish(pending)
        func traced(_ focus: AgentHostFocus, dropped: String? = nil, windowChanged: Bool = false) -> AgentHostFocus {
            var focus = focus
            trace.dropped = dropped
            trace.windowChanged = windowChanged
            publish(trace)
            focus.trace = trace
            if let dropped {
                Log.agents.notice("\(Self.kind.displayName, privacy: .public) front read dropped: \(dropped, privacy: .public); read \(trace.answer ?? "", privacy: .public)")
            }
            return focus
        }
        if read == .declined {
            if !Task.isCancelled {
                away[page.project.home]?[Self.pageKey(page.urlConversation)] = nil
                awayAt[page.project.home]?[Self.pageKey(page.urlConversation)] = nil
            }
            return traced(focus(on: page))
        }
        if case .unfocused(let view) = read, !Task.isCancelled, running[page.project.home] != nil, lastClaim[page.project.home] == claimed {
            away[page.project.home, default: [:]][Self.pageKey(page.urlConversation)] = view
            awayAt[page.project.home, default: [:]][Self.pageKey(page.urlConversation)] = DispatchTime.now().uptimeNanoseconds
        }
        guard case .answered(let report) = read, !Task.isCancelled, running[page.project.home] != nil else {
            var cached = focus(on: page)
            cached.unanswered = true
            guard case .answered = read else { return traced(cached) }
            return traced(cached, dropped: Task.isCancelled ? "read: cancelled" : "read: the project stopped")
        }
        let instance = page.project.home
        let copy = AgentHostCopy(name: name(page.project), instance: instance, enrolled: true)
        func unconfirmed(in app: AgentHostApp, answered: Bool = true) -> AgentHostFocus {
            AgentHostFocus(app: app, copy: copy, resolvesConversation: true, allowsNewConversation: false, fresh: true, unanswered: !answered)
        }
        guard var after = frontApp() else { return traced(unconfirmed(in: page.app, answered: false), dropped: "window: no app in front after the read") }
        guard after.pid == page.app.pid, after.window == page.app.window else {
            after.instance = page.app.instance
            return traced(unconfirmed(in: after), dropped:
                "window: \(FrontReadTrace.describe(after)) in front after the read, \(FrontReadTrace.describe(page.app)) before it", windowChanged: true)
        }
        if !Self.matches(report, urlConversation: page.urlConversation), report.claimsFocus {
            let again = await verifiedPage(requireClaim: false)
            if Task.isCancelled { return traced(unconfirmed(in: page.app), dropped: "recheck: cancelled") }
            guard let again else {
                if let now = frontApp(), now.pid != page.app.pid || now.window != page.app.window {
                    return traced(unconfirmed(in: page.app), dropped:
                        "window: \(FrontReadTrace.describe(now)) in front on recheck, \(FrontReadTrace.describe(page.app)) before it",
                        windowChanged: true)
                }
                return traced(unconfirmed(in: page.app), dropped: "recheck: no Ultimate page in front when the address was read again")
            }
            guard again.app.pid == page.app.pid, again.app.window == page.app.window else {
                return traced(unconfirmed(in: page.app), dropped:
                    "window: \(FrontReadTrace.describe(again.app)) in front on recheck, \(FrontReadTrace.describe(page.app)) before it",
                    windowChanged: true)
            }
            guard again.answering, again.project.home == page.project.home else {
                return traced(unconfirmed(in: page.app), dropped: "recheck: the page in front belongs to a project that is not answering")
            }
            guard Self.matches(report, urlConversation: again.urlConversation) else {
                return traced(unconfirmed(in: page.app), dropped:
                    "matches: the page reports page \(report.pageConversation ?? "none"), the window's address names \(page.urlConversation ?? "none") (\(again.urlConversation ?? "none") on recheck)")
            }
        }
        reports[instance] = report.claimsFocus ? report : nil
        reportedAt[instance] = report.claimsFocus ? DispatchTime.now().uptimeNanoseconds : nil
        if report.claimsFocus {
            away[instance]?[Self.pageKey(page.urlConversation)] = nil
            awayAt[instance]?[Self.pageKey(page.urlConversation)] = nil
            lastClaim[instance] = now()
            lastFocused[instance] = report
        }
        if report.on, let shown = report.conversation { lastShown[instance] = (shown, page.app.bundle) }
        return traced(AgentHostFocus(
            app: page.app, copy: copy, problem: report.problem,
            conversation: report.on ? report.conversation.map { location(instance, $0) } : nil,
            resolvesConversation: true, allowsNewConversation: report.newConversation, fresh: true, pagePort: page.project.lock.port,
            disconnected: report.disconnected.map { location(instance, $0) }))
    }

    private func lastReport(of page: Page) -> String {
        let instance = page.project.home
        let address = "; the window's address names \(page.urlConversation ?? "none")"
        guard let report = reports[instance] else {
            let key = Self.pageKey(page.urlConversation)
            if let view = away[instance]?[key] {
                let age = awayAt[instance]?[key].map { " (\((DispatchTime.now().uptimeNanoseconds - $0) / 1_000_000) ms old)" } ?? ""
                return "none claiming focus; page not focused (\(view.described))" + age + address
            }
            return "none" + address
        }
        let age = reportedAt[instance].map { " (\((DispatchTime.now().uptimeNanoseconds - $0) / 1_000_000) ms old)" } ?? ""
        return report.described + age + address
    }

    nonisolated static func described(_ read: PageRead) -> String {
        switch read {
        case .answered(let report): report.described
        case .declined: "declined"
        case .silent: "no answer"
        case .unfocused(let view): "page not focused (\(view.described))"
        }
    }

    nonisolated static let pageReadWithin: TimeInterval = 15
    nonisolated static func readArgs(conversation: String?) -> [String: Any] {
        ["within": Int(pageReadWithin * 1000), "conversation": conversation ?? ""]
    }

    nonisolated static func readFront(port: Int, conversation: String?) async -> PageRead {
        guard let answer = await post(
            port: port, path: "/api/extensions/\(KeyScribePaths.variant.connectorSlug)/actions/read", body: ["args": readArgs(conversation: conversation)],
            timeout: pageReadWithin + requestTimeout)
        else { return .silent }
        return freshRead(answer)
    }

    nonisolated static func freshRead(_ answer: Data) -> PageRead {
        struct Answer: Decodable {
            struct Result: Decodable {
                var read: Bool
                var declined: Bool?
                var focused: Bool?
                var conversation: Int?
                var newConversation: Bool?
                var pageConversation: String?
                var problem: String?
                var disconnected: Int?
                var unfocused: Bool?
                var view: AgentPageView.Lenient?
                var seq: Int?
                var choices: [Int]?
            }
            var result: Result
        }
        guard let result = (try? JSONDecoder().decode(Answer.self, from: answer))?.result else { return .silent }
        guard result.read else {
            if result.unfocused == true { return .unfocused(result.view?.value ?? .unknown) }
            return result.declined == true ? .declined : .silent
        }
        let focused = result.focused == true
        return .answered(Report(
            conversation: result.conversation.map(String.init), pageConversation: result.pageConversation.map { String($0.prefix(64)) },
            on: focused && result.conversation != nil, newConversation: focused && result.newConversation == true,
            problem: focused ? result.problem.map { String($0.prefix(300)) } : nil,
            disconnected: focused && result.conversation == nil ? result.disconnected.map(String.init) : nil,
            focused: focused, seq: result.seq, choices: Array((result.choices ?? []).prefix(16))))
    }

    nonisolated static func freshReport(_ answer: Data) -> Report? {
        if case .answered(let report) = freshRead(answer) { report } else { nil }
    }

    func focusInFront(requireClaim: Bool) async -> AgentHostFocus? {
        guard let page = await verifiedPage(requireClaim: requireClaim) else { return nil }
        return focus(on: page)
    }

    private func focus(on page: Page) -> AgentHostFocus {
        guard page.answering else {
            return AgentHostFocus(
                app: page.app, copy: AgentHostCopy(name: name(page.project), instance: page.project.home, enrolled: true, answering: false),
                resolvesConversation: true, allowsNewConversation: false,
                addressed: page.report.flatMap { report in
                    guard report.on, Self.matches(report, urlConversation: page.urlConversation), let conversation = report.conversation
                    else { return nil }
                    return location(page.project.home, conversation)
                } ?? (page.report == nil && !page.project.home.isEmpty ? page.urlConversation.map { location(page.project.home, $0) } : nil),
                addressedNumber: page.report == nil && page.project.home.isEmpty ? page.urlConversation : nil,
                pagePort: page.project.lock.port)
        }
        let copy = AgentHostCopy(name: name(page.project), instance: page.project.home, enrolled: true)
        guard let report = reports[page.project.home], Self.matches(report, urlConversation: page.urlConversation) else {
            if let view = away[page.project.home]?[Self.pageKey(page.urlConversation)] {
                return AgentHostFocus(app: page.app, copy: copy, resolvesConversation: true, allowsNewConversation: false, pageUnfocused: view)
            }
            let silent = lastClaim[page.project.home].map { now().timeIntervalSince($0) > Self.pageReportsWithin } ?? true
            return AgentHostFocus(app: page.app, copy: copy, resolvesConversation: true, allowsNewConversation: false, pageSilent: silent)
        }
        return AgentHostFocus(
            app: page.app, copy: copy, problem: report.problem,
            conversation: report.on ? report.conversation.map { location(page.project.home, $0) } : nil,
            resolvesConversation: true, allowsNewConversation: report.newConversation, pagePort: page.project.lock.port,
            reportedAt: reportedAt[page.project.home], disconnected: report.disconnected.map { location(page.project.home, $0) })
    }

    func front(among locations: [AgentHostLocation], reported: AgentHostLocation?, in app: AgentHostApp?) async -> AgentHostFront {
        guard let focus = await focusInFront(requireClaim: true), let shown = focus.conversation, let app = focus.app,
              let reported, reported == shown, locations.contains(shown)
        else { return .unknown }
        return .shown(shown, in: app)
    }

    var opensConversations: Bool { true }

    func open(_ location: AgentHostLocation, stillWanted: @escaping @MainActor () -> Bool) async -> AgentHostOpen {
        guard location.host == Self.kind.id, let project = running[location.instance], let conversation = Int(location.native) else { return .failed }
        guard stillWanted() else { return .failed }
        switch await show(project.lock.port, conversation) {
        case .changed: break
        case .refused(let why): return .refused("\(Self.kind.displayName) refused the page change: \(why)")
        case .unanswered: return .failed
        }
        guard !Task.isCancelled, stillWanted() else { return .failed }
        if let task = rememberTasks[location.instance] {
            await task.value
            guard !Task.isCancelled, stillWanted() else { return .failed }
        }
        if stillWanted(), let window = lastWindow[location.instance], await activate(window, stillWanted) {
            switch await view(of: project, in: window) {
            case .page: return .opened
            case .unknown: return !Task.isCancelled && stillWanted() ? .requested : .failed
            case .elsewhere: break
            }
        }
        guard !Task.isCancelled, stillWanted(), let page = Self.page(port: project.lock.port, conversation: conversation) else { return .failed }
        Log.agents.info("\(Self.kind.displayName, privacy: .public) open found no window showing the project's page; opening it")
        return openPage(page) ? .requested : .refused("No browser opened \(name(project))\u{2019}s page.")
    }

    nonisolated static func page(port: Int, conversation: Int) -> URL? {
        URL(string: "http://\(pageHost):\(port)/?conversation=\(conversation)")
    }

    private enum WindowView { case page, elsewhere, unknown }

    private func view(of project: Running, in window: AgentHostApp) async -> WindowView {
        guard let front = frontApp(), front.pid == window.pid, front.window == window.window, let url = await documentURL(front) else { return .unknown }
        return Self.isLocalPage(url) && url.port == project.lock.port ? .page : .elsewhere
    }

    func rename(_ location: AgentHostLocation, to name: String) async -> Bool {
        guard location.host == Self.kind.id, let project = running[location.instance], let id = Int(location.native),
              let conversation = listed[location.instance]?.first(where: { $0.id == location.native }), conversation.handle == nil
        else { return false }
        return await retitle(project.lock.port, id, name)
    }

    nonisolated static func readProjects(_ setups: [String]) async -> [Running] {
        await Task.detached {
            var found: [Running] = []
            for setup in setups {
                let folder = (setup as NSString).appendingPathComponent(UltimateProjects.projectsFolder)
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
                for name in names.sorted() where !name.hasPrefix(".") {
                    let path = (folder as NSString).appendingPathComponent(name)
                    guard let resolved = realpath(path, nil) else { continue }
                    let home = String(cString: resolved)
                    free(resolved)
                    guard let data = FileManager.default.contents(atPath: (home as NSString).appendingPathComponent(UltimateProjects.lockFile)),
                          let lock = UltimateProjects.lock(data), alive(lock.pid)
                    else { continue }
                    let project = FileManager.default.contents(atPath: (home as NSString).appendingPathComponent(UltimateProjects.projectFile))
                        .flatMap(UltimateProjects.project)
                    found.append(Running(home: home, project: project, lock: lock))
                }
            }
            return found
        }.value
    }

    nonisolated static func readConversations(
        _ home: String, port: Int, list: @escaping @Sendable (Int) async -> Data? = UltimateHost.list
    ) async -> Listing {
        let slug = KeyScribePaths.variant.connectorSlug
        let installed = await Task.detached {
            let config = URL(fileURLWithPath: home).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("extensions").appendingPathComponent(slug).appendingPathComponent("keyscribe.json")
            return FileManager.default.fileExists(atPath: config.path)
        }.value
        if installed, let answer = await list(port), let found = UltimateProjects.listed(answer) { return .connector(found) }
        let file = await Task.detached {
            FileManager.default.contents(atPath: (home as NSString).appendingPathComponent(UltimateProjects.conversationsFile))
                .flatMap(UltimateProjects.conversations)
        }.value
        return .file(file, connectorFailed: installed)
    }

    nonisolated static let startupGrace: TimeInterval = 30

    nonisolated static func silentProject(setup: String) async -> String? {
        for project in await readProjects([setup]) {
            let lock = (project.home as NSString).appendingPathComponent(UltimateProjects.lockFile)
            guard let started = (try? FileManager.default.attributesOfItem(atPath: lock))?[.modificationDate] as? Date,
                  Date().timeIntervalSince(started) > startupGrace
            else { continue }
            if let answer = await list(port: project.lock.port), UltimateProjects.listed(answer) != nil { continue }
            return project.project?.name ?? (project.home as NSString).lastPathComponent
        }
        return nil
    }

    private nonisolated static func list(port: Int) async -> Data? {
        await post(port: port, path: "/api/extensions/\(KeyScribePaths.variant.connectorSlug)/actions/list", body: ["args": [:]])
    }

    nonisolated static func alive(_ pid: Int) -> Bool {
        kill(pid_t(pid), 0) == 0 || errno == EPERM
    }

    nonisolated static let requestTimeout: TimeInterval = 2
    nonisolated static let refusalLimit = 200

    private nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    nonisolated static func show(port: Int, conversation: Int) async -> PageChange {
        let change: [String: Any] = ["shell.surface": "agent", "shell.conversation": conversation, "ext.side-chat.front": NSNull()]
        let body: [String: Any] = ["ops": change.sorted { $0.key < $1.key }.map { ["key": $0.key, "value": $0.value] }, "set": change]
        return switch await send(port: port, path: "/api/ui", body: body) {
        case .answered: .changed
        case .refused(let status, let error): .refused(error ?? "HTTP \(status)")
        case .unanswered: .unanswered
        }
    }

    nonisolated static func retitle(port: Int, conversation: Int, title: String) async -> Bool {
        await post(port: port, path: "/api/extensions/conversations/actions/rename", body: ["args": ["id": conversation, "title": title]]) != nil
    }

    private enum Reply {
        case answered(Data)
        case refused(status: Int, error: String?)
        case unanswered
    }

    private nonisolated static func post(port: Int, path: String, body: [String: Any], timeout: TimeInterval = requestTimeout) async -> Data? {
        guard case .answered(let data) = await send(port: port, path: path, body: body, timeout: timeout) else { return nil }
        return data
    }

    private nonisolated static func send(port: Int, path: String, body: [String: Any], timeout: TimeInterval = requestTimeout) async -> Reply {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)"), let data = try? JSONSerialization.data(withJSONObject: body) else { return .unanswered }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("http://127.0.0.1:\(port)", forHTTPHeaderField: "Origin")
        request.httpBody = data
        guard let (answer, response) = try? await session.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode
        else { return .unanswered }
        guard (200..<300).contains(status) else {
            Log.agents.info("Ultimate answered \(status, privacy: .public) to \(path, privacy: .public)")
            let error = ((try? JSONSerialization.jsonObject(with: answer) as? [String: Any])?["error"] as? String)
                .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(refusalLimit)) }
            return .refused(status: status, error: error?.isEmpty == false ? error : nil)
        }
        return .answered(answer)
    }

    static func frontApp() -> AgentHostApp? {
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier else { return nil }
        let process = AXApplication.onMain(app.processIdentifier)
        AXUIElementSetMessagingTimeout(process, 0.05)
        var focused: CFTypeRef?
        let window = AXUIElementCopyAttributeValue(process, kAXFocusedWindowAttribute as CFString, &focused) == .success
            && focused.map { CFGetTypeID($0) == AXUIElementGetTypeID() } == true
            ? AXWindowID.of(focused as! AXUIElement).flatMap { AXWindowID.owned($0, by: app.processIdentifier, in: process) }.map { "cg:\($0)" } : nil
        return AgentHostApp(bundle: bundle, pid: Int(app.processIdentifier), name: app.localizedName ?? bundle, window: window, path: app.bundleURL?.path)
    }

    nonisolated static func pageURL(in seen: [(attribute: String, url: URL)]) -> URL? {
        seen.first { isLocalPage($0.url) }?.url ?? seen.first { $0.attribute == kAXDocumentAttribute as String }?.url
    }

    nonisolated static func documentURL(_ app: AgentHostApp) async -> URL? {
        await Task.detached {
            guard let process = AXApplication.element(pid_t(app.pid)) else { return nil }
            AXUIElementSetMessagingTimeout(process, 0.05)
            var focused: CFTypeRef?
            guard AXUIElementCopyAttributeValue(process, kAXFocusedWindowAttribute as CFString, &focused) == .success,
                  let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
            let window = focused as! AXUIElement
            guard let id = AXWindowID.of(window), AXWindowID.owner(id) == pid_t(app.pid), "cg:\(id)" == app.window else { return nil }
            var queue: [(AXUIElement, Int)] = [(window, 0)]
            let deadline = Date().addingTimeInterval(0.3)
            var visited = 0
            var seen: [(attribute: String, url: URL)] = []
            while !queue.isEmpty, visited < 100, Date() < deadline {
                guard !Task.isCancelled else { return nil }
                let (element, depth) = queue.removeFirst()
                visited += 1
                AXUIElementSetMessagingTimeout(element, 0.02)
                for attribute in [kAXDocumentAttribute as String, "AXURL"] {
                    var value: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
                          let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:)) else { continue }
                    seen.append((attribute, url))
                    if Self.isLocalPage(url) { return url }
                }
                guard depth < 6 else { continue }
                var children: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success {
                    queue.append(contentsOf: ((children as? [AXUIElement]) ?? []).prefix(100 - visited).map { ($0, depth + 1) })
                }
            }
            return Self.pageURL(in: seen)
        }.value
    }

    static func activate(_ app: AgentHostApp, stillWanted: @escaping @MainActor () -> Bool) async -> Bool {
        guard let window = app.window else { return false }
        let target = VoiceCommandCatalog.Window(bundleId: app.bundle, appName: app.name, pid: Int32(app.pid), id: window, title: "")
        let result = await LiveVoiceCommandSystem().focusWindow(target, stillWanted: stillWanted)
        return result == .focused || result == .alreadyFrontmost
    }
}
