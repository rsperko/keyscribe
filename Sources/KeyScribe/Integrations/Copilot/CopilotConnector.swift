import Foundation
import KeyScribeKit

extension ExtensionAgent {
    static let copilot = ExtensionAgent(
        kind: .copilot,
        rule: .copilot,
        extraFolders: { ToolSearch.nodeInstallFolders(home: $0) },
        minimumVersion: CopilotCLI.minimumVersion,
        version: { CopilotCLI.version(in: $0) },
        turnedOff: { query in
            do {
                let settings = try await CopilotSetup.readSettings(query)
                return settings.experimental && !settings.extensionsOff && !settings.connectorOff ? .no : .yes
            } catch {
                return .unknown((error as? AgentConnectorError)?.message ?? error.localizedDescription)
            }
        },
        recognizedFiles: ["settings.json", "extensions", "session-state"],
        wording: .init(
            disabledAdvice: "Run copilot config experimental on if experimental features are off. If extensions or the connector are turned off, turn them back on in Copilot with /extensions. Then quit open conversations and reopen them with copilot --resume.",
            updateStep: "Run copilot update",
            minimumReason: "no older GitHub Copilot CLI has been checked with it",
            alsoSearched: ["under Node version managers"],
            foldersHelp: "A configuration folder is where GitHub Copilot CLI loads its settings: \(AgentProcesses.Rule.copilot.defaultSetup), or the folder \(AgentProcesses.Rule.copilot.setupVariable) names. Copilot asks whether to launch the connector. Choosing No keeps that conversation from connecting.",
            installNote: "GitHub Copilot needs experimental features to load extensions. Installing turns them on if they’re off. When Copilot first asks whether to launch the connector, choose “any repository or folder” to approve it once for all folders.",
            undoOnUninstallLabel: "Uninstall and Turn Off Experimental Features",
            undoOnUninstallNote: "\(Branding.appName) turned on GitHub Copilot’s experimental features to load the connector. Choose whether to turn them back off; other extensions also need them."),
        connectorFiles: .init(
            entry: .init("copilot", installedAs: "index.ts"),
            shared: [.init("core"), .init("node-host"), .init("extension", extension: "mjs")]),
        installSetting: .init(
            isOn: { try await CopilotSetup.readSettings($0).experimental }, set: CopilotSetup.setExperimental,
            undoFailure: { reason, query in
                let folder = ShellWord.path(query.setupFolder.path, home: query.home.path)
                let command = "\(AgentProcesses.Rule.copilot.setupVariable)=\(folder) copilot config experimental off"
                return "Couldn’t turn off GitHub Copilot’s experimental features: \(reason)\nRun \(command) to turn them off."
            }))
}

private enum CopilotSetup {
    static func readSettings(_ query: ExtensionSetupQuery) async throws -> CopilotCLI.Settings {
        let answer = try await config(["--list", "--json"], in: query)
        guard let settings = CopilotCLI.readSettings(answer, folderName: query.pluginDir.lastPathComponent) else {
            throw AgentConnectorError(message: "GitHub Copilot returned settings that \(Branding.appName) can’t read.")
        }
        return settings
    }

    static func setExperimental(_ query: ExtensionSetupQuery, _ on: Bool) async throws {
        _ = try await config(["experimental", on ? "on" : "off"], in: query)
    }

    private static func config(_ arguments: [String], in query: ExtensionSetupQuery) async throws -> String {
        let files = FileManager.default
        let logs = files.temporaryDirectory.appendingPathComponent("keyscribe-cli-logs-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: logs) }
        let ran = await query.run(["--log-dir", logs.path, "config"] + arguments)
        let command = (["copilot", "config"] + arguments).joined(separator: " ")
        switch ran.end {
        case .exited(0): return ran.text
        case .exited(let status):
            let said = ran.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ToolCheck.shownOutputLimit)
            throw AgentConnectorError(message: "\(command) stopped with exit code \(status)" + (said.isEmpty ? "." : ": \(said)"))
        case .signaled(let signal): throw AgentConnectorError(message: "\(command) was stopped by signal \(signal).")
        case .timedOut(let seconds): throw AgentConnectorError(message: "\(command) did not finish within \(seconds) seconds.")
        case .couldNotStart(let reason): throw AgentConnectorError(message: "\(command) could not start: \(reason)")
        }
    }
}
