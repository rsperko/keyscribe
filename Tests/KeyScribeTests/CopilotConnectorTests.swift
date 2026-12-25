import Foundation
import Testing
@testable import KeyScribeApp
import KeyScribeKit

@MainActor
struct CopilotConnectorTests {
    private final class CLI: @unchecked Sendable {
        private let lock = NSLock()
        private var settings: String
        private var failure: (arguments: [String], output: String)?
        private var calls: [[String]] = []
        private var autoUpdate: [String] = []

        init(experimental: Bool) { settings = experimental ? #"{"experimental":true}"# : "{}" }

        var commands: [[String]] { lock.withLock { calls } }
        var writes: [[String]] { commands.filter { $0.suffix(3).prefix(2) == ["config", "experimental"] } }
        var updateValues: [String] { lock.withLock { autoUpdate } }
        func giveSettings(_ answer: String) { lock.withLock { settings = answer } }
        func fail(_ arguments: [String], with output: String) { lock.withLock { failure = (arguments, output) } }
        func clearFailure() { lock.withLock { failure = nil } }

        func run(_ argv: [String], _ environment: [String: String]) -> ToolCLI.Ran {
            lock.withLock {
                calls.append(argv)
                autoUpdate.append(environment["COPILOT_AUTO_UPDATE"] ?? "unset")
                if let failure, argv.suffix(failure.arguments.count).elementsEqual(failure.arguments) {
                    return ToolCLI.Ran(end: .exited(1), output: Data(failure.output.utf8))
                }
                let output: String
                switch Array(argv.suffix(3)) {
                case ["config", "--list", "--json"]: output = settings
                case ["config", "experimental", "on"]: settings = #"{"experimental":true}"#; output = ""
                case ["config", "experimental", "off"]: settings = #"{"experimental":false}"#; output = ""
                default: output = "GitHub Copilot CLI 1.0.129.\nRun 'copilot update' to check for updates.\n"
                }
                return ToolCLI.Ran(end: .exited(0), output: Data(output.utf8))
            }
        }
    }

    @MainActor

    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ks-copilot-\(UUID().uuidString)")
        let cli: CLI
        let connector: ExtensionConnector
        let setup: ConnectorSetupModel
        var plugin: URL { setup.folder.appendingPathComponent("extensions/keyscribe-dev-copilot") }
        var record: URL { plugin.appendingPathComponent("settings-changed.json") }
        let tool = "/test-bin/copilot"

        init(experimental: Bool) {
            let cli = CLI(experimental: experimental)
            self.cli = cli
            let tools = ToolEnvironment(
                appEnvironment: ["PATH": "/test-bin", "COPILOT_HOME": "/wrong-folder", "COPILOT_AUTO_UPDATE": "true"], shell: "/bin/zsh",
                execute: { argv, _, environment, _, _ in cli.run(argv, environment) }, isExecutable: { $0 == "/test-bin/copilot" })
            let registry = ConnectorSetupRegistry(directory: root.appendingPathComponent("agents"))
            connector = ExtensionConnector(
                agent: .copilot, tools: tools, agentsDir: root.appendingPathComponent("agents"), pluginName: "keyscribe-dev", surfaces: .builtIn, home: root)
            setup = ConnectorSetupModel(folder: root.appendingPathComponent("chosen"), isDefault: false, connector: connector, registry: registry, tools: tools, retire: { _ in })
        }

        func clean() { try? FileManager.default.removeItem(at: root) }
    }

    @Test(arguments: [false, true])
    func installRecordsOnlyItsOwnChangeAndOnlyUndoTurnsItOff(undoing: Bool) async throws {
        let fixture = Fixture(experimental: false)
        defer { fixture.clean() }
        let (setup, cli) = (fixture.setup, fixture.cli)
        let prefix = ["/usr/bin/env", "COPILOT_HOME=\(setup.folder.path)", fixture.tool]
        await setup.install()
        #expect(setup.state == .status(.ready))
        #expect(setup.undoesOnUninstall)
        let record = try Data(contentsOf: fixture.record)
        #expect(try JSONDecoder().decode([String: Bool].self, from: record) == ["turnedOn": true])
        #expect(cli.writes == [prefix + ["config", "experimental", "on"]])
        #expect(Set(cli.updateValues) == ["false"])
        await setup.install()
        #expect(cli.writes.count == 1)
        cli.giveSettings(#"{"experimental":false}"#)
        await setup.update()
        #expect(setup.state == .status(.disabled))
        #expect(setup.undoesOnUninstall)
        #expect(try Data(contentsOf: fixture.record) == record)
        #expect(cli.writes.count == 1)
        cli.giveSettings(#"{"experimental":true}"#)
        await setup.remove(undoing: undoing)
        #expect(setup.state == .status(.notInstalled))
        #expect(!fixture.connector.hasFiles(in: setup.target))
        #expect(cli.writes == [prefix + ["config", "experimental", "on"]] + (undoing ? [prefix + ["config", "experimental", "off"]] : []))
    }

    @Test func anExistingSettingIsNotRecordedOrWritten() async {
        let fixture = Fixture(experimental: true)
        defer { fixture.clean() }
        await fixture.setup.install()
        #expect(fixture.setup.state == .status(.ready))
        #expect(!fixture.setup.undoesOnUninstall)
        #expect(!FileManager.default.fileExists(atPath: fixture.record.path))
        await fixture.setup.remove(undoing: true)
        #expect(fixture.setup.state == .status(.notInstalled))
        #expect(fixture.cli.writes.isEmpty)
    }

    @Test func failureTurningOnExperimentalFeaturesKeepsTheReasonAndRetriesInstall() async {
        let fixture = Fixture(experimental: false)
        defer { fixture.clean() }
        let (setup, cli) = (fixture.setup, fixture.cli)
        cli.fail(["config", "experimental", "on"], with: "Error: settings.json is read-only.")
        await setup.install()
        #expect(setup.state == .failed("copilot config experimental on stopped with exit code 1: Error: settings.json is read-only."))
        #expect(!setup.undoesOnUninstall)
        #expect(!fixture.connector.hasFiles(in: setup.target))
        cli.clearFailure()
        await setup.retry()
        #expect(setup.state == .status(.ready))
        #expect(setup.undoesOnUninstall)
        #expect(cli.writes.count == 2)
    }

    @Test func installedStatusUsesCopilotsSettingsWithoutRepairingThem() async {
        let fixture = Fixture(experimental: true)
        defer { fixture.clean() }
        let (setup, cli) = (fixture.setup, fixture.cli)
        await setup.install()
        for settings in ["{}", #"{"experimental":true,"extensions":{"enabled":false}}"#,
                         #"{"experimental":true,"extensions":{"disabledExtensions":["user:keyscribe-dev-copilot"]}}"#] {
            cli.giveSettings(settings)
            await setup.refresh()
            #expect(setup.state == .status(.disabled))
        }
        cli.fail(["config", "--list", "--json"], with: "Error: settings.json is not valid JSON. Fix the file, then try again.")
        await setup.refresh()
        #expect(setup.state == .unconfirmed("copilot config --list --json stopped with exit code 1: Error: settings.json is not valid JSON. Fix the file, then try again."))
        #expect(setup.isInstalled)
        #expect(cli.writes.isEmpty)
    }

    @Test func theInstalledFilesAgreeWithTheBundleIncludingTheLoader() async throws {
        let fixture = Fixture(experimental: true)
        defer { fixture.clean() }
        let (setup, plugin) = (fixture.setup, fixture.plugin)
        await setup.install()
        #expect(setup.state == .status(.ready))
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: plugin.path)) == ["index.ts", "core.ts", "node-host.ts", "extension.mjs", "keyscribe.json"])
        let files = try #require(ExtensionAgent.copilot.connectorFiles.load())
        let version = try #require(fixture.connector.bundledVersion)
        let installation = try #require(setup.target.installation)
        let config = plugin.appendingPathComponent("keyscribe.json")
        let entry = try files.installedEntry(installation: installation, configPath: config.path, version: version)
        #expect(try String(contentsOf: plugin.appendingPathComponent("index.ts"), encoding: .utf8) == entry)
        for file in files.shared {
            #expect(try String(contentsOf: plugin.appendingPathComponent(file.name), encoding: .utf8) == file.text)
        }
        let loader = plugin.appendingPathComponent("extension.mjs")
        try FileManager.default.removeItem(at: loader)
        await setup.refresh()
        #expect(setup.state == .status(.outdated(installed: version)))
        try Data("export {}".utf8).write(to: loader)
        await setup.refresh()
        #expect(setup.state == .status(.outdated(installed: version)))
        await setup.update()
        #expect(setup.state == .status(.ready))
    }

    @Test func theConsentNoteIsOptInForExtensionConnectors() {
        let setup = Fixture(experimental: false).setup
        #expect(setup.copy.installNote?.contains("if they’re off") == true)
        #expect(setup.copy.installNote?.contains("any repository or folder") == true)
        #expect(AgentConnectorCopy.extensionAgent(.pi).installNote == nil)
        #expect(AgentConnectorCopy.extensionAgent(.omp).installNote == nil)
    }
}
