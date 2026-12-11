import Foundation
import Testing
@testable import KeyScribeKit

struct TerminalRoutesTests {
    final class Facts: TerminalFacts, @unchecked Sendable {
        var table: [Int: TerminalProcess] = [:]
        var outputs: [[String]: String] = [:]
        var owners: [String: [String: Int]] = [:]
        var listening: [Int: Set<String>] = [:]
        var socketsUnreadable = false
        var unreadableTTYs: Set<String> = []
        var childrenUnreadable = false
        var namesUnreadable = false
        private(set) var ran: [[String]] = []

        @discardableResult
        func add(
            _ pid: Int, parent: Int?, tty: String? = nil, _ arguments: [String], executable: String? = nil,
            environment: [String: String] = [:], app: String? = nil, foreground: Bool = true
        ) -> Facts {
            table[pid] = TerminalProcess(
                pid: pid, parent: parent, tty: tty, arguments: arguments, environment: environment,
                executable: executable ?? arguments.first ?? "", app: app, foreground: foreground)
            return self
        }

        func process(_ pid: Int) -> TerminalProcess? { table[pid] }
        func processes(named name: String) -> [TerminalProcess]? {
            guard !namesUnreadable else { return nil }
            return table.values.filter { ($0.executable as NSString).lastPathComponent == name }.sorted { $0.pid < $1.pid }
        }
        func processes(onTTY tty: String) -> [TerminalProcess]? {
            guard !unreadableTTYs.contains(tty) else { return nil }
            return table.values.filter { $0.tty == tty }.sorted { $0.pid < $1.pid }
        }
        func children(of pid: Int) -> [TerminalProcess]? {
            guard !childrenUnreadable else { return nil }
            return table.values.filter { $0.parent == pid }.sorted { $0.pid < $1.pid }
        }
        func socketOwners(in directory: String) -> [String: Int]? { owners[directory] }
        func listeningSockets(of pid: Int) -> Set<String>? {
            guard !socketsUnreadable, table[pid] != nil else { return nil }
            return listening[pid] ?? []
        }
        var homeDirectory: String? = "/Users/me"
        private let shared = NSLock()
        func run(_ argv: [String]) -> (status: Int32, output: String) {
            let (result, times, hook): ((status: Int32, output: String), Int, (([String], Int) -> Void)?) = shared.withLock {
                ran.append(argv)
                return (outputs[argv].map { (Int32(0), $0) } ?? (Int32(1), ""), ran.filter { $0 == argv }.count, onRun)
            }
            hook?(argv, times)
            return result
        }

        var titles: [Int: String] = [:]
        var titleReplies: [String: String] = [:]
        var titleLandsIn: Int?
        var socketUnreachable = false
        var lostReplies: Set<String> = []
        var onSet: ((_ requests: Int) -> Void)?
        var whileWaiting: (() -> Void)?
        var onRun: ((_ argv: [String], _ times: Int) -> Void)?
        private(set) var waitLimits: [Duration] = []
        private(set) var requests: [(socket: String, method: String, title: String?)] = []
        func request(socket: String, line: String) -> String? {
            let (reply, set, count, hook) = shared.withLock { () -> (String?, Bool, Int, ((Int) -> Void)?) in
                let (reply, set) = answer(socket: socket, line: line)
                return (reply, set, requests.count, onSet)
            }
            if set { hook?(count) }
            return reply
        }
        private func answer(socket: String, line: String) -> (String?, Bool) {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let method = json["method"] as? String
            else { return (nil, false) }
            let title = (json["params"] as? [String: Any])?["title"] as? String
            requests.append((socket, method, title))
            guard !socketUnreachable else { return (nil, false) }
            let reason = titleReplies[method] ?? (method == "client.window_title.set" ? "set" : "cleared")
            if reason == "set", let window = titleLandsIn, let title {
                if shownBefore[window] == nil { shownBefore[window] = titles[window] }
                titles[window] = String(String.UnicodeScalarView(title.unicodeScalars.prefix(HerdrRoute.herdrTitleScalars)))
            }
            let set = method == "client.window_title.set"
            guard !lostReplies.contains(method) else { return (nil, set) }
            if method == "client.window_title.clear", let window = titleLandsIn, let before = shownBefore.removeValue(forKey: window) { titles[window] = before }
            return (#"{"id":"\#(json["id"] ?? "")","result":{"type":"client_window_title","changed":true,"reason":"\#(reason)"}}"#, set)
        }
        private var shownBefore: [Int: String?] = [:]
        func windowTitle(appPid: Int) -> String? { shared.withLock { titles[appPid] } }
        func waitForWindowTitle(appPid: Int, containing text: String, within limit: Duration) -> Bool? {
            let wait: (() -> Void)? = shared.withLock { waitLimits.append(limit); defer { whileWaiting = nil }; return whileWaiting }
            wait?()
            return shared.withLock { titles[appPid] }.map { ($0 as NSString).range(of: text, options: .literal).location != NSNotFound }
        }
    }

    private static let ghostty = "com.mitchellh.ghostty"
    private static let herdr = "/opt/homebrew/bin/herdr"
    private static let tmux = "/opt/homebrew/bin/tmux"
    private static let herdrSocket = "/Users/me/.config/herdr/herdr.sock"

    private static func herdrLayer(socket: String = herdrSocket, pane: String = "w1:p2") -> OpenAction {
        .layer(PaneLayer("herdr", commands: [PaneCommand(["/usr/bin/env", "HERDR_SOCKET_PATH=\(socket)", herdr, "agent", "focus", pane])]))
    }

    private static func tmuxLayer(client: String) -> OpenAction {
        let tmux = [Self.tmux, "-S", "/private/tmp/tmux-501/default"]
        return .layer(PaneLayer("tmux", commands: [
            PaneCommand(tmux + ["select-window", "-t", "%4"]), PaneCommand(tmux + ["select-pane", "-t", "%4"]),
            PaneCommand(tmux + ["switch-client", "-c", client, "-t", "%4"]),
        ]))
    }

    @Test func anAgentInAGhosttyTabSelectsItsTerminalByTty() {
        let facts = Facts()
            .add(30, parent: 20, tty: "/dev/ttys004", ["claude"])
            .add(20, parent: 10, tty: "/dev/ttys004", ["/usr/bin/login", "-flp", "me"])
            .add(10, parent: 1, ["/Applications/Ghostty.app/Contents/MacOS/ghostty"], app: Self.ghostty)
        #expect(TerminalRoutes.plan(agent: 30, facts: facts) == ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys004"]))
    }

    @Test func aWrapperPtyBetweenTheAgentAndTheTerminalStillReachesTheTerminalsTab() {
        let facts = Facts()
            .add(40, parent: 30, tty: "/dev/ttys060", ["claude"])
            .add(30, parent: 20, tty: "/dev/ttys058", ["python3", "ptywrap.py"])
            .add(20, parent: 10, tty: "/dev/ttys058", ["/usr/bin/login"])
            .add(10, parent: 1, ["ghostty"], app: Self.ghostty)
        #expect(TerminalRoutes.plan(agent: 40, facts: facts) == ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys058", "/dev/ttys060"]))
    }

    @Test func terminalAppAndITermAreSelectedTheSameWay() {
        let terminal = Facts()
            .add(30, parent: 10, tty: "/dev/ttys020", ["-zsh"])
            .add(10, parent: 1, ["Terminal"], app: "com.apple.Terminal")
        #expect(TerminalRoutes.plan(agent: 30, facts: terminal) == ScriptedTerminalRoute.terminal.open(pid: 10, ttys: ["/dev/ttys020"]))
        let iterm = Facts()
            .add(30, parent: 10, tty: "/dev/ttys021", ["-zsh"])
            .add(10, parent: 1, ["iTerm2"], app: "com.googlecode.iterm2")
        #expect(TerminalRoutes.plan(agent: 30, facts: iterm) == ScriptedTerminalRoute.iterm.open(pid: 10, ttys: ["/dev/ttys021"]))
    }

    @Test func iTermSessionsThatOutlivedAnITermRestartAreStillITerms() {
        let facts = Facts()
            .add(30, parent: 20, tty: "/dev/ttys021", ["claude"])
            .add(20, parent: 15, tty: "/dev/ttys021", ["/usr/bin/login"])
            .add(15, parent: 1, ["/Users/me/Library/Application Support/iTerm2/iTermServer-3.7.6", "/Users/me/iterm2-daemon-1.socket"])
        #expect(TerminalRoutes.plan(agent: 30, facts: facts) == ScriptedTerminalRoute.iterm.open(pid: 15, ttys: ["/dev/ttys021"]))
    }

    @Test func aHelperProcessIsClaimedOnlyWhenItsTerminalHasOneAppBecauseOtherwiseWhichAppOwnsItIsUnknown() {
        let helper = TerminalProcess(
            pid: 15, parent: 1, tty: nil, arguments: ["/opt/term/TermServer-1"], environment: [:], executable: "/opt/term/TermServer-1", app: nil)
        let single = ScriptedTerminalRoute(name: "Term", apps: ["dev.example.term"], helperPrefix: "TermServer-", front: "", body: "")
        let twins = ScriptedTerminalRoute(
            name: "Term", apps: ["dev.example.term", "dev.example.term-nightly"], helperPrefix: "TermServer-", front: "", body: "")
        #expect(single.bundle(of: helper) == "dev.example.term")
        #expect(twins.bundle(of: helper) == nil)
        #expect(!twins.claims(helper))
        #expect(twins.open(helper, inner: [], facts: Facts()) == nil)
    }

    @Test func iTermSessionsThatOutlivedAnITermRestartStillReadTheirPlaceNames() throws {
        let facts = Facts()
            .add(30, parent: 20, tty: "/dev/ttys021", ["claude"])
            .add(20, parent: 15, tty: "/dev/ttys021", ["/usr/bin/login"])
            .add(15, parent: 1, ["/Users/me/Library/Application Support/iTerm2/iTermServer-3.7.6", "/Users/me/iterm2-daemon-1.socket"])
        let helper = try #require(facts.process(15))
        let route: any TerminalRoute = try #require(ResolvedSurfaces.builtIn.terminal(named: "iTerm"))
        #expect(route.bundle(of: helper) == "com.googlecode.iterm2")
        #expect(route.claims(helper))
        #expect(TerminalPlaces.walk(agent: 30, facts: facts)?.host
            == TerminalHost(route: "iTerm", app: "com.googlecode.iterm2", pid: 15, ttys: ["/dev/ttys021"]))
        #expect(TerminalPlaces.walk(agent: 30, facts: facts)?.app == "com.googlecode.iterm2")
    }

    @Test func warpOpensTheSessionsOwnFocusURL() {
        let facts = Facts()
            .add(30, parent: 20, tty: "/dev/ttys030", ["claude"], environment: ["WARP_FOCUS_URL": "warp://session/inner"])
            .add(20, parent: 10, tty: "/dev/ttys030", ["-zsh"], environment: ["WARP_FOCUS_URL": "warp://session/abc"])
            .add(10, parent: 1, ["stable"], app: "dev.warp.Warp-Stable")
        #expect(TerminalRoutes.plan(agent: 30, facts: facts) == [.select(.url("warp://session/abc")), .activate(app: "dev.warp.Warp-Stable", pid: 10)])
    }

    @Test func warpWithoutAFocusURLOnlyComesForward() {
        let facts = Facts()
            .add(30, parent: 10, tty: "/dev/ttys030", ["claude"])
            .add(10, parent: 1, ["stable"], app: "dev.warp.Warp-Stable")
        #expect(TerminalRoutes.plan(agent: 30, facts: facts) == [.activate(app: "dev.warp.Warp-Stable", pid: 10)])
    }

    @Test func anAgentInCmuxFocusesTheSurfaceItsProcessesNameThenCmuxComesForward() throws {
        let facts = Facts()
            .add(30, parent: 20, tty: "/dev/ttys050", ["pi"], environment: ["CMUX_SURFACE_ID": "7D77E5A3-\"1"])
            .add(20, parent: 10, tty: "/dev/ttys050", ["/usr/bin/login"])
            .add(10, parent: 1, ["/Applications/cmux.app/Contents/MacOS/cmux"], app: "com.cmuxterm.app")
        let plan = TerminalRoutes.plan(agent: 30, facts: facts)
        guard case .select(.script(let app, let pid, let body)) = try #require(plan.first) else {
            Issue.record("expected a script")
            return
        }
        #expect(app == "com.cmuxterm.app" && pid == 10)
        #expect(body.contains(#"terminal whose id is "7D77E5A3-\"1""#) && body.contains("focus"))
        #expect(plan.dropFirst() == [.activate(app: "com.cmuxterm.app", pid: 10)])
    }

    @Test func anAgentInTmuxInCmuxFocusesTheSurfaceItsClientRunsIn() {
        let socket = "/private/tmp/tmux-501/default"
        let facts = tmuxFacts(clients: "/dev/ttys005\t56\twork\t100\n")
        facts.table[10] = TerminalProcess(pid: 10, parent: 1, tty: nil, arguments: ["cmux"], environment: [:], executable: "cmux", app: "com.cmuxterm.app")
        facts.table[56]?.environment = ["CMUX_SURFACE_ID": "B"]
        facts.table[70]?.environment = ["CMUX_SURFACE_ID": "A"]
        let plan = TerminalRoutes.plan(agent: 70, facts: facts)
        #expect(plan.first == .layer(PaneLayer("tmux", commands: [
            PaneCommand([Self.tmux, "-S", socket, "select-window", "-t", "%4"]), PaneCommand([Self.tmux, "-S", socket, "select-pane", "-t", "%4"]),
            PaneCommand([Self.tmux, "-S", socket, "switch-client", "-c", "/dev/ttys005", "-t", "%4"]),
        ])))
        guard case .select(.script(_, _, let body)) = plan.dropFirst().first else {
            Issue.record("expected a script")
            return
        }
        #expect(body.contains(#"terminal whose id is "B""#))
    }

    @Test func anAgentInCmuxWithNoSurfaceIdInSightAsksItsConnectorThenCmuxComesForward() {
        let facts = Facts()
            .add(30, parent: 20, tty: "/dev/ttys050", ["claude"])
            .add(20, parent: 10, tty: "/dev/ttys050", ["/usr/bin/login"])
            .add(10, parent: 1, ["/Applications/cmux.app/Contents/MacOS/cmux"], app: "com.cmuxterm.app")
        #expect(TerminalRoutes.plan(agent: 30, facts: facts) == [.select(.connector("cmux")), .activate(app: "com.cmuxterm.app", pid: 10)])
    }

    @Test func aTerminalOpenHasNoRouteForIsUnsupportedAndOnlyComesForward() {
        let facts = Facts()
            .add(30, parent: 10, tty: "/dev/ttys030", ["claude"])
            .add(10, parent: 1, ["unrouted"], app: "dev.example.unrouted")
        #expect(TerminalRoutes.plan(agent: 30, facts: facts) == [.unsupported(app: "dev.example.unrouted", pid: 10)])
    }

    @Test func anAgentNoAppOwnsHasNoSteps() {
        let facts = Facts().add(30, parent: 1, ["claude"])
        #expect(TerminalRoutes.plan(agent: 30, facts: facts) == [])
        #expect(TerminalRoutes.plan(agent: 99, facts: facts) == [])
    }

    @Test func aParentLoopEnds() {
        let facts = Facts().add(30, parent: 20, ["claude"]).add(20, parent: 30, ["zsh"])
        #expect(TerminalRoutes.plan(agent: 30, facts: facts) == [])
    }

    private func herdrFacts(
        sessions: String = #"{"sessions":[{"name":"default","socket_path":"/Users/me/.config/herdr/herdr.sock"},{"name":"work","socket_path":"/Users/me/.config/herdr/sessions/work/herdr.sock"}]}"#,
        socket: String = herdrSocket, pane: String? = "w1:p2"
    ) -> Facts {
        var environment = ["HERDR_SOCKET_PATH": socket]
        environment["HERDR_PANE_ID"] = pane
        let facts = Facts()
            .add(50, parent: 45, tty: "/dev/ttys007", ["claude"], environment: environment)
            .add(45, parent: 40, tty: "/dev/ttys007", ["-zsh"])
            .add(40, parent: 1, [Self.herdr, "server"])
            .add(35, parent: 20, tty: "/dev/ttys000", [Self.herdr])
            .add(36, parent: 21, tty: "/dev/ttys009", [Self.herdr, "--session", "work"])
            .add(20, parent: 10, tty: "/dev/ttys000", ["/usr/bin/login"])
            .add(21, parent: 10, tty: "/dev/ttys009", ["/usr/bin/login"])
            .add(10, parent: 1, ["ghostty"], app: Self.ghostty)
        facts.outputs[[Self.herdr, "session", "list", "--json"]] = sessions
        return facts
    }

    @Test func anAgentInHerdrSelectsItsPaneThenTheTerminalTheHerdrClientRunsIn() {
        #expect(TerminalRoutes.plan(agent: 50, facts: herdrFacts()) == [
            Self.herdrLayer(),
        ] + ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys000"]))
    }

    @Test func aNamedHerdrSessionUsesTheClientAttachedToThatSession() {
        let socket = "/Users/me/.config/herdr/sessions/work/herdr.sock"
        #expect(TerminalRoutes.plan(agent: 50, facts: herdrFacts(socket: socket)) == [
            Self.herdrLayer(socket: socket),
        ] + ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys009"]))
    }

    @Test func aHerdrSessionKeptUnderItsOwnConfigFolderIsListedFromThatFolderToFindItsClient() {
        let socket = "/nix/config/herdr/sessions/work/herdr.sock"
        let facts = herdrFacts(sessions: #"{"sessions":[{"name":"default","socket_path":"/Users/me/.config/herdr/herdr.sock"}]}"#, socket: socket)
        facts.table[40]?.environment["XDG_CONFIG_HOME"] = "/nix/config"
        facts.table[50]?.environment["XDG_CONFIG_HOME"] = "/nix/config"
        facts.table[36]?.environment["XDG_CONFIG_HOME"] = "/nix/config"
        facts.outputs[["/usr/bin/env", "XDG_CONFIG_HOME=/nix/config", Self.herdr, "session", "list", "--json"]] =
            #"{"sessions":[{"name":"work","socket_path":"/nix/config/herdr/sessions/work/herdr.sock"}]}"#
        #expect(TerminalRoutes.plan(agent: 50, facts: facts) == [
            Self.herdrLayer(socket: socket),
        ] + ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys009"]))
    }

    @Test func twoHerdrConfigFoldersWithTheSameSessionNameEachBringForwardTheirOwnClient() {
        let socket = "/nix/config/herdr/herdr.sock"
        let facts = herdrFacts(socket: socket)
        facts.table[40]?.environment["XDG_CONFIG_HOME"] = "/nix/config"
        facts.add(38, parent: 22, tty: "/dev/ttys011", [Self.herdr], environment: ["XDG_CONFIG_HOME": "/nix/config"])
            .add(22, parent: 10, tty: "/dev/ttys011", ["/usr/bin/login"])
        facts.outputs[["/usr/bin/env", "XDG_CONFIG_HOME=/nix/config", Self.herdr, "session", "list", "--json"]] =
            #"{"sessions":[{"name":"default","socket_path":"/nix/config/herdr/herdr.sock"}]}"#
        #expect(TerminalRoutes.plan(agent: 50, facts: facts) == [
            Self.herdrLayer(socket: socket),
        ] + ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys011"]))
        #expect(TerminalRoutes.plan(agent: 50, facts: herdrFacts()).suffix(2) == ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys000"])[...])
    }

    @Test func theHerdrServersConfigFolderWinsOverOneAToolInThePaneSet() {
        let socket = "/nix/config/herdr/sessions/work/herdr.sock"
        let facts = herdrFacts(sessions: #"{"sessions":[]}"#, socket: socket)
        facts.table[40]?.environment["XDG_CONFIG_HOME"] = "/nix/config"
        facts.table[50]?.environment["XDG_CONFIG_HOME"] = "/elsewhere"
        facts.table[36]?.environment["XDG_CONFIG_HOME"] = "/nix/config"
        facts.outputs[["/usr/bin/env", "XDG_CONFIG_HOME=/nix/config", Self.herdr, "session", "list", "--json"]] =
            #"{"sessions":[{"name":"work","socket_path":"/nix/config/herdr/sessions/work/herdr.sock"}]}"#
        #expect(TerminalRoutes.plan(agent: 50, facts: facts).suffix(2) == ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys009"])[...])
    }

    @Test func aHerdrServerOnTheDefaultConfigFolderIsNotMovedByOneAToolInThePaneSet() {
        let facts = herdrFacts()
        facts.table[50]?.environment["XDG_CONFIG_HOME"] = "/tmp/scratch"
        #expect(TerminalRoutes.plan(agent: 50, facts: facts) == [
            Self.herdrLayer(),
        ] + ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys000"]))
    }

    @Test func aHerdrServerWhoseEnvironmentCannotBeReadUsesThePanesConfigFolder() {
        let socket = "/nix/config/herdr/sessions/work/herdr.sock"
        let facts = herdrFacts(sessions: #"{"sessions":[]}"#, socket: socket)
        facts.table[40]?.argumentsReadable = false
        facts.table[50]?.environment["XDG_CONFIG_HOME"] = "/nix/config"
        facts.table[36]?.environment["XDG_CONFIG_HOME"] = "/nix/config"
        facts.outputs[["/usr/bin/env", "XDG_CONFIG_HOME=/nix/config", Self.herdr, "session", "list", "--json"]] =
            #"{"sessions":[{"name":"work","socket_path":"/nix/config/herdr/sessions/work/herdr.sock"}]}"#
        #expect(TerminalRoutes.plan(agent: 50, facts: facts).suffix(2) == ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys009"])[...])
    }

    @Test func anEmptyHerdrConfigFolderIsTheDefaultOne() {
        let facts = herdrFacts()
        facts.table[50]?.environment["XDG_CONFIG_HOME"] = ""
        #expect(TerminalRoutes.plan(agent: 50, facts: facts) == [
            Self.herdrLayer(),
        ] + ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys000"]))
    }

    @Test func aHerdrPaneThatCannotBeIdentifiedStaysAnUnselectedLayer() {
        #expect(TerminalRoutes.plan(agent: 50, facts: herdrFacts(pane: nil)) == [
            .layer(.unresolved("herdr")),
        ] + ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys000"]))
    }

    @Test func severalWindowsOnOneHerdrSessionAlwaysPickTheSameOne() {
        let facts = herdrFacts()
            .add(37, parent: 21, tty: "/dev/ttys009", [Self.herdr])
            .add(34, parent: 22, tty: "/dev/ttys011", [Self.herdr])
            .add(22, parent: 10, tty: "/dev/ttys011", ["/usr/bin/login"])
        #expect(TerminalRoutes.plan(agent: 50, facts: facts).suffix(2) == ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys011"])[...])
    }

    @Test func aHerdrSessionWithNoClientSelectsItsPaneAndShowsNothing() {
        let facts = herdrFacts(sessions: #"{"sessions":[]}"#)
        #expect(TerminalRoutes.plan(agent: 50, facts: facts) == [Self.herdrLayer()])
    }

    @Test(arguments: [
        ([herdr], "default"),
        ([herdr, "--session", "work"], "work"),
        (["herdr", "session", "attach", "work"], "work"),
        ([herdr, "server"], nil),
        ([herdr, "pane", "list"], nil),
        ([herdr, "--remote", "box"], nil),
        ([herdr, "--session"], nil),
    ] as [([String], String?)])
    func herdrClientsAreRecognizedByTheSessionTheyAttach(arguments: [String], session: String?) {
        #expect(HerdrRoute.clientSession(arguments) == session)
    }

    private func tmuxFacts(clients: String) -> Facts {
        let socket = "/private/tmp/tmux-501/default"
        let facts = Facts()
            .add(70, parent: 65, tty: "/dev/ttys012", ["claude"])
            .add(65, parent: 60, tty: "/dev/ttys012", ["-zsh"], environment: ["TMUX": "\(socket),60,0"])
            .add(60, parent: 1, ["tmux", "new", "-s", "work"], executable: Self.tmux)
            .add(55, parent: 50, tty: "/dev/ttys003", ["tmux", "attach"], executable: Self.tmux)
            .add(56, parent: 51, tty: "/dev/ttys005", ["tmux", "attach"], executable: Self.tmux)
            .add(50, parent: 10, tty: "/dev/ttys003", ["-zsh"])
            .add(51, parent: 10, tty: "/dev/ttys005", ["-zsh"])
            .add(10, parent: 1, ["iTerm2"], app: "com.googlecode.iterm2")
        facts.outputs[[Self.tmux, "-S", socket, "list-panes", "-a", "-F", "#{pane_tty}\t#{pane_id}\t#{session_name}"]] =
            "/dev/ttys011\t%1\tother\n/dev/ttys012\t%4\twork\n"
        facts.outputs[[Self.tmux, "-S", socket, "list-clients", "-F", "#{client_tty}\t#{client_pid}\t#{client_session}\t#{client_activity}"]] =
            clients
        return facts
    }

    @Test func anAgentInTmuxSelectsItsPaneThroughTheClientShowingItsSession() {
        let facts = tmuxFacts(clients: "/dev/ttys003\t55\tother\t900\n/dev/ttys005\t56\twork\t100\n")
        #expect(TerminalRoutes.plan(agent: 70, facts: facts) == [
            Self.tmuxLayer(client: "/dev/ttys005"),
        ] + ScriptedTerminalRoute.iterm.open(pid: 10, ttys: ["/dev/ttys005"]))
    }

    @Test func anAgentInTmuxIsFoundWhenOnlyTheAgentReportsTmuxBecauseItsLoginShellCannotBeRead() {
        let facts = tmuxFacts(clients: "/dev/ttys003\t55\tother\t900\n/dev/ttys005\t56\twork\t100\n")
        facts.table[70]?.environment = ["TMUX": "/private/tmp/tmux-501/default,60,0"]
        facts.table[65]?.environment = [:]
        #expect(TerminalRoutes.plan(agent: 70, facts: facts) == [
            Self.tmuxLayer(client: "/dev/ttys005"),
        ] + ScriptedTerminalRoute.iterm.open(pid: 10, ttys: ["/dev/ttys005"]))
    }

    @Test func withNoClientOnItsSessionTmuxSwitchesTheMostRecentlyUsedClient() {
        let facts = tmuxFacts(clients: "/dev/ttys005\t56\tother\t100\n/dev/ttys003\t55\tother\t900\n")
        #expect(TerminalRoutes.plan(agent: 70, facts: facts) == [
            Self.tmuxLayer(client: "/dev/ttys003"),
        ] + ScriptedTerminalRoute.iterm.open(pid: 10, ttys: ["/dev/ttys003"]))
    }

    @Test func tmuxWithNoClientAttachedHasNothingToShowItIn() {
        #expect(TerminalRoutes.plan(agent: 70, facts: tmuxFacts(clients: "")) == [.layer(.unresolved("tmux"))])
    }

    private static let zellij = "/opt/homebrew/bin/zellij"
    private static let zellijSocket = "/var/folders/T/zellij-501/contract_version_1/work"

    private func zellijFacts(clients: [Int] = [80], pane: String? = "2") -> Facts {
        var environment: [String: String] = [:]
        environment["ZELLIJ_PANE_ID"] = pane
        let facts = Facts()
            .add(90, parent: 85, tty: "/dev/ttys040", ["claude"], environment: environment)
            .add(85, parent: 84, tty: "/dev/ttys040", ["/bin/zsh"])
            .add(84, parent: 1, [Self.zellij, "--server", Self.zellijSocket])
            .add(80, parent: 20, tty: "/dev/ttys041", ["zellij", "-s", "work"], executable: Self.zellij)
            .add(81, parent: 21, tty: "/dev/ttys042", ["zellij", "attach", "work"], executable: Self.zellij)
            .add(20, parent: 10, tty: "/dev/ttys041", ["/usr/bin/login"])
            .add(21, parent: 10, tty: "/dev/ttys042", ["/usr/bin/login"])
            .add(10, parent: 1, ["ghostty"], app: Self.ghostty)
        var lsof = "p84\nf5\nd0xlisten\nn\(Self.zellijSocket)\n"
        for (index, client) in clients.enumerated() {
            lsof += "f\(6 + index)\nd0xaccepted\(index)\nn\(Self.zellijSocket)\n"
            lsof += "p\(client)\nf5\nd0xclient\(index)\nn->0xaccepted\(index)\np84\n"
        }
        lsof += "p99\nf5\nd0xstranger\nn->0xelsewhere\n"
        facts.outputs[["/usr/sbin/lsof", "-U", "-a", "-c", "zellij", "-F", "pdn"]] = lsof
        facts.owners["/var/folders/T/zellij-501/contract_version_1"] = ["work": 84]
        facts.outputs[[Self.zellij, "--session", "work", "action", "list-panes", "-t", "-j"]] = #"""
            [{"id":0,"is_plugin":true,"tab_id":0,"is_floating":false,"is_suppressed":false,"is_selectable":true},
             {"id":0,"is_plugin":false,"tab_id":0,"is_floating":false,"is_suppressed":false,"is_selectable":true},
             {"id":2,"is_plugin":true,"tab_id":5,"is_floating":false,"is_suppressed":false,"is_selectable":false},
             {"id":2,"is_plugin":false,"tab_id":5,"is_floating":false,"is_suppressed":false,"is_selectable":true},
             {"id":3,"is_plugin":false,"tab_id":5,"is_floating":false,"is_suppressed":false,"is_selectable":true},
             {"id":4,"is_plugin":true,"tab_id":5,"is_floating":false,"is_suppressed":false,"is_selectable":true},
             {"id":5,"is_plugin":false,"tab_id":5,"is_floating":true,"is_suppressed":false,"is_selectable":true},
             {"id":6,"is_plugin":false,"tab_id":5,"is_floating":false,"is_suppressed":true,"is_selectable":true}]
            """#
        return facts
    }

    private static func zellijLayer(session: String = "work", confirmed: Bool = true) -> OpenAction {
        let action = [zellij, "--session", session, "action"]
        return .layer(PaneLayer("Zellij", commands: [
            PaneCommand(action + ["go-to-tab-by-id", "5"]),
            PaneCommand(action + ["hide-floating-panes", "-t", "5"], accepting: [0, 2]),
            PaneCommand(action + ["focus-next-pane"], until: FocusWalk(check: action + ["list-clients"], header: ["CLIENT_ID", "ZELLIJ_PANE_ID"], value: "terminal_2", steps: 2)),
        ], confirmed: confirmed))
    }

    @Test func anAgentInZellijSelectsItsTabAndPaneThenTheTerminalItsClientRunsIn() {
        #expect(TerminalRoutes.plan(agent: 90, facts: zellijFacts()) == [
            Self.zellijLayer(),
        ] + ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys041"]))
    }

    @Test func aZellijPaneTheAgentReportedOpensThoughItsEnvironmentCannotBeRead() {
        let facts = zellijFacts(pane: nil).reporting(["ZELLIJ_PANE_ID": "2"], for: 90)
        #expect(TerminalRoutes.plan(agent: 90, facts: facts) == [
            Self.zellijLayer(),
        ] + ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys041"]))
    }

    @Test func aRenamedZellijSessionIsOpenedUnderItsNewName() {
        let facts = zellijFacts()
        facts.owners["/var/folders/T/zellij-501/contract_version_1"] = ["renamed": 84, "work": 184]
        facts.outputs[[Self.zellij, "--session", "renamed", "action", "list-panes", "-t", "-j"]] =
            facts.outputs[[Self.zellij, "--session", "work", "action", "list-panes", "-t", "-j"]]
        #expect(TerminalRoutes.plan(agent: 90, facts: facts).first == Self.zellijLayer(session: "renamed"))
    }

    @Test func aZellijSessionInSeveralWindowsCannotConfirmWhichOneItMovedFocusIn() {
        #expect(TerminalRoutes.plan(agent: 90, facts: zellijFacts(clients: [81, 80])) == [
            Self.zellijLayer(confirmed: false),
        ] + ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys041"]))
    }

    @Test func aZellijPaneItsSessionDoesNotListIsUnresolved() {
        #expect(TerminalRoutes.plan(agent: 90, facts: zellijFacts(pane: "7")).first == .layer(.unresolved("Zellij")))
        #expect(TerminalRoutes.plan(agent: 90, facts: zellijFacts(pane: nil)).first == .layer(.unresolved("Zellij")))
    }

    @Test func aZellijPaneThatCannotBeReachedByStepppingThroughTiledPanesIsUnresolved() {
        for pane in ["5", "6"] {
            #expect(TerminalRoutes.plan(agent: 90, facts: zellijFacts(pane: pane)).first == .layer(.unresolved("Zellij")))
        }
    }

    @Test func aZellijPaneListWithoutPaneStateIsUnresolved() {
        let facts = zellijFacts()
        facts.outputs[[Self.zellij, "--session", "work", "action", "list-panes", "-t", "-j"]] =
            #"[{"id":2,"is_plugin":false,"tab_id":5}]"#
        #expect(TerminalRoutes.plan(agent: 90, facts: facts).first == .layer(.unresolved("Zellij")))
    }

    @Test func aZellijFocusWalkIsDoneOnlyWhenAWindowShowsTheTargetPaneAndUnknownWhenTheWindowsCannotBeRead() {
        let walk = FocusWalk(check: ["list-clients"], header: ["CLIENT_ID", "ZELLIJ_PANE_ID"], value: "terminal_2", steps: 1)
        #expect(walk.reached((0, "CLIENT_ID ZELLIJ_PANE_ID RUNNING_COMMAND\n1         terminal_2     claude\n")) == true)
        #expect(walk.reached((0, "CLIENT_ID ZELLIJ_PANE_ID RUNNING_COMMAND\n1         terminal_20    claude terminal_2\n")) == false)
        #expect(walk.reached((1, "CLIENT_ID ZELLIJ_PANE_ID RUNNING_COMMAND\n1         terminal_2     claude\n")) == nil)
        #expect(walk.reached((0, "")) == nil)
    }

    @Test func aFocusWalkReadsTheLastColumnOfTheHeaderItNamesAndIsUnknownWhenTheHeaderDiffers() {
        let walk = FocusWalk(check: ["clients"], header: ["WINDOW", "PANE"], value: "7", steps: 1)
        #expect(walk.reached((0, "WINDOW PANE COMMAND\nw1 7 vim notes.md\nw2 3 zsh\n")) == true)
        #expect(walk.reached((0, "WINDOW PANE\nw1 3\n")) == false)
        #expect(walk.reached((0, "COMMAND WINDOW PANE\nvim notes.md w1 7\n")) == nil)
        #expect(walk.reached((0, "WINDOW CLIENT PANE\nw1 c1 7\n")) == nil)
        #expect(walk.reached((0, "WINDOW PANE\nw1\n")) == nil)
        #expect(walk.reached((0, "WINDOW PANE\n")) == nil)
    }

    @Test func theRouteProbeShowsTheChainTheOpenPlanAndThePlacesAndNeverRunsAStepOfThePlan() throws {
        let facts = zellijFacts()
        let lines = try #require(RouteProbe.report(agent: 90, facts: facts, surfaces: .builtIn))
        #expect(lines.first == "chain=90:claude@/dev/ttys040 < 85:zsh@/dev/ttys040 < 84:zellij")
        let action = "\(Self.zellij) --session work action"
        #expect(lines.contains(
            "open layer Zellij: \(action) go-to-tab-by-id 5 ; \(action) hide-floating-panes -t 5 ; "
                + "\(action) focus-next-pane until ZELLIJ_PANE_ID=terminal_2 within 2"))
        #expect(lines.contains { $0.hasPrefix("open select script app=\(Self.ghostty) pid=10") })
        #expect(lines.contains { $0.hasPrefix("places surface=Zellij") })
        #expect(lines.contains { $0.hasPrefix("place ") && $0.contains("zellij:\(Self.zellijSocket)#pane:2") })
        #expect(lines.last == RouteProbe.skipped)
        let steps = TerminalRoutes.plan(agent: 90, facts: zellijFacts()).flatMap { action -> [[String]] in
            guard case .layer(let layer) = action else { return [] }
            return layer.commands.map(\.arguments)
        }
        #expect(!steps.isEmpty)
        #expect(Set(facts.ran).isDisjoint(with: steps))
    }

    @Test func theRouteProbeMarksAProcessWhoseNameCannotBeRead() {
        let facts = Facts().add(5, parent: 4, tty: "/dev/ttys001", ["claude"]).add(4, parent: 1, [], executable: "")
        #expect(RouteProbe.report(agent: 5, facts: facts, surfaces: .builtIn)?.first == "chain=5:claude@/dev/ttys001 < 4:?")
    }

    @Test func theRouteProbeHasNoReportForAnAgentThatIsNotRunning() {
        #expect(RouteProbe.report(agent: 999, facts: Facts(), surfaces: .builtIn) == nil)
    }

    @Test func theRouteProbeNamesAnUnresolvedMultiplexer() {
        #expect(RouteProbe.report(agent: 70, facts: tmuxFacts(clients: ""), surfaces: .builtIn)?.contains("open layer tmux unresolved") == true)
    }

    @Test(arguments: [("42", 42), ("2147483647", 2_147_483_647)] as [(String, Int)])
    func theRouteProbeTakesAProcessId(argument: String, pid: Int) {
        #expect(RouteProbe.pid(argument) == pid)
    }

    @Test(arguments: [
        (["--route-probe", "5"], .absent),
        (["--session", "abc", "--read-places"], .value("abc")),
        (["--read-places", "--session"], .missing),
        (["--session", "--read-places"], .missing),
        (["--session", ""], .missing),
    ] as [([String], RouteProbe.Option)])
    func theRouteProbeTreatsAFlagWithoutItsValueAsAUsageError(arguments: [String], option: RouteProbe.Option) {
        #expect(RouteProbe.option("--session", in: arguments) == option)
    }

    @Test(arguments: ["0", "-5", "2147483648", "99999999999999999999", "abc", ""])
    func theRouteProbeRejectsWhatCannotBeAProcessId(argument: String) {
        #expect(RouteProbe.pid(argument) == nil)
    }

    @Test func aZellijSessionWithNoWindowHasNothingToShowItIn() {
        #expect(TerminalRoutes.plan(agent: 90, facts: zellijFacts(clients: [])) == [Self.zellijLayer()])
    }

    @Test func aScriptedTerminalLooksForEveryTtyItWasGivenAndThenComesForward() throws {
        let actions = ScriptedTerminalRoute.iterm.open(pid: 10, ttys: ["/dev/ttys058", "/dev/ttys\"060"])
        guard case .select(.script(let app, let pid, let body)) = try #require(actions.first) else {
            Issue.record("expected a script")
            return
        }
        #expect(app == "com.googlecode.iterm2" && pid == 10)
        #expect(body.hasPrefix(#"set wanted to {"/dev/ttys058", "/dev/ttys\"060"}"#))
        #expect(actions.last == .activate(app: "com.googlecode.iterm2", pid: 10))
        #expect(ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: []) == [.activate(app: "com.mitchellh.ghostty", pid: 10)])
    }

    @Test func aPlanNamesItsTerminalAppAndItsMultiplexersOutermostFirst() {
        let actions = [Self.zellijLayer(), Self.herdrLayer()] + ScriptedTerminalRoute.ghostty.open(pid: 10, ttys: ["/dev/ttys000"])
        let layers = TerminalRoutes.layers(of: actions)
        #expect(layers.app == "com.mitchellh.ghostty")
        #expect(layers.multiplexers == ["herdr", "Zellij"])
        #expect(TerminalRoutes.layers(of: []).app == nil)
    }

    @Test(arguments: [
        (String?.some("Ghostty"), ["herdr", "tmux"], String?.some("Ghostty \u{00B7} herdr \u{00B7} tmux")),
        ("Rex Beta", ["Rex"], "Rex Beta"),
        ("Rex", ["Rex"], "Rex"),
        ("Rexford", ["Rex"], "Rexford \u{00B7} Rex"),
        (nil, ["tmux"], "tmux"),
        (nil, [], nil),
    ])
    func aPlaceIsDescribedByItsAppAndEveryMultiplexerTheAppIsNotAlreadyNamedFor(app: String?, multiplexers: [String], described: String?) {
        #expect(TerminalRoutes.describe(app: app, multiplexers: multiplexers) == described)
    }

    @Test func onlyTheEnvironmentOpenAndTheFrontCheckReadIsKept() {
        #expect(ResolvedSurfaces.builtIn.environmentKeys == [
            "HERDR_SOCKET_PATH", "HERDR_PANE_ID", "XDG_CONFIG_HOME", "XDG_STATE_HOME", "TMUX", "ZELLIJ_PANE_ID", "WARP_FOCUS_URL", "CMUX_SURFACE_ID",
            "WEZTERM_PANE", "WEZTERM_UNIX_SOCKET", "KITTY_WINDOW_ID", "KITTY_LISTEN_ON", "REX_SERVER", "REX_SESSION", "REX_BLOCK",
        ])
    }
}

struct TerminalRoutesSelectionTests {
    private static let activate = OpenAction.activate(app: "com.mitchellh.ghostty", pid: 40)
    private static let script = OpenAction.select(.script(app: "com.apple.Terminal", pid: 40, body: "select tab"))
    private static let tmux = OpenAction.layer(PaneLayer("tmux", commands: [PaneCommand(["tmux", "select-pane", "-t", "%4"])]))

    @Test(arguments: [
        ([script, activate], true),
        ([OpenAction.select(.connector("ghostty-tab")), activate], true),
        ([OpenAction.select(.command(PaneCommand(["kitty", "@", "focus-window"]))), activate], true),
        ([OpenAction.select(.url("warp://focus/1")), activate], true),
        ([tmux, script, activate], true),
        ([activate], false),
        ([tmux, activate], true),
        ([OpenAction.layer(.unresolved("tmux")), activate], false),
        ([OpenAction.unsupported(app: "com.example.term", pid: 40)], false),
        ([], false),
    ])
    func aRouteSelectsWhenItHasAStepThatPicksTheTabOrPane(_ actions: [OpenAction], _ selects: Bool) {
        #expect(TerminalRoutes.selects(actions) == selects)
    }
}
