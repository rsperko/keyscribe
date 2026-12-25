import AppKit
import Foundation
import KeyScribeKit

struct FrontApp: Equatable, Sendable {
    var bundle: String
    var pid: Int
    var name: String
    var window: String? = nil
}

enum TerminalRead: Equatable, Sendable {
    case value(String)
    case notAllowed
    case neverAsked
    case failed
}

struct AgentFrontCandidate: Equatable, Sendable {
    var id: String
    var pid: Int
    var environment: [String: String] = [:]
}

struct FrontSession: Equatable, Sendable {
    var id: String
    var app: FrontApp
}

enum FrontAnswer: Equatable, Sendable {
    case shown(FrontSession, pane: FrontPane? = nil)
    case several(ids: [String], app: FrontApp, pane: FrontPane)
    case nothing
    case unread
    case neverAsked(bundle: String, name: String)
    case refused(String)

    var isUnread: Bool {
        switch self {
        case .unread, .neverAsked: true
        case .shown, .several, .nothing, .refused: false
        }
    }

    var session: FrontSession? {
        if case .shown(let session, _) = self { session } else { nil }
    }
}

protocol AgentFronting: Sendable {
    func focusProblem() async -> String?
    func shown(among agents: [AgentFrontCandidate], asking: @escaping @MainActor @Sendable (String) -> Void) async -> FrontSession?
    func answer(among agents: [AgentFrontCandidate], asking: @escaping @MainActor @Sendable (String) -> Void) async -> FrontAnswer
    func refusal() async -> String?
}

extension AgentFronting {
    func focusProblem() async -> String? { nil }
    func refusal() async -> String? { nil }

    func answer(among agents: [AgentFrontCandidate], asking: @escaping @MainActor @Sendable (String) -> Void) async -> FrontAnswer {
        await shown(among: agents, asking: asking).map { .shown($0) } ?? .nothing
    }
}

struct AgentFront: AgentFronting, Sendable {
    typealias Read = @Sendable (_ app: String, _ pid: Int, _ body: String, _ asking: @escaping @Sendable () async -> Void) async -> TerminalRead

    static func withoutAsking(_ surfaces: ResolvedSurfaces) -> AgentFront {
        AgentFront(
            surfaces: surfaces, frontmost: { AgentFront.frontmost(withWindow: false) },
            read: { app, pid, body, _ in await TerminalScripting.read(app, pid: pid, body: body, asking: {}, mayAsk: false) },
            confirming: false)
    }

    static func confirmingWithoutAsking(_ surfaces: ResolvedSurfaces) -> AgentFront {
        AgentFront(
            surfaces: surfaces,
            read: { app, pid, body, _ in await TerminalScripting.read(app, pid: pid, body: body, asking: {}, mayAsk: false) })
    }

    let surfaces: ResolvedSurfaces
    var frontmost: @MainActor @Sendable () -> FrontApp?
    var read: Read
    var facts: @Sendable () -> TerminalFacts
    var confirming: Bool

    init(
        surfaces: ResolvedSurfaces, frontmost: @escaping @MainActor @Sendable () -> FrontApp? = { AgentFront.frontmost() },
        read: @escaping Read = { await TerminalScripting.read($0, pid: $1, body: $2, asking: $3) },
        facts: (@Sendable () -> TerminalFacts)? = nil, confirming: Bool = true
    ) {
        self.surfaces = surfaces
        self.frontmost = frontmost
        self.read = read
        self.facts = facts ?? { SystemTerminalFacts(environmentKeys: surfaces.environmentKeys) }
        self.confirming = confirming
    }

    func focusProblem() async -> String? {
        guard case .pane(let pane) = await reading(), let tty = pane.tty,
              let processes = facts().processes(onTTY: tty) else { return nil }
        let foreground = processes.filter(\.foreground)
        let parents = Set(foreground.compactMap(\.parent))
        let names = Set(foreground.filter { !parents.contains($0.pid) }.map(\.name).filter { !$0.isEmpty }).sorted()
        guard !names.isEmpty else { return nil }
        return "The focused pane runs \(names.joined(separator: ", "))."
    }

    func reading(asking: @escaping @MainActor @Sendable (String) -> Void = { _ in }) async -> FrontReading {
        switch await confirmed(asking: asking, reported: [], { _ in () }) {
        case .success(let confirmed): .pane(confirmed.pane)
        case .failure(let why): .unknown(why)
        }
    }

    func check(
        agent pid: Int, environment: [String: String] = [:], asking: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) async -> FrontCheck {
        let (facts, surfaces) = (facts, surfaces)
        let result = await confirmed(asking: asking, reported: [environment]) { reading in
            await Task.detached {
                reading.check(agent: pid, facts: facts().reporting(environment, for: pid, keeping: surfaces.environmentKeys), surfaces: surfaces)
            }.value
        }
        switch result {
        case .success(let confirmed): return confirmed.value
        case .failure(let why): return .unknown(why)
        }
    }

    func shown(
        among agents: [AgentFrontCandidate], asking: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) async -> FrontSession? {
        await answer(among: agents, asking: asking).session
    }

    func answer(
        among agents: [AgentFrontCandidate], asking: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) async -> FrontAnswer {
        let (facts, surfaces) = (facts, surfaces)
        let result = await confirmed(asking: asking, reported: agents.map(\.environment)) { reading in
            await Task.detached {
                agents.filter {
                    reading.check(
                        agent: $0.pid, facts: facts().reporting($0.environment, for: $0.pid, keeping: surfaces.environmentKeys),
                        surfaces: surfaces) == .shown
                }.map(\.id).sorted()
            }.value
        }
        switch result {
        case .success(let confirmed):
            switch confirmed.value.count {
            case 0: return .nothing
            case 1: return .shown(FrontSession(id: confirmed.value[0], app: confirmed.app), pane: confirmed.pane)
            default: return .several(ids: confirmed.value, app: confirmed.app, pane: confirmed.pane)
            }
        case .failure(.unreadable(_)), .failure(.processesUnreadable):
            return .unread
        case .failure(.neverAsked(let bundle, let name)):
            return .neverAsked(bundle: bundle, name: name)
        case .failure(.otherMachine(let multiplexer, let machine)):
            return .refused(Self.otherMachineLine(multiplexer, machine))
        case .failure(.otherWindow(let multiplexer, let machine)):
            return .refused(Self.otherWindowLine(multiplexer, machine))
        case .failure:
            return .nothing
        }
    }

    func refusal() async -> String? {
        var once = self
        once.confirming = false
        switch await once.reading() {
        case .unknown(.otherMachine(let multiplexer, let machine)): return Self.otherMachineLine(multiplexer, machine)
        case .unknown(.otherWindow(let multiplexer, let machine)): return Self.otherWindowLine(multiplexer, machine)
        default: return nil
        }
    }

    static func otherWindowLine(_ multiplexer: String, _ machine: String?) -> String {
        let shows = machine.map { "this Mac\u{2019}s panes rather than \($0)" } ?? "this Mac\u{2019}s panes"
        return "\(multiplexer) didn\u{2019}t confirm this window shows \(shows), so \(Branding.appName) can\u{2019}t tell which pane is in front."
    }

    static func otherMachineLine(_ multiplexer: String, _ machine: String?) -> String {
        "\(multiplexer) is showing \(machine ?? "another machine"), and \(Branding.appName) can only send to conversations on this Mac."
    }

    private struct Confirmed<Value: Sendable>: Sendable {
        var app: FrontApp
        var pane: FrontPane
        var value: Value
    }

    private func confirmed<Value: Sendable>(
        asking: @escaping @MainActor @Sendable (String) -> Void, reported: [[String: String]],
        _ evaluate: @escaping @Sendable (FrontReading) async -> Value
    ) async -> Result<Confirmed<Value>, FrontUnknown> {
        guard let app = await frontmost() else { return .failure(.noTerminal) }
        guard let route = surfaces.terminal(app.bundle) else { return .failure(.unsupported(app.bundle)) }
        let first = await surface(app, route, reported: reported, asking: { await asking(app.name) })
        guard case .pane(let pane) = first else { return .failure(Self.reason(first)) }
        let value = await evaluate(first)
        guard confirming else { return .success(Confirmed(app: app, pane: pane, value: value)) }
        let second = await surface(app, route, reported: reported, asking: {})
        guard case .pane = second else { return .failure(Self.reason(second)) }
        guard second == first, await frontmost() == app else { return .failure(.changed) }
        return .success(Confirmed(app: app, pane: pane, value: value))
    }

    private func surface(
        _ app: FrontApp, _ route: any TerminalRoute, reported: [[String: String]], asking: @escaping @Sendable () async -> Void
    ) async -> FrontReading {
        let (facts, panes) = (facts, surfaces.multiplexers)
        guard let script = route.frontScript else {
            return await Task.detached {
                let facts = facts()
                guard let step = route.readFront(appPid: app.pid, facts: facts, reported: reported) else { return .unknown(.unsupported(app.bundle)) }
                return FrontPanes.read(step, app: app.bundle, facts: facts, panes: panes)
            }.value
        }
        let answer: String
        switch await read(app.bundle, app.pid, script, asking) {
        case .value(let value): answer = value
        case .notAllowed: return .unknown(.notAllowed(app.bundle))
        case .neverAsked: return .unknown(.neverAsked(app.bundle, name: app.name))
        case .failed: return .unknown(.unreadable(app.bundle))
        }
        return await Task.detached { FrontPanes.read(answer: answer, from: route, app: app.bundle, appPid: app.pid, facts: facts(), panes: panes) }.value
    }

    private static func reason(_ reading: FrontReading) -> FrontUnknown {
        if case .unknown(let why) = reading { return why }
        return .changed
    }

    @MainActor
    static func frontmost(withWindow: Bool = true) -> FrontApp? {
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier else { return nil }
        let window = withWindow ? ContextProbe.focusedState(pid: app.processIdentifier).windowId : nil
        return FrontApp(bundle: bundle, pid: Int(app.processIdentifier), name: app.localizedName ?? bundle, window: window)
    }
}
