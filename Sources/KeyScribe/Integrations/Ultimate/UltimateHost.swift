import AppKit
import Foundation
import KeyScribeKit

@MainActor
final class UltimateHost: PageHost {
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

    nonisolated static let style = PageHostStyle(
        kind: kind, pageHost: "ultimate.localhost", isNative: { Int($0) != nil },
        conversation: { url in
            guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "conversation" })?.value,
                  !value.isEmpty, value.allSatisfy(\.isNumber)
            else { return nil }
            return value
        },
        page: { port, conversation, _ in URL(string: "http://ultimate.localhost:\(port)/?conversation=\(conversation)") },
        name: { $0.map { "Ultimate for \($0.name)" } ?? "An Ultimate project" },
        number: { "\(kind.displayName) \($0)" })

    init(
        home: String = FileManager.default.homeDirectoryForCurrentUser.path,
        enrolled: (@MainActor () -> [String])? = nil,
        readProjects: @escaping ReadProjects = UltimateHost.readProjects,
        readConversations: @escaping ReadConversations = { await UltimateHost.readConversations($0, port: $1) },
        readFront: @escaping ReadFront = { await UltimateHost.readFront(port: $0, conversation: $1) },
        show: @escaping @Sendable (_ port: Int, _ conversation: Int) async -> PageChange = UltimateHost.show,
        retitle: @escaping @Sendable (_ port: Int, _ conversation: Int, _ title: String) async -> Bool = UltimateHost.retitle,
        frontApp: @escaping @MainActor () -> AgentHostApp? = PageHost.frontApp,
        documentURL: @escaping @Sendable (AgentHostApp) async -> URL? = PageHost.documentURL,
        activate: @escaping @MainActor (AgentHostApp, @escaping @MainActor () -> Bool) async -> Bool = PageHost.activate,
        openPage: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        let usual = (home as NSString).appendingPathComponent(UltimateProjects.setupFolderName)
        super.init(
            style: Self.style, enrolled: enrolled ?? { [usual] }, readProjects: readProjects, readConversations: readConversations, readFront: readFront,
            show: { port, conversation in
                guard let conversation = Int(conversation) else { return .unanswered }
                return await show(port, conversation)
            },
            retitle: { port, conversation, title in
                guard let conversation = Int(conversation) else { return false }
                return await retitle(port, conversation, title)
            },
            frontApp: frontApp, documentURL: documentURL, activate: activate, openPage: openPage, now: now)
    }

    nonisolated static func readFront(port: Int, conversation: String?) async -> PageRead {
        guard let answer = await post(
            port: port, path: "/api/extensions/\(KeyScribePaths.variant.connectorSlug)/actions/read", body: ["args": readArgs(conversation: conversation)],
            timeout: pageReadWithin + requestTimeout)
        else { return .silent }
        return freshRead(answer)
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
}
