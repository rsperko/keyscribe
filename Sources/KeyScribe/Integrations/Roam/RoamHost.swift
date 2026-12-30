import AppKit
import Foundation
import KeyScribeKit

@MainActor
final class RoamHost: PageHost {
    nonisolated static let kind = AgentKind(
        id: "pi-roam", displayName: "Pi Roam", connectorName: "Pi Roam plugin", symbol: AgentSymbol(glyph: "\u{03C0}", artwork: "pi"))

    nonisolated static let style = PageHostStyle(
        kind: kind, pageHost: nil, isNative: RoamAnswers.isChat, conversation: RoamAnswers.place, page: RoamAnswers.page,
        name: { _ in kind.displayName }, renames: { _ in true }, eachPageShowsItsOwn: true)

    nonisolated static let integration: AgentHostIntegration = {
        var integration = AgentHostIntegration(kind: kind, make: { RoamHost(token: { nil }, enrolled: { [] }, admits: { _ in false }) })
        integration.connector = { RoamConnector(agentsDir: $0, pluginName: $1) }
        integration.withSetups = { setups in
            let token = setups.directory.appendingPathComponent("token")
            return RoamHost(
                token: { (try? String(contentsOf: token, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) },
                enrolled: { setups.setups?.enrolled(agent: kind.id).map(\.folder) ?? [] },
                admits: { setups.admits(agent: kind.id, installation: $0) })
        }
        return integration
    }()

    @MainActor
    final class Servers {
        private var known: [String: (pi: Running, installation: String?)] = [:]
        private let admits: @MainActor (String?) -> Bool

        init(admits: @escaping @MainActor (String?) -> Bool) { self.admits = admits }

        func note(_ pi: Running, installation: String?) { known[pi.home] = (pi, installation) }

        func running() -> [Running] {
            known = known.filter { PageHost.alive($0.value.pi.lock.pid) && admits($0.value.installation) }
            return known.values.map(\.pi).sorted { $0.home < $1.home }
        }
    }

    typealias Ask = @Sendable (_ port: Int, _ body: [String: any Sendable], _ timeout: TimeInterval) async -> Data?

    private let servers: Servers

    init(
        token: @escaping @Sendable () -> String?, enrolled: @escaping @MainActor () -> [String],
        admits: @escaping @MainActor (_ installation: String?) -> Bool, ask: Ask? = nil,
        frontApp: @escaping @MainActor () -> AgentHostApp? = PageHost.frontApp,
        documentURL: @escaping @Sendable (AgentHostApp) async -> URL? = PageHost.documentURL,
        activate: @escaping @MainActor (AgentHostApp, @escaping @MainActor () -> Bool) async -> Bool = PageHost.activate,
        openPage: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        let servers = Servers(admits: admits)
        self.servers = servers
        let ask = ask ?? { port, body, timeout in
            guard let token = token(), !token.isEmpty else { return nil }
            return await PageHost.post(
                port: port, path: "/x/\(RoamPluginFiles.pluginName(for: KeyScribePaths.variant.connectorSlug))/call", body: body, bearer: token, timeout: timeout)
        }
        super.init(
            style: Self.style, enrolled: enrolled, readProjects: { _ in await servers.running() },
            readConversations: { _, port in
                guard let answer = await ask(port, ["op": "list"], PageHost.requestTimeout), let found = RoamAnswers.listed(answer)
                else { return .file(nil, connectorFailed: true) }
                return .connector(found)
            },
            readFront: { port, conversation in
                let body: [String: any Sendable] = ["op": "read", "within": Int(PageHost.pageReadWithin * 1000), "window": conversation ?? ""]
                guard let answer = await ask(port, body, PageHost.pageReadWithin + PageHost.requestTimeout) else { return .silent }
                return PageHost.freshRead(answer)
            },
            show: { port, conversation in
                guard let shown = await ask(port, ["op": "show", "session": conversation], PageHost.requestTimeout).flatMap(RoamAnswers.shown)
                else { return .unanswered }
                return shown ? .changed : .noPage
            },
            retitle: { port, conversation, title in
                await ask(port, ["op": "rename", "session": conversation, "name": title], PageHost.requestTimeout).map(RoamAnswers.renamed) ?? false
            },
            frontApp: frontApp, documentURL: documentURL, activate: activate, openPage: openPage, now: now)
    }

    override var listsStates: Bool { false }

    override func observe(_ event: AgentEvent) {
        if case .hello(let hello) = event, let port = hello.port, (1..<65536).contains(port), let location = location(of: hello.session) {
            servers.note(Running(home: location.instance, project: nil, lock: .init(pid: hello.pid, port: port)), installation: hello.installation)
        }
        super.observe(event)
    }
}
