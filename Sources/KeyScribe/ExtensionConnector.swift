import Foundation
import KeyScribeKit

struct ExtensionAgent: Sendable {
    let kind: AgentKind
    let rule: AgentProcesses.Rule
    var keepsPluginName = false
    let extraFolders: @Sendable (_ home: URL) -> [String]
    let minimumVersion: [Int]
    let version: @Sendable (_ output: String) -> [Int]?
    let turnedOff: @Sendable (ExtensionSetupQuery) async -> TurnedOff
    let recognizedFiles: [String]
    let wording: Wording
    let connectorFiles: ExtensionConnectorFiles.Layout
    var installSetting: InstallSetting?

    struct InstallSetting: Sendable {
        let isOn: @Sendable (ExtensionSetupQuery) async throws -> Bool
        let set: @Sendable (ExtensionSetupQuery, Bool) async throws -> Void
        let undoFailure: @Sendable (String, ExtensionSetupQuery) -> String
    }

    struct Wording: Sendable {
        var disabledAdvice: String
        var updateStep: String
        var minimumReason: String?
        var alsoSearched: [String] = []
        var foldersHelp: String?
        var installNote: String?
        var undoOnUninstallLabel = ""
        var undoOnUninstallNote = ""
    }

    var toolProgram: String { rule.command }

    func folderName(plugin: String) -> String { keepsPluginName ? plugin : "\(plugin)-\(kind.id)" }

    func isSupported(_ version: [Int]) -> Bool {
        version.lexicographicallyPrecedes(minimumVersion) == false
    }

    static func describe(_ version: [Int]) -> String { version.map(String.init).joined(separator: ".") }
}

extension AgentConnectorCopy {
    static func extensionAgent(_ agent: ExtensionAgent) -> AgentConnectorCopy {
        let kind = agent.kind
        let wording = agent.wording
        let name = kind.displayName
        let app = Branding.appName
        let places = ["a running conversation", "your login shell\u{2019}s PATH", "its own PATH", "the usual install folders"] + wording.alsoSearched
        let searched = places.dropLast().joined(separator: ", ") + ", and " + places[places.count - 1]
        let unloadEach: String
        let unloadOne: String
        let unloadMany: String
        let reloadHint: String
        if let reload = kind.reloadCommand {
            reloadHint = "Already running \(name) here? Run \(reload) in each open conversation."
            unloadEach = "run \(reload) in each open conversation or restart it"
            unloadOne = "run \(reload) in it or restart it"
            unloadMany = "run \(reload) in each one or restart them"
        } else if let resume = kind.resumeCommand {
            reloadHint = "Already running \(name) here? Quit each open conversation and reopen it with \(resume) to connect it."
            unloadEach = "quit each open conversation and reopen it with \(resume)"
            unloadOne = "quit it and reopen it with \(resume)"
            unloadMany = "quit them and reopen them with \(resume)"
        } else {
            reloadHint = "Already running \(name) here? Restart each open conversation to connect it."
            unloadEach = "restart each open conversation"
            unloadOne = "restart it"
            unloadMany = "restart them"
        }
        return AgentConnectorCopy(
            help: "\(app) reaches \(name) through a small extension installed in the folder \(name) loads its configuration from. Installed means the extension is in place; each conversation using this folder then connects on its own, unless you disconnect it.",
            reloadHint: reloadHint,
            uninstallTitle: "Uninstall the \(kind.connectorName) from this folder?",
            uninstallMessage: "\(name) conversations using this folder disconnect now, and new ones will not connect. Work you already sent may still finish. Each open conversation unloads the connector when you \(unloadOne). Other folders stay connected. The folder, its conversations, your conversation names and disconnections, and other \(app) settings are kept.",
            toolNotFoundLabel: "\(name) not found",
            toolNotFoundAdvice: "Install \(name), or choose the \(agent.toolProgram) command yourself. \(app) looked for it in \(searched).",
            toolNotWorkingLabel: "\(name) not working",
            unavailable: "This copy of \(app) is missing its \(kind.connectorName). Reinstall \(app) to connect \(name).",
            disabledLabel: "Turned off in \(name)",
            disabledAdvice: wording.disabledAdvice,
            removalUnfinishedAdvice: "The connector was uninstalled in \(app), but its folder is still in \(name)\u{2019}s extensions. Its conversations no longer connect. Finish uninstalling it, then install it again if you want it back.",
            listUnreadable: "\(name)\u{2019}s extensions folder could not be read.",
            noReason: "\(name) did not say why.",
            manualUninstallAfterDisconnect: "Disconnected from \(app). Delete the connector\u{2019}s folder in a terminal to finish uninstalling, then \(unloadEach):",
            stillConnected: { count in
                count == 1
                    ? "The connector was removed outside \(app), so 1 open conversation is still connected and keeps receiving what you say until you \(unloadOne)."
                    : "The connector was removed outside \(app), so \(count) open conversations are still connected and keep receiving what you say until you \(unloadMany)."
            },
            toolTooOldLabel: "\(name) too old",
            toolTooOldAdvice: { found in
                "\(name) \(found) is older than \(ExtensionAgent.describe(agent.minimumVersion)), the oldest version the connector supports\(wording.minimumReason.map { ": \($0)" } ?? ""). \(wording.updateStep), then come back here."
            },
            installNote: wording.installNote,
            undoOnUninstallLabel: wording.undoOnUninstallLabel,
            undoOnUninstallNote: wording.undoOnUninstallNote,
            foldersHelp: wording.foldersHelp)
    }
}

enum TurnedOff: Equatable, Sendable {
    case no
    case yes
    case unknown(String)
}

struct ExtensionSetupQuery: Sendable {
    let setupFolder: URL
    let pluginDir: URL
    let home: URL
    let run: @Sendable (_ arguments: [String]) async -> ToolCLI.Ran
}

struct ExtensionConnectorInstaller {
    let agent: ExtensionAgent
    let setupFolder: URL
    let pluginName: String
    let socketPath: String
    let tokenPath: String
    let readyPath: String
    let files: ExtensionConnectorFiles
    let surfaces: ConnectorSurfaces

    static func pluginDir(in setupFolder: URL, pluginName: String) -> URL {
        setupFolder.appendingPathComponent("extensions", isDirectory: true).appendingPathComponent(pluginName, isDirectory: true)
    }

    var pluginDir: URL { Self.pluginDir(in: setupFolder, pluginName: agent.folderName(plugin: pluginName)) }
    var entryURL: URL { pluginDir.appendingPathComponent(files.entry.name) }
    var version: String { files.version(surfaces: surfaces) }
    var configURL: URL { pluginDir.appendingPathComponent("keyscribe.json") }

    static func manualUninstall(pluginDir: URL, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> [String] {
        ["rm -r \(ShellWord.path(pluginDir.path, home: home))"]
    }

    private func config(installation: String) -> String {
        ExtensionConnectorFiles.configJSON(
            socketPath: socketPath, tokenPath: tokenPath, readyPath: readyPath, installation: installation, plugin: pluginName,
            version: version, surfaces: surfaces)
    }

    private func installedEntry(_ installation: String) throws -> String {
        try files.installedEntry(installation: installation, configPath: configURL.path, version: version)
    }

    func install(installation: String) throws {
        let entry = try installedEntry(installation)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        for file in files.shared {
            try Data(file.text.utf8).write(to: pluginDir.appendingPathComponent(file.name), options: .atomic)
        }
        try Data(config(installation: installation).utf8).write(to: configURL, options: .atomic)
        try Data(entry.utf8).write(to: entryURL, options: .atomic)
    }

    private var settingsRecord: URL { pluginDir.appendingPathComponent("settings-changed.json") }

    var turnedOnSetting: Bool {
        (try? Data(contentsOf: settingsRecord)).flatMap { try? JSONDecoder().decode([String: Bool].self, from: $0) }?["turnedOn"] == true
    }

    func recordTurnedOnSetting() throws {
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(["turnedOn": true]).write(to: settingsRecord, options: .atomic)
    }

    func uninstall() throws {
        guard FileManager.default.fileExists(atPath: pluginDir.path) else { return }
        try FileManager.default.removeItem(at: pluginDir)
    }

    enum Installed: Equatable {
        case absent
        case current
        case other(version: String)
    }

    func installed(installation: String?) -> Installed {
        guard FileManager.default.fileExists(atPath: entryURL.path), FileManager.default.fileExists(atPath: configURL.path)
        else { return .absent }
        let data = try? Data(contentsOf: configURL)
        let config = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let version = config?["version"] as? String ?? ""
        guard let installation, version == self.version, data == Data(self.config(installation: installation).utf8),
              let entry = try? installedEntry(installation), (try? Data(contentsOf: entryURL)) == Data(entry.utf8),
              files.shared.allSatisfy({ (try? Data(contentsOf: pluginDir.appendingPathComponent($0.name))) == Data($0.text.utf8) })
        else { return .other(version: version) }
        return .current
    }
}

struct ExtensionConnectorFiles: Sendable {
    struct File: Sendable {
        let name: String
        let text: String
    }

    struct Layout: Sendable {
        struct Resource: Sendable {
            let bundleName: String
            let bundleExtension: String
            let name: String

            init(_ bundleName: String, extension bundleExtension: String = "ts", installedAs: String? = nil) {
                self.bundleName = bundleName
                self.bundleExtension = bundleExtension
                self.name = installedAs ?? bundleName + "." + bundleExtension
            }
        }

        let entry: Resource
        var shared: [Resource] = []

        func load(_ read: (String, String) -> String? = ExtensionConnectorFiles.bundled) -> ExtensionConnectorFiles? {
            guard let entryText = read(entry.bundleName, entry.bundleExtension) else { return nil }
            var sharedFiles: [File] = []
            for file in shared {
                guard let text = read(file.bundleName, file.bundleExtension) else { return nil }
                sharedFiles.append(File(name: file.name, text: text))
            }
            return ExtensionConnectorFiles(entry: File(name: entry.name, text: entryText), shared: sharedFiles)
        }
    }

    let entry: File
    var shared: [File] = []

    static func bundled(_ name: String, _ fileExtension: String) -> String? { ConnectorResources.text(named: name, extension: fileExtension) }

    func version(surfaces: ConnectorSurfaces) -> String {
        let fields = ([entry] + shared).sorted { $0.name < $1.name }.flatMap { [$0.name, $0.text] } + [surfaces.fingerprint]
        return ConnectorResources.version(for: fields.map { "\($0.utf8.count):\($0)" }.joined())
    }

    struct MissingPlaceholder: Error, Equatable {
        let name: String
    }

    func installedEntry(installation: String, configPath: String, version: String) throws -> String {
        let values = [("configPath", configPath), ("loadedFrom", installation), ("builtVersion", version)]
        for (name, _) in values where !entry.text.contains("const \(name): string | null = null") {
            throw MissingPlaceholder(name: name)
        }
        return values.reduce(entry.text) { text, value in
            text.replacingOccurrences(of: "const \(value.0): string | null = null", with: "const \(value.0): string | null = \(Self.quoted(value.1))")
        }
    }

    private static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func configJSON(
        socketPath: String, tokenPath: String, readyPath: String, installation: String, plugin: String, version: String,
        surfaces: ConnectorSurfaces
    ) -> String {
        ConnectorResources.json([
            "protocol": AgentBridgeCodec.protocolVersion, "socketPath": socketPath, "tokenPath": tokenPath, "readyPath": readyPath,
            "installation": installation, "plugin": plugin, "version": version, "appName": Branding.appName,
        ].merging(surfaces.configFields) { own, _ in own })
    }
}

@MainActor
final class ExtensionConnector: AgentConnector {
    let agent: ExtensionAgent
    let defaultFolder: URL
    private let version: @Sendable (String) async -> ToolCheck
    private let tools: ToolEnvironment
    private let agentsDir: URL
    private let pluginName: String
    private let files: ExtensionConnectorFiles?
    private let home: URL
    private let surfaces: ConnectorSurfaces

    init(
        agent: ExtensionAgent,
        version: (@Sendable (String) async -> ToolCheck)? = nil,
        tools: ToolEnvironment = .shared,
        agentsDir: URL, pluginName: String, surfaces: ConnectorSurfaces, load: (String, String) -> String? = ExtensionConnectorFiles.bundled,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.agent = agent
        self.surfaces = surfaces
        self.version = version ?? { [id = agent.kind.id] in await tools.check(tool: $0, agent: id) }
        self.tools = tools
        self.agentsDir = agentsDir
        self.pluginName = pluginName
        self.files = agent.connectorFiles.load(load)
        self.home = home
        defaultFolder = agent.rule.defaultFolder(home: home)
        copy = .extensionAgent(agent)
    }

    var kind: AgentKind { agent.kind }
    let copy: AgentConnectorCopy
    var isBundled: Bool { files != nil }
    var bundledVersion: String? { files?.version(surfaces: surfaces) }

    func hasFiles(in target: ConnectorTarget) -> Bool {
        FileManager.default.fileExists(atPath: pluginDir(in: target).path)
    }

    func manualUninstall(for target: ConnectorTarget) -> [String] {
        ExtensionConnectorInstaller.manualUninstall(pluginDir: pluginDir(in: target))
    }

    private func pluginDir(in target: ConnectorTarget) -> URL {
        ExtensionConnectorInstaller.pluginDir(in: target.folder, pluginName: agent.folderName(plugin: pluginName))
    }

    func recognizes(folder: URL) -> Bool {
        ConnectorFolders.contains(any: agent.recognizedFiles, in: folder)
    }

    var toolProgram: String? { agent.toolProgram }

    var folderVariable: String? { agent.rule.setupVariable }

    func findTool(in folder: URL, chosen: String?) -> ToolSearch.Result? {
        tools.search(program: agent.toolProgram, agent: kind.id, setup: folder.path, chosen: chosen, extra: agent.extraFolders(home))
    }

    func checkTool(_ tool: String) async -> ToolCheck? { await version(tool) }

    func check(tool: String, target: ConnectorTarget) async -> AgentConnectorModel.State {
        guard let installer = installer(for: target) else { return .unavailable }
        let working = await self.version(tool)
        guard case .working(let text) = working, let version = agent.version(text) else { return .toolNotWorking(working) }
        guard agent.isSupported(version) else { return .toolTooOld(ExtensionAgent.describe(version)) }
        let installed = await Task.detached { installer.installed(installation: target.removing ? nil : target.installation) }.value
        if installed != .absent, target.removing { return .removalUnfinished(nil) }
        guard target.installation != nil, !target.removing else { return .status(.notInstalled) }
        switch installed {
        case .absent: return .status(.notInstalled)
        case .other(let version): return .status(.outdated(installed: version))
        case .current:
            switch await agent.turnedOff(query(tool: tool, target: target, installer: installer)) {
            case .no: return .status(.ready)
            case .yes: return .status(.disabled)
            case .unknown(let reason): return .unconfirmed(reason)
            }
        }
    }

    func install(tool: String, target: ConnectorTarget) async throws {
        guard let installation = target.installation else { throw AgentConnectorError(message: copy.noReason) }
        guard let installer = installer(for: target) else { throw AgentConnectorError(message: copy.unavailable) }
        if let setting = agent.installSetting {
            let setup = query(tool: tool, target: target, installer: installer)
            if try await !setting.isOn(setup) {
                try await setting.set(setup, true)
                try await perform(target) { try $0.recordTurnedOnSetting() }
            }
        }
        try await perform(target) { try $0.install(installation: installation) }
    }

    func update(tool: String, target: ConnectorTarget) async throws {
        guard let installation = target.installation else { throw AgentConnectorError(message: copy.noReason) }
        try await perform(target) { try $0.install(installation: installation) }
    }

    func undoesOnUninstall(in target: ConnectorTarget) -> Bool {
        agent.installSetting != nil && installer(for: target)?.turnedOnSetting == true
    }

    func uninstall(tool: String, target: ConnectorTarget, undoing: Bool) async throws {
        var undoFailure: String?
        if undoing, let setting = agent.installSetting, let installer = installer(for: target), installer.turnedOnSetting {
            let setup = query(tool: tool, target: target, installer: installer)
            do {
                try await setting.set(setup, false)
            } catch {
                undoFailure = setting.undoFailure((error as? AgentConnectorError)?.message ?? error.localizedDescription, setup)
            }
        }
        do {
            try await uninstall(tool: tool, target: target)
        } catch {
            guard let undoFailure else { throw error }
            let reason = (error as? AgentConnectorError)?.message ?? error.localizedDescription
            throw AgentConnectorError(message: "\(reason)\n\(undoFailure)")
        }
        if let undoFailure { throw AgentConnectorError(message: "The connector was uninstalled. \(undoFailure)") }
    }

    func uninstall(tool: String, target: ConnectorTarget) async throws { try await perform(target) { try $0.uninstall() } }

    private func query(tool: String, target: ConnectorTarget, installer: ExtensionConnectorInstaller) -> ExtensionSetupQuery {
        let unset = agent.rule.profileVariables.flatMap { ["-u", $0] }
        let variable = agent.rule.setupVariable
        let setup = unset + (target.isDefault ? ["-u", variable] : ["\(variable)=\(target.folder.path)"])
        let (tools, kind) = (tools, kind.id)
        return ExtensionSetupQuery(
            setupFolder: target.folder, pluginDir: installer.pluginDir, home: home,
            run: { arguments in await tools.run(["/usr/bin/env"] + setup + [tool] + arguments, tool: tool, agent: kind) })
    }

    private func installer(for target: ConnectorTarget) -> ExtensionConnectorInstaller? {
        guard let files else { return nil }
        return ExtensionConnectorInstaller(
            agent: agent, setupFolder: target.folder, pluginName: pluginName,
            socketPath: agentsDir.appendingPathComponent("bridge.sock").path,
            tokenPath: agentsDir.appendingPathComponent("token").path,
            readyPath: agentsDir.appendingPathComponent("ready.json").path,
            files: files, surfaces: surfaces)
    }

    private func perform(_ target: ConnectorTarget, _ action: @escaping @Sendable (ExtensionConnectorInstaller) throws -> Void) async throws {
        guard let installer = installer(for: target) else { throw AgentConnectorError(message: copy.unavailable) }
        let failure: String? = await Task.detached {
            do {
                try action(installer)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
        if let failure { throw AgentConnectorError(message: failure) }
    }
}
