import Foundation

struct HerdrRoute: PaneRoute {
    static let socketKey = HerdrPlaces.socketKey
    static let paneKey = HerdrPlaces.paneKey
    let name = "herdr"
    let processName = HerdrPlaces.processName
    static let configKey = "XDG_CONFIG_HOME"
    static let stateKey = "XDG_STATE_HOME"
    let environmentKeys = [socketKey, paneKey, configKey, stateKey]

    func open(_ server: TerminalProcess, inner: ArraySlice<TerminalProcess>, facts: TerminalFacts) -> Opening? {
        layer(server: server, inner: inner, facts: facts).map { Opening([.layer($0.layer)], next: $0.client) }
    }

    func isClient(_ process: TerminalProcess) -> Bool { process.name == processName && Self.clientSession(process.arguments) != nil }

    func front(client: TerminalProcess, tty: String, facts: TerminalFacts) -> FrontStep {
        guard let session = Self.clientSession(client.arguments) else { return .unknown(.multiplexer(name)) }
        let socket = Self.sessions(client.executable, config: Self.config(of: client), facts: facts)?
            .sessions.first { $0.name == session }?.socket_path
        let state = Self.clientState(client, facts: facts)
        let selected = state.flatMap { Self.selectedMachine(in: $0, facts: facts) }
        let label = { selected.flatMap { Self.label(of: $0, in: state, facts: facts) } }
        if selected != nil || Self.mayShowAnotherMachine(client, facts: facts) {
            switch socket.map({ Self.shownIn(client, socket: $0, facts: facts) }) ?? .unasked {
            case .thisWindow: break
            case .noWindow: return .unknown(.otherMachine(name, machine: label()))
            case .anotherWindow, .busy: return .unknown(.otherWindow(name, machine: label()))
            case .unasked:
                if selected != nil { return .unknown(.otherMachine(name, machine: label())) }
            }
        }
        guard let socket, let inner = Self.focusedTTY(executable: client.executable, socket: socket, facts: facts)
        else { return .unknown(.multiplexer(name)) }
        return .tty(inner)
    }

    private func layer(server: TerminalProcess, inner: ArraySlice<TerminalProcess>, facts: TerminalFacts) -> (layer: PaneLayer, client: Int?)? {
        guard server.name == processName, server.arguments.dropFirst().first == "server",
              let pane = TerminalRoutes.nearest(Self.socketKey, in: inner), let socket = pane.environment[Self.socketKey]
        else { return nil }
        let client = client(of: socket, config: Self.config(of: server.argumentsReadable ? server : pane), server: server, facts: facts)
        guard let id = pane.environment[Self.paneKey] else { return (.unresolved(name), client) }
        let focus = PaneCommand(["/usr/bin/env", "\(Self.socketKey)=\(socket)", server.executable, "agent", "focus", id])
        return (PaneLayer(name, commands: [focus]), client)
    }

    func titleRead(_ server: TerminalProcess, inner: ArraySlice<TerminalProcess>, facts: TerminalFacts) -> TitleRead? {
        guard server.name == processName, server.arguments.dropFirst().first == "server",
              let carrier = TerminalRoutes.nearest(Self.socketKey, in: inner), let socket = carrier.environment[Self.socketKey],
              !socket.isEmpty, let pane = carrier.environment[Self.paneKey], !pane.isEmpty
        else { return nil }
        let argv = HerdrPlaces.listCommands(socket: socket, executable: server.executable).panes
        return TitleRead(route: name, source: .command(argv), pane: [pane])
    }

    func title(answer: String, pane: [String]) -> String? {
        pane.first.flatMap { HerdrPlaces.programTitle(ofPane: $0, in: answer) }
    }

    private struct Sessions: Decodable {
        struct Session: Decodable {
            var name: String
            var socket_path: String
        }
        var sessions: [Session]
    }

    private static func config(of process: TerminalProcess) -> String? {
        process.environment[configKey].flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func sessions(_ executable: String, config: String?, facts: TerminalFacts) -> Sessions? {
        let list = [executable, "session", "list", "--json"]
        return TerminalRoutes.decode(Sessions.self, facts.run(config.map { ["/usr/bin/env", "\(configKey)=\($0)"] + list } ?? list))
    }

    private func client(of socket: String, config: String?, server: TerminalProcess, facts: TerminalFacts) -> Int? {
        guard let list = Self.sessions(server.executable, config: config, facts: facts),
              let name = list.sessions.first(where: { $0.socket_path == socket })?.name,
              let herdrs = facts.processes(named: processName)
        else { return nil }
        let clients = herdrs.filter { $0.tty != nil && Self.clientSession($0.arguments) == name && Self.config(of: $0) == config }
        return TerminalRoutes.steadiest(clients.map(\.pid), preferring: server.parent)
    }

    static func clientSession(_ arguments: [String]) -> String? {
        var rest = Array(arguments.dropFirst())
        var session = "default"
        if let flag = rest.firstIndex(of: "--session") {
            guard flag + 1 < rest.count else { return nil }
            session = rest[flag + 1]
            rest.removeSubrange(flag...(flag + 1))
        }
        if rest.count == 3, rest[0] == "session", rest[1] == "attach" { return rest[2] }
        return rest.isEmpty ? session : nil
    }

    private struct Selection: Decodable { var selected_profile: String? }

    private struct Endpoints: Decodable {
        struct Machine: Decodable {
            var id: String
            var label: String?
        }
        var ssh: [Machine]
    }

    private enum Shown { case thisWindow, anotherWindow, noWindow, busy, unasked }

    private struct TitleReply: Decodable {
        struct Result: Decodable { var reason: String }
        var result: Result
    }

    static let titleLimit: Duration = .milliseconds(500)
    static let herdrTitleScalars = 200
    private static let titleChecks = NSLock()
    nonisolated(unsafe) private static var titleCheckBySocket: [String: NSLock] = [:]

    private static func titleCheck(on socket: String) -> NSLock {
        titleChecks.withLock {
            if let lock = titleCheckBySocket[socket] { return lock }
            let lock = NSLock()
            titleCheckBySocket[socket] = lock
            return lock
        }
    }

    private static func shownIn(_ client: TerminalProcess, socket: String, facts: TerminalFacts) -> Shown {
        let deadline = ContinuousClock.now + titleLimit
        let limit = Double(titleLimit.components.seconds) + Double(titleLimit.components.attoseconds) / 1e18
        let check = titleCheck(on: socket)
        guard let app = terminalApp(of: client, facts: facts) else { return .unasked }
        guard check.lock(before: Date(timeIntervalSinceNow: limit)) else { return .busy }
        defer { check.unlock() }
        guard let shown = facts.windowTitle(appPid: app) else { return .unasked }
        let code = hiddenCode()
        var base = Array(shown.unicodeScalars)
        while let last = base.last, codeScalars.contains(last) { base.removeLast() }
        let title = String(String.UnicodeScalarView(base.prefix(herdrTitleScalars - code.unicodeScalars.count))) + code
        let reason = titleRequest(socket: socket, method: "client.window_title.set", title: title, facts: facts)
        defer { _ = titleRequest(socket: socket, method: "client.window_title.clear", title: nil, facts: facts) }
        switch reason {
        case "no_foreground_client": return .noWindow
        case "set":
            let left = max(deadline - ContinuousClock.now, .zero)
            return facts.waitForWindowTitle(appPid: app, containing: code, within: left).map { $0 ? .thisWindow : .anotherWindow } ?? .unasked
        default: return .unasked
        }
    }

    private static func titleRequest(socket: String, method: String, title: String?, facts: TerminalFacts) -> String? {
        var request: [String: Any] = ["id": UUID().uuidString, "method": method, "params": [String: String]()]
        if let title { request["params"] = ["title": title] }
        guard let data = try? JSONSerialization.data(withJSONObject: request),
              let reply = facts.request(socket: socket, line: String(decoding: data, as: UTF8.self))
        else { return nil }
        return try? JSONDecoder().decode(TitleReply.self, from: Data(reply.utf8)).result.reason
    }

    private static let codeScalars: [Unicode.Scalar] = ["\u{200B}", "\u{200C}"]

    private static func hiddenCode() -> String {
        let bits = withUnsafeBytes(of: UUID().uuid) { Array($0.prefix(6)) }.flatMap { byte in (0..<8).map { (byte >> $0) & 1 } }
        return String(String.UnicodeScalarView(bits.map { codeScalars[Int($0)] }))
    }

    private static func terminalApp(of client: TerminalProcess, facts: TerminalFacts) -> Int? {
        var next = client.parent
        for _ in 0..<32 {
            guard let pid = next, let process = facts.process(pid) else { return nil }
            if process.app != nil { return pid }
            next = process.parent
        }
        return nil
    }

    private static func mayShowAnotherMachine(_ client: TerminalProcess, facts: TerminalFacts) -> Bool {
        guard let children = facts.children(of: client.pid) else { return true }
        return children.contains { !$0.argumentsReadable || $0.arguments.contains { $0.contains("remote-client-bridge") } }
    }

    private static func clientState(_ client: TerminalProcess, facts: TerminalFacts) -> String? {
        let state = client.environment[stateKey].flatMap { $0.hasPrefix("/") ? $0 : nil }
            ?? facts.homeDirectory.map { $0 + "/.local/state" }
        return state.map { $0 + "/herdr/client" }
    }

    private static func selectedMachine(in folder: String, facts: TerminalFacts) -> String? {
        guard let id = TerminalRoutes.decode(Selection.self, facts.run(["/bin/cat", folder + "/endpoint-selection.json"]))?.selected_profile,
              !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return id
    }

    private static func label(of machine: String, in folder: String?, facts: TerminalFacts) -> String? {
        guard let folder else { return nil }
        let machines = TerminalRoutes.decode(Endpoints.self, facts.run(["/bin/cat", folder + "/endpoints.json"]))
        let label = machines?.ssh.first { $0.id == machine }?.label?.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.flatMap { $0.isEmpty ? nil : $0 }
    }

    private struct Panes: Decodable {
        struct Result: Decodable { var panes: [Pane] }
        struct Pane: Decodable {
            var pane_id: String
            var focused: Bool
        }
        var result: Result
    }

    private struct ProcessInfo: Decodable {
        struct Result: Decodable { var process_info: Info }
        struct Info: Decodable { var shell_pid: Int }
        var result: Result
    }

    private static func focusedTTY(executable: String, socket: String, facts: TerminalFacts) -> String? {
        let herdr = ["/usr/bin/env", "-u", paneKey, "\(socketKey)=\(socket)", executable]
        guard let panes = TerminalRoutes.decode(Panes.self, facts.run(herdr + ["pane", "list"])) else { return nil }
        let focused = panes.result.panes.filter(\.focused)
        guard focused.count == 1,
              let info = TerminalRoutes.decode(ProcessInfo.self, facts.run(herdr + ["pane", "process-info", "--pane", focused[0].pane_id]))
        else { return nil }
        return facts.process(info.result.process_info.shell_pid)?.tty
    }
}
