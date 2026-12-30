import Foundation
import KeyScribeKit

enum RoamPluginFiles {
    static let names = ["plugin.json", "plugin.ts", "config.ts", "own.ts", "page.ts", "server.ts", "worker.ts", "web.tsx", "README.md"]
    static let manifestName = "plugin.json"
    static let configName = "config.ts"
    static let bundledName = "keyscribe.dictation"
    static let sources = PageConnectorFiles.sources(names, in: "RoamPlugin")

    static func pluginName(for slug: String) -> String { "\(slug).dictation" }

    static func manifest(_ text: String, slug: String) -> String {
        guard var manifest = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return text }
        manifest["name"] = pluginName(for: slug)
        manifest["title"] = Branding.appName
        manifest["description"] = "Connects Pi Roam to \(Branding.appName) on this Mac, so you can talk to your conversations by voice and hear their replies."
        return ConnectorResources.json(manifest)
    }

    static func written(_ sources: [String: String], slug: String, agentsDir: URL, folder: URL, installation: String) -> [String: String] {
        let config = ConnectorResources.json([
            "protocol": AgentBridgeCodec.protocolVersion, "socketPath": agentsDir.appendingPathComponent("bridge.sock").path,
            "tokenPath": agentsDir.appendingPathComponent("token").path, "readyPath": agentsDir.appendingPathComponent("ready.json").path,
            "installation": installation, "setup": folder.path, "version": PageConnectorFiles.version(for: sources), "appName": Branding.appName,
            "plugin": pluginName(for: slug),
        ])
        return sources.reduce(into: [:]) { files, entry in
            switch entry.key {
            case manifestName: files[entry.key] = manifest(entry.value, slug: slug)
            case configName: files[entry.key] = "import type { Config } from './keyscribe.ts'\n\nexport const config: Config | null = \(config)"
            default: files[entry.key] = entry.value.replacingOccurrences(of: bundledName, with: pluginName(for: slug))
            }
        }
    }
}

@MainActor
final class RoamConnector: AgentConnector {
    typealias Run = @Sendable (_ argv: [String], _ subcommand: String, _ environment: [String: String]) async throws -> HostCLI.Output

    nonisolated static let program = "pi-roam"
    nonisolated static let familyFolder = ".config/pi"
    nonisolated static let ownInstall = "Library/Application Support/Pi/Install/current/bin"

    let kind = RoamHost.kind
    let id: String
    private let agentsDir: URL
    private let home: URL
    private let sources: [String: String]?
    private let tools: ToolEnvironment
    private let run: Run

    init(
        agentsDir: URL, pluginName: String, home: URL = FileManager.default.homeDirectoryForCurrentUser,
        sources: [String: String]? = RoamPluginFiles.sources, tools: ToolEnvironment = .shared,
        run: @escaping Run = { try await HostCLI.run($0, subcommand: $1, environment: $2, timeout: .seconds(60)) }
    ) {
        self.agentsDir = agentsDir
        id = pluginName
        self.home = home
        self.sources = sources
        self.tools = tools
        self.run = run
    }

    var isBundled: Bool { sources != nil }
    var bundledVersion: String? { sources.map(PageConnectorFiles.version) }
    var defaultFolder: URL { home.appendingPathComponent(Self.familyFolder, isDirectory: true) }
    var toolProgram: String? { Self.program }

    func pluginFolder(_ folder: URL) -> URL {
        folder.appendingPathComponent("plugins", isDirectory: true).appendingPathComponent(id, isDirectory: true)
    }

    func hasFiles(in target: ConnectorTarget) -> Bool { FileManager.default.fileExists(atPath: pluginFolder(target.folder).path) }

    func manualUninstall(for target: ConnectorTarget) -> [String] {
        let selected = isFamily(target.folder) ? "" : " --dir \(ShellWord.path(target.folder.path, home: home.path))"
        return ["rm -r \(ShellWord.path(pluginFolder(target.folder).path, home: home.path))", "\(Self.program) apply\(selected)"]
    }

    func recognizes(folder: URL) -> Bool { isFamily(folder) || ConnectorFolders.contains(any: ["pi.json", "server.sock", "plugin-copies"], in: folder) }

    private func isFamily(_ folder: URL) -> Bool { ConnectorFolders.canonical(folder) == ConnectorFolders.canonical(defaultFolder) }

    func findTool(in folder: URL, chosen: String?) -> ToolSearch.Result? {
        tools.search(
            program: Self.program, agent: kind.id, setup: folder.path, chosen: chosen,
            extra: [home.appendingPathComponent(Self.ownInstall).path] + ToolSearch.nodeInstallFolders(home: home))
    }

    func checkTool(_ tool: String) async -> ToolCheck? { await tools.check(tool: tool, agent: kind.id) }

    private func call(_ tool: String, _ arguments: [String]) async throws -> HostCLI.Output {
        let environment = tools.runEnvironment(tool: tool, agent: kind.id, base: ProcessInfo.processInfo.environment)
        do {
            return try await run([tool] + arguments, arguments.prefix { !$0.hasPrefix("-") }.joined(separator: " "), environment)
        } catch {
            throw AgentConnectorError(message: "\(kind.displayName)\u{2019}s command failed: \(error).")
        }
    }

    private func running(_ tool: String, _ folder: URL) async throws -> [[String]] {
        guard isFamily(folder) else {
            let selected = ["--dir", folder.path]
            return try await call(tool, ["status"] + selected).status == 0 ? [selected] : []
        }
        let listed = try await call(tool, ["list", "--json"])
        guard listed.status == 0, let names = RoamAnswers.running(listed.stdout) else {
            throw AgentConnectorError(message: said(listed) ?? copy.listUnreadable)
        }
        return names.map { ["--pi", $0] }
    }

    private func state(_ tool: String, _ selected: [String]) async throws -> RoamAnswers.Plugin {
        let listed = try await call(tool, ["plugin", "list", "--json"] + selected)
        guard listed.status == 0, let state = RoamAnswers.plugin(RoamPluginFiles.pluginName(for: id), listed: listed.stdout) else {
            throw AgentConnectorError(message: said(listed) ?? copy.listUnreadable)
        }
        return state
    }

    private func said(_ output: HostCLI.Output) -> String? {
        let text = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? ""
        return text.isEmpty ? nil : String(text.prefix(300))
    }

    private func expected(_ sources: [String: String], _ target: ConnectorTarget, _ installation: String) -> [String: String] {
        RoamPluginFiles.written(sources, slug: id, agentsDir: agentsDir, folder: target.folder, installation: installation)
    }

    func check(tool: String, target: ConnectorTarget) async -> AgentConnectorModel.State {
        guard let sources else { return .unavailable }
        if target.removing { return hasFiles(in: target) ? .removalUnfinished(nil) : .status(.notInstalled) }
        guard let installation = target.installation, hasFiles(in: target) else { return .status(.notInstalled) }
        let working = await tools.check(tool: tool, agent: kind.id)
        guard working.isWorking else { return .toolNotWorking(working) }
        let folder = pluginFolder(target.folder)
        let files = expected(sources, target, installation)
        let current = await Task.detached {
            files.allSatisfy { name, text in (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) == text }
        }.value
        guard current else { return .status(.outdated(installed: "")) }
        do {
            var states: [RoamAnswers.Plugin] = []
            for selected in try await running(tool, target.folder) { states.append(try await state(tool, selected)) }
            if states.contains(.off) { return .status(.disabled) }
            return states.allSatisfy { $0 == .loaded } ? .status(.ready) : .broken(Self.notLoaded)
        } catch {
            return .unconfirmed((error as? AgentConnectorError)?.message ?? copy.listUnreadable)
        }
    }

    nonisolated static let notLoaded = "Pi Roam is running without the plugin\u{2019}s current files. Update it here, or choose Apply on Pi Roam\u{2019}s Plugins page."

    func install(tool: String, target: ConnectorTarget) async throws {
        guard let sources else { throw AgentConnectorError(message: copy.unavailable) }
        guard let installation = target.installation else { throw AgentConnectorError(message: copy.noReason) }
        let files = expected(sources, target, installation)
        let folder = pluginFolder(target.folder)
        try await onDisk { try PageConnectorFiles.write(files, to: folder, last: RoamPluginFiles.manifestName) }
        for selected in try await running(tool, target.folder) {
            let applied = try await call(tool, ["apply"] + selected)
            guard applied.status == 0 else { throw AgentConnectorError(message: said(applied) ?? copy.noReason) }
            let state = try await state(tool, selected)
            guard state == .loaded || state == .off else {
                throw AgentConnectorError(message: RoamAnswers.buildProblem(String(decoding: applied.stdout, as: UTF8.self)) ?? Self.notLoaded)
            }
        }
    }

    func update(tool: String, target: ConnectorTarget) async throws { try await install(tool: tool, target: target) }

    func uninstall(tool: String, target: ConnectorTarget) async throws {
        try await uninstallWithoutTool(target: target)
        for selected in try await running(tool, target.folder) {
            let applied = try await call(tool, ["apply"] + selected)
            guard applied.status == 0 else { throw AgentConnectorError(message: said(applied) ?? copy.noReason) }
        }
    }

    func uninstallWithoutTool(target: ConnectorTarget) async throws {
        let folder = pluginFolder(target.folder)
        try await onDisk {
            guard FileManager.default.fileExists(atPath: folder.path) else { return }
            try FileManager.default.removeItem(at: folder)
        }
    }

    private func onDisk(_ work: @escaping @Sendable () throws -> Void) async throws {
        do {
            try await Task.detached { try work() }.value
        } catch {
            throw AgentConnectorError(message: error.localizedDescription)
        }
    }

    let copy = AgentConnectorCopy(
        help: "With a small plugin installed in Pi Roam, \(Branding.appName) lists its conversations by the names in its sidebar, sends what you say to them as your own message, into a turn already running the way typing in Pi Roam would, and hears how they answer and what they stop to ask you. Each Pi Roam page open on this Mac tells the plugin which message box receives typing, so dictation goes to the conversation you are looking at, and turns to a conversation when you say \u{201C}open\u{201D} and its name. A name you give a conversation in \(Branding.appName) is its name in Pi Roam too. Ultimate for Pi Roam works the same way. Every conversation connects on its own unless you disconnect it. \(Branding.appName) runs nothing of Pi Roam\u{2019}s until you connect it.",
        reloadHint: "",
        uninstallTitle: "Uninstall the plugin from Pi Roam?",
        uninstallMessage: "\(Branding.appName) stops listing Pi Roam conversations and sending to them. Pi Roam, its conversations, your conversation names and disconnections, and other \(Branding.appName) settings are kept.",
        toolNotFoundLabel: "Pi Roam not found",
        toolNotFoundAdvice: "Install Pi Roam from pi.dev, or choose its pi-roam command if you keep it somewhere else.",
        toolNotWorkingLabel: "Pi Roam not working",
        unavailable: "This copy of \(Branding.appName) is missing its Pi Roam plugin. Reinstall \(Branding.appName) to add it.",
        disabledLabel: "Turned off in Pi Roam",
        disabledAdvice: "Turn the plugin back on, on Pi Roam\u{2019}s Plugins page.",
        removalUnfinishedAdvice: "The plugin was uninstalled in \(Branding.appName), but its files are still in place. Its conversations no longer report. Finish uninstalling it, then install it again if you want it back.",
        listUnreadable: "Pi Roam didn\u{2019}t answer, so the plugin couldn\u{2019}t be checked.",
        noReason: "Pi Roam did not say why.",
        manualUninstallAfterDisconnect: "Disconnected from \(Branding.appName). Run these in a terminal to finish uninstalling:",
        stillConnected: { count in
            count == 1
                ? "The plugin was removed outside \(Branding.appName), so 1 Pi Roam conversation is still connected until Pi Roam applies the change."
                : "The plugin was removed outside \(Branding.appName), so \(count) Pi Roam conversations are still connected until Pi Roam applies the change."
        },
        setupTitle: "Plugin",
        purpose: "Dictate to the Pi Roam conversation you are looking at and hear its replies read aloud.",
        installNote: "Pi Roam loads the plugin at once; nothing restarts. As with Apply on its Plugins page, plugin changes still waiting there load too.",
        connectDetails: [
            "\(Branding.appName) installs a small plugin in Pi Roam. It lists your conversations by the names in Pi Roam\u{2019}s sidebar and sends what you dictate as your own message, into a turn already running the way typing there would. Ultimate for Pi Roam works the same way.",
            "The reply to what you dictate is read aloud, and dictation can go to the conversation you are looking at: each Pi Roam page open on this Mac tells the plugin which message box receives typing. A name you give a conversation in \(Branding.appName) becomes its name in Pi Roam. Every conversation connects on its own, and you can disconnect any of them later.",
            "When a conversation stops for your approval or an answer, the plugin reports what it asks, such as the command to approve; with a summary service chosen in Read Agent Replies Aloud, that goes to the service, after best-effort redaction, to be said in a sentence.",
        ],
        undoOnUninstallLabel: "",
        undoOnUninstallNote: "",
        folderNoun: "Pi Roam folder",
        foldersHelp: "~/.config/pi is where Pi Roam looks for plugins, for every Pi on this Mac. If you run a Pi in a folder of its own with --dir, choose Add Folder\u{2026} and pick that folder.")
}
