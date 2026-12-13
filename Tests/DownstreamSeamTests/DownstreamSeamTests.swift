import Foundation
import KeyScribeApp
import Synchronization
import KeyScribeKit
import Testing

struct DownstreamSeamTests {
    struct Mux: PaneRoute {
        let name = "Downstream Mux"
        let processName = "dmux"
        let environmentKeys = ["DMUX_PANE"]

        func open(_ process: TerminalProcess, inner: ArraySlice<TerminalProcess>, facts: TerminalFacts) -> Opening? {
            guard process.name == processName, process.tty == nil,
                  let pane = TerminalRoutes.nearest("DMUX_PANE", in: inner)?.environment["DMUX_PANE"]
            else { return nil }
            let clients = facts.processes(named: processName)?.filter(isClient).map(\.pid) ?? []
            guard let client = TerminalRoutes.steadiest(clients, preferring: nil) else { return Opening([.layer(.unresolved(name))]) }
            return Opening([.layer(PaneLayer(name, commands: [PaneCommand(["dmux", "focus", pane])]))], next: client)
        }

        func isClient(_ process: TerminalProcess) -> Bool { process.name == processName && process.tty != nil }

        func front(client: TerminalProcess, tty: String, facts: TerminalFacts) -> FrontStep {
            let rows = TerminalRoutes.rows(facts.run(["dmux", "focused", tty]))
            guard let inner = rows.first?.first else { return .unknown(.multiplexer(name)) }
            return .tty(inner)
        }
    }

    static let term = ScriptedTerminalRoute(
        name: "Downstream Term", apps: ["dev.example.term", "dev.example.term-nightly"], helperPrefix: nil,
        front: "return tty of front", body: "return true", placeScript: "return names",
        placesFrom: { _, _, _ in PlaceLayer() })

    struct Places: AgentPlaceReading {
        func read(_ queries: [AgentPlaceQuery]) async -> [String: AgentPlaceAnswer] {
            Dictionary(uniqueKeysWithValues: queries.map { ($0.id, AgentPlaceAnswer.absent) })
        }
    }

    final class Facts: TerminalFacts, @unchecked Sendable {
        var table: [Int: TerminalProcess] = [:]
        var outputs: [[String]: String] = [:]

        func add(_ pid: Int, parent: Int, tty: String? = nil, _ name: String, environment: [String: String] = [:], app: String? = nil) -> Facts {
            table[pid] = TerminalProcess(
                pid: pid, parent: parent, tty: tty, arguments: [name], environment: environment, executable: name, app: app)
            return self
        }

        func process(_ pid: Int) -> TerminalProcess? { table[pid] }
        func processes(named name: String) -> [TerminalProcess]? { table.values.filter { $0.name == name }.sorted { $0.pid < $1.pid } }
        func processes(onTTY tty: String) -> [TerminalProcess]? { table.values.filter { $0.tty == tty }.sorted { $0.pid < $1.pid } }
        func children(of pid: Int) -> [TerminalProcess]? { table.values.filter { $0.parent == pid } }
        func socketOwners(in directory: String) -> [String: Int]? { [:] }
        func run(_ argv: [String]) -> (status: Int32, output: String) { outputs[argv].map { (0, $0) } ?? (1, "") }
    }

    static func integrations() -> AgentIntegrations {
        var integrations = AgentIntegrations.builtIn
        integrations.surfaces.terminals.append(term)
        integrations.surfaces.multiplexers.append(Mux())
        integrations.placeSources.append { Places() }
        return integrations
    }

    @Test func aDownstreamTerminalAndMultiplexerOpenTheAgentThroughEveryLayer() throws {
        let resolved = try Self.integrations().surfaces.resolve()
        let facts = Facts()
            .add(10, parent: 1, "term", app: "dev.example.term-nightly")
            .add(20, parent: 10, tty: "/dev/ttys001", "dmux")
            .add(40, parent: 1, "dmux")
            .add(41, parent: 40, tty: "/dev/ttys008", "claude", environment: ["DMUX_PANE": "7"])
        facts.outputs[["dmux", "focused", "/dev/ttys001"]] = "/dev/ttys008"

        #expect(resolved.environmentKeys.contains("DMUX_PANE"))
        #expect(TerminalRoutes.plan(agent: 41, facts: facts, routes: resolved.routes) == [
            .layer(PaneLayer("Downstream Mux", commands: [PaneCommand(["dmux", "focus", "7"])])),
        ] + Self.term.open(app: "dev.example.term-nightly", pid: 10, ttys: ["/dev/ttys001"]))

        let terminal = try #require(resolved.terminal("dev.example.term-nightly"))
        let reading = FrontPanes.read(
            answer: "/dev/ttys001", from: terminal, app: "dev.example.term-nightly", appPid: 10, facts: facts, panes: resolved.multiplexers)
        #expect(reading.check(agent: 41, facts: facts, surfaces: resolved) == .shown)

        let walk = TerminalPlaces.walk(agent: 41, facts: facts, routes: resolved.routes)
        #expect(walk?.host?.app == "dev.example.term-nightly")
    }

    @Test func theDownstreamRoutesPassTheConformanceCheck() {
        #expect(RouteConformance.problems(Self.integrations().surfaces) == [])
    }

    @Test @MainActor func theAppAcceptsTheIntegrationsAndTheDevCLIAcceptsTheSameValue() {
        let integrations = Self.integrations()
        _ = AppDelegate(agentIntegrations: integrations)
        let handle: (AgentIntegrations) -> Void = DevCLI.handleFlags(agentIntegrations:)
        _ = handle
    }

    @MainActor final class Host: AgentHost {
        var isEnabled = false

        func scan() async -> AgentHostScan {
            .found([AgentSession(
                agent: "downstream", id: "t1", pid: nil, cwd: "/src", state: .idle,
                host: AgentHostLocation(host: "downstream", instance: "/run/d.sock", native: "t1"))])
        }

        func deliver(_ text: String, images: [String], request: String, to location: AgentHostLocation) async -> AgentHostDelivery { .queued }
    }

    @Test @MainActor func aDownstreamHostIsAddedThroughThePublicSurfaceAlone() async throws {
        var integrations = Self.integrations()
        integrations.hosts.append(AgentHostIntegration(
            kind: AgentKind(id: "downstream", displayName: "Downstream Host", connectorName: "Downstream plugin"), make: { Host() }))
        _ = AppDelegate(agentIntegrations: integrations)
        #expect(throws: Never.self) { try integrations.resolve() }
        let host = try #require(integrations.hosts.last).make()
        #expect(await host.open(AgentHostLocation(host: "downstream", instance: "/run/d.sock", native: "t1"), stillWanted: { true }) == .unsupported)
        #expect(try await HostCLI.run(["/usr/bin/true"], subcommand: "true").status == 0)
    }

    @Test func aDownstreamHostReadsItsOwnConversationIdsThroughThePublicSurfaceAlone() throws {
        var integration = AgentHostIntegration(
            kind: AgentKind(id: "downstream", displayName: "Downstream Host", connectorName: "Downstream plugin"), make: { Host() })
        integration.addresses = AgentNativeAddress(agent: "downstream") { words in
            guard let key = words.first, ["flex", "mfmo"].contains(key),
                  let number = SpokenNumber.read(words.dropFirst(), forms: [.whole, .grouped, .digits])
            else { return nil }
            return .init(native: number.value.map { "\(key.uppercased())-\($0)" }, words: 1 + number.words)
        }
        let roster = AgentNativeRoster(
            addresses: [try #require(integration.addresses)], members: [.init(agent: "downstream", native: "FLEX-240", id: "downstream:t1", handle: "login bug")])
        let names = ["login bug": "downstream:t1"]
        for said in ["tell flex two forty, reply ready", "tell flex two hundred forty reply ready", "tell flex two four zero reply ready"] {
            let address = AgentAddress.parse(said, names: Array(names.keys), natives: roster)
            #expect(AgentRecipient.resolve(address, focused: nil, rows: [], names: names) == .deliver(id: "downstream:t1", body: "reply ready", source: .spoken))
        }
        let missing = AgentAddress.parse("tell mfmo 12 reply ready", names: Array(names.keys), natives: roster)
        #expect(AgentRecipient.resolve(missing, focused: nil, rows: [], names: names) == .ask(body: "reply ready", reason: .unknownName("mfmo 12")))
    }

    @Test func aConflictingDownstreamRouteIsRejectedBeforeAnythingStarts() {
        var integrations = Self.integrations()
        integrations.surfaces.terminals.append(Self.term)
        #expect(throws: AgentSurfaces.Conflict.name("Downstream Term")) { try integrations.surfaces.resolve() }
    }

    final class Tally: UsageSink {
        let lines = Mutex<[String]>([])
        let held = Mutex(true)

        func record(_ event: UsageEvent) async {
            lines.withLock { $0.append(Self.line(event)) }
            let deadline = ContinuousClock.now + .seconds(60)
            while held.withLock({ $0 }), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        }

        static func line(_ event: UsageEvent) -> String {
            switch event {
            case .take(let take):
                let key = take.trigger.map { "\($0.pressStyle.rawValue)/\($0.key)" } ?? "none"
                return "take mode=\(name(take.mode)) engine=\(name(take.engine)) agent=\(name(take.agent)) key=\(key) "
                    + "choice=\(take.modeChoice?.rawValue ?? "none") input=\(take.inputTransport.map { "\($0)" } ?? "none")"
            case .agentDelivery(_, let delivery): return "delivery \(delivery)"
            case .commandResult(_, let result): return "command \(result)"
            case .settings(let snapshot):
                return "settings history=\(snapshot.historyDays.map(String.init) ?? "none") features=\(snapshot.features.map(name)) "
                    + "voice=\(name(snapshot.spokenReplies.voice)) service=\(name(snapshot.spokenReplies.service)) "
                    + "hosts=\(snapshot.agentHosts.map(name)) modes=\(snapshot.counts.customModes)"
            case .spokenReply(let reply):
                return "reply \(reply.outcome) reader=\(reply.reader.map { "\($0)" } ?? "none") voice=\(name(reply.voice)) "
                    + "fallback=\(reply.fallback.map { "\($0)" } ?? "none") check=\(reply.stepCheck.map { "\($0.outcome)" } ?? "none")"
            case .spokenReplyFollowUp(_, let followUp): return "follow-up \(followUp)"
            case .dropped(let count): return "dropped \(count)"
            }
        }

        static func name(_ ref: ConfigRef?) -> String {
            switch ref?.origin {
            case .builtIn(let id)?: id
            case .custom?: "custom"
            case nil: "none"
            }
        }
    }

    struct Engine: SpeechEngine {
        let id = "downstream"
        var displayName: String { id }
        let supportsRecognitionBias = false
        func loadIfNeeded() async throws {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String { "" }
        func evict() async {}
    }

    static func take(mode: Mode?, agent: AgentKind?, key: String?) throws -> UsageEvent {
        .take(UsageTake(
            id: UUID(), mode: mode, engine: Engine(), outcome: .inserted, audioSeconds: nil, stageMillis: [:],
            rewrite: nil, insertion: nil, agentDelivery: nil, agent: agent.map { ConfigRef($0, among: [$0]) }, command: nil, stoppedAtLimit: false,
            trigger: try key.map { UsageTake.Trigger(pressStyle: .doubleTap, key: try KeyDescriptor(parsing: $0)) },
            modeChoice: mode == nil ? nil : .contextRule, inputTransport: .usb))
    }

    @Test @MainActor func aDownstreamUsageSinkIsSetThroughThePublicSurfaceAlone() async throws {
        let tally = Tally()
        let delegate = AppDelegate()
        delegate.usage = tally
        #expect(delegate.usage is Tally)
        let channel = UsageChannel(sink: tally, bufferLimit: 1)
        channel.send(try Self.take(mode: Mode(id: "standup-notes", name: "Standup Notes"), agent: nil, key: "mouse4"))
        let deadline = ContinuousClock.now + .seconds(60)
        while tally.lines.withLock({ $0.isEmpty }), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        channel.send(.commandResult(take: UUID(), .done))
        channel.send(try Self.take(
            mode: Mode.agentMode, agent: AgentKind(id: "downstream-agent", displayName: "Downstream", connectorName: ""), key: "cmd+shift+d"))
        tally.held.withLock { $0 = false }
        while tally.lines.withLock({ $0.count }) < 3, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(tally.lines.withLock { $0 } == [
            "take mode=custom engine=downstream agent=none key=double-tap/mouseButton choice=context_rule input=usb",
            "dropped 1",
            "take mode=_agent engine=downstream agent=downstream-agent key=double-tap/chord choice=context_rule input=usb",
        ])
    }

    @Test func aDownstreamSinkReadsTheSettingsAndSpokenReplyEventsThroughThePublicSurfaceAlone() async throws {
        let tally = Tally()
        tally.held.withLock { $0 = false }
        let channel = UsageChannel(sink: tally)
        var settings = Settings.defaults
        settings.history = .init(enabled: true, retentionDays: 30)
        settings.agents = .init(
            spokenResult: .init(enabled: true, connection: "my-proxy", voice: "am_puck"), hosts: ["downstream", "someone-elses"])
        let proxy = Connection(
            id: "my-proxy", name: "My Proxy", provider: .openaiCompatible, model: "m", keyRef: "k", baseUrl: "https://proxy.internal.example/v1")
        let config = ResolvedConfig(
            modes: [Mode(id: "standup-notes", name: "Standup Notes")], dictionary: DictionarySet(), replacements: ReplacementsSet(),
            connections: ConnectionSet(connections: [proxy]), fragments: [:])
        let kind = AgentKind(id: "downstream", displayName: "Downstream Host", connectorName: "Downstream plugin")
        channel.send(.settings(UsageSettings(settings: settings, config: config, hosts: [kind])))
        var reading = SpokenReading()
        reading.apply(.naturalStarted(renderMillis: 310))
        reading.apply(.checked(SpokenStepCheck(outcome: .fixedByRerun, step: .alignment, outputs: [.en, .asr], zeroShare: 1)))
        reading.apply(.fellBack(.tooSlow))
        reading.apply(.ended(.finished))
        let reply = UUID()
        channel.send(.spokenReply(.heard(
            id: reply, reading: reading, voice: ConfigRef(voiceOf: settings.agents.spokenResult), route: .gpuTail, firstAudioMillis: 900, summaryFailed: false)))
        channel.send(.spokenReply(.notRead(id: UUID(), .inFront)))
        channel.send(.spokenReplyFollowUp(reply: reply, .soundedWrong(.spoken)))
        let deadline = ContinuousClock.now + .seconds(60)
        while tally.lines.withLock({ $0.count }) < 4, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(tally.lines.withLock { $0 } == [
            "settings history=30 features=[] voice=am_puck service=custom hosts=[\"downstream\", \"custom\"] modes=oneToFive",
            "reply played reader=natural voice=am_puck fallback=tooSlow check=fixedByRerun",
            "reply notRead(KeyScribeKit.UsageSpokenReply.Unread.inFront) reader=none voice=none fallback=none check=none",
            "follow-up soundedWrong(KeyScribeKit.UsageSpokenReply.FollowUp.Asked.spoken)",
        ])
    }
}
