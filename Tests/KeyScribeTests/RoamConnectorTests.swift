import Foundation
import KeyScribeKit
import Synchronization
import Testing
@testable import KeyScribeApp

@MainActor
struct RoamConnectorTests {
    final class Pi: Sendable {
        struct State {
            var running = ["default"]
            var plugin: String? = "loaded"
            var applyStatus: Int32 = 0
            var applyOutput = ""
            var calls: [[String]] = []
        }
        let state = Mutex(State())

        func answer(_ argv: [String]) -> HostCLI.Output {
            state.withLock { state in
                let arguments = Array(argv.dropFirst())
                state.calls.append(arguments)
                func said(_ text: String, _ status: Int32 = 0, _ error: String = "") -> HostCLI.Output {
                    HostCLI.Output(status: status, stdout: Data(text.utf8), stderr: error, truncated: false)
                }
                switch arguments.first {
                case "list": return said(#"{"pis":[\#(state.running.map { #"{"name":"\#($0)","state":"running"}"# }.joined(separator: ","))]}"#)
                case "status": return said("", state.running.isEmpty ? 1 : 0)
                case "apply": return said(state.applyOutput, state.applyStatus, state.applyStatus == 0 ? "" : "pi-roam: the apply was refused\nUsage")
                default: return said(#"{"plugins":[\#(state.plugin.map { #"{"name":"keyscribe-dev.dictation","state":"\#($0)"}"# } ?? "")]}"#)
                }
            }
        }
        var calls: [[String]] { state.withLock { $0.calls } }
    }

    private func scratch() -> (home: URL, agents: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ks-roam-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return (home, root.appendingPathComponent("agents", isDirectory: true))
    }

    private func connector(_ pi: Pi, _ home: URL, _ agents: URL) -> RoamConnector {
        let tools = ToolEnvironment(home: home.path, appEnvironment: [:], execute: { _, _, _, _, _ in .init(end: .exited(0), output: Data("1.12.0".utf8)) })
        return RoamConnector(agentsDir: agents, pluginName: "keyscribe-dev", home: home, tools: tools, run: { argv, _, _ in pi.answer(argv) })
    }

    private func target(_ folder: URL, installation: String? = "inst-r", removing: Bool = false) -> ConnectorTarget {
        ConnectorTarget(folder: folder, isDefault: true, installation: installation, removing: removing)
    }

    private func family(_ home: URL) -> URL { home.appendingPathComponent(".config/pi", isDirectory: true) }

    @Test func installingWritesThePluginUnderThisAppsNameAndAppliesItToEveryRunningPi() async throws {
        let (home, agents) = scratch()
        let pi = Pi()
        pi.state.withLock { $0.running = ["default", "work"] }
        let connector = connector(pi, home, agents)
        try await connector.install(tool: "/bin/pi-roam", target: target(family(home)))
        let folder = family(home).appendingPathComponent("plugins/keyscribe-dev")
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == Set(RoamPluginFiles.names + PageConnectorFiles.shared))
        let manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("plugin.json"))) as? [String: Any])
        #expect(manifest["name"] as? String == "keyscribe-dev.dictation")
        #expect(manifest["title"] as? String == Branding.appName)
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            #expect(!text.contains("keyscribe.dictation"), "\(name) names another app's plugin")
            #expect(!text.contains("../"), "\(name) reaches outside its folder")
        }
        let config = try String(contentsOf: folder.appendingPathComponent("config.ts"), encoding: .utf8)
        #expect(config.contains("inst-r"))
        #expect(pi.calls.filter { $0.first == "apply" } == [["apply", "--pi", "default"], ["apply", "--pi", "work"]])
        #expect(await connector.check(tool: "/bin/pi-roam", target: target(family(home))) == .status(.ready))
    }

    @Test func aFolderOfItsOwnIsAppliedByThatFolder() async throws {
        let (home, agents) = scratch()
        let pi = Pi()
        let connector = connector(pi, home, agents)
        let own = home.appendingPathComponent("pi-work", isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        #expect(!connector.recognizes(folder: own))
        try Data("{}".utf8).write(to: own.appendingPathComponent("pi.json"))
        #expect(connector.recognizes(folder: own))
        try await connector.install(tool: "/bin/pi-roam", target: target(own))
        #expect(pi.calls.contains(["apply", "--dir", own.path]))
        #expect(connector.manualUninstall(for: target(own)).last == "pi-roam apply --dir ~/pi-work")
    }

    @Test func withNoPiRunningTheFilesWaitForItsNextStart() async throws {
        let (home, agents) = scratch()
        let pi = Pi()
        pi.state.withLock { $0.running = [] }
        let connector = connector(pi, home, agents)
        try await connector.install(tool: "/bin/pi-roam", target: target(family(home)))
        #expect(!pi.calls.contains { $0.first == "apply" })
        #expect(await connector.check(tool: "/bin/pi-roam", target: target(family(home))) == .status(.ready))
    }

    @Test(arguments: [
        ("off", AgentConnectorModel.State.status(.disabled)), ("changed", .broken(RoamConnector.notLoaded)), (nil, .broken(RoamConnector.notLoaded)),
    ] as [(String?, AgentConnectorModel.State)])
    func settingsSaysHowThePluginStandsInARunningPi(state: String?, expected: AgentConnectorModel.State) async throws {
        let (home, agents) = scratch()
        let pi = Pi()
        let connector = connector(pi, home, agents)
        try await connector.install(tool: "/bin/pi-roam", target: target(family(home)))
        pi.state.withLock { $0.plugin = state }
        #expect(await connector.check(tool: "/bin/pi-roam", target: target(family(home))) == expected)
    }

    @Test func aRefusedApplyAndAPluginThatDoesNotBuildAreFailedInstalls() async throws {
        let (home, agents) = scratch()
        let pi = Pi()
        let connector = connector(pi, home, agents)
        pi.state.withLock { $0.applyStatus = 1 }
        await #expect { try await connector.install(tool: "/bin/pi-roam", target: target(family(home))) } throws: {
            ($0 as? AgentConnectorError)?.message == "pi-roam: the apply was refused"
        }
        pi.state.withLock { $0.applyStatus = 0; $0.plugin = "changed"; $0.applyOutput = "workers  failed to build: keyscribe-dev.dictation" }
        await #expect { try await connector.install(tool: "/bin/pi-roam", target: target(family(home))) } throws: {
            ($0 as? AgentConnectorError)?.message == "workers  failed to build: keyscribe-dev.dictation"
        }
    }

    @Test func aChangedFileIsOutdatedAndUninstallingLeavesTheOtherPlugins() async throws {
        let (home, agents) = scratch()
        let pi = Pi()
        let connector = connector(pi, home, agents)
        let other = family(home).appendingPathComponent("plugins/other/plugin.json")
        try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: other)
        try await connector.install(tool: "/bin/pi-roam", target: target(family(home)))
        try Data("older".utf8).write(to: connector.pluginFolder(family(home)).appendingPathComponent("worker.ts"))
        #expect(await connector.check(tool: "/bin/pi-roam", target: target(family(home))) == .status(.outdated(installed: "")))
        #expect(await connector.check(tool: "/bin/pi-roam", target: target(family(home), installation: nil, removing: true)) == .removalUnfinished(nil))
        try await connector.uninstall(tool: "/bin/pi-roam", target: target(family(home), removing: true))
        #expect(try FileManager.default.contentsOfDirectory(atPath: family(home).appendingPathComponent("plugins").path) == ["other"])
        #expect(pi.calls.last == ["apply", "--pi", "default"])
        #expect(await connector.check(tool: "/bin/pi-roam", target: target(family(home), installation: nil, removing: true)) == .status(.notInstalled))
    }
}
