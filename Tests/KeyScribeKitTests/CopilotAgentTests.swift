import Foundation
import Testing
@testable import KeyScribeKit

struct CopilotAgentTests {
    @Test func theVersionComesFromTheCLI() {
        let output = "GitHub Copilot CLI 1.0.129.\nRun 'copilot update' to check for updates.\n"
        guard case .working(let version) = ToolCheck.judge(.exited(0), output: output) else {
            Issue.record("ToolCheck did not find Copilot’s version.")
            return
        }
        #expect(version == "1.0.129")
        #expect(CopilotCLI.minimumVersion == [1, 0, 129])
        #expect(CopilotCLI.version(in: version) == [1, 0, 129])
        #expect(CopilotCLI.version(in: "1..129") == nil)
        #expect(CopilotCLI.version(in: "1.0.129.") == nil)
    }

    @Test func settingsDistinguishUnsetAndTurnedOffFromAnUnreadableAnswer() throws {
        let defaults = try #require(CopilotCLI.readSettings("{}", folderName: "keyscribe-copilot"))
        #expect(!defaults.experimental && !defaults.extensionsOff && !defaults.connectorOff)
        let disabled = try #require(CopilotCLI.readSettings(
            #"{"extensions":{"enabled":false,"disabledExtensions":["user:keyscribe-copilot"],"mode":"disabled"},"experimental":true}"#,
            folderName: "keyscribe-copilot"))
        #expect(disabled.experimental && disabled.extensionsOff && disabled.connectorOff)
        let other = try #require(CopilotCLI.readSettings(#"{"extensions":{"disabledExtensions":["user:another"]}}"#, folderName: "keyscribe-copilot"))
        #expect(!other.connectorOff)
        for invalid in ["not JSON", "[]", #"{"experimental":1}"#, #"{"extensions":null}"#, #"{"extensions":{"disabledExtensions":"user:keyscribe-copilot"}}"#] {
            #expect(CopilotCLI.readSettings(invalid, folderName: "keyscribe-copilot") == nil)
        }
    }

    @Test func discoveryFindsTheTerminalProcessNotItsExtension() {
        let brew = "/opt/homebrew/bin/copilot"
        let node = "/opt/homebrew/bin/node"
        let npm = "/opt/homebrew/lib/node_modules/@github/copilot/index.js"
        let running = [
            process(10, tool: brew),
            process(11, parent: 10, tool: brew, arguments: ["--extension"]),
            process(20, tool: node, arguments: [npm], environment: ["COPILOT_HOME": "~/work-copilot"]),
            process(21, parent: 20, tool: brew, arguments: ["--extension"], tty: nil),
            process(30, tool: brew, arguments: ["-p", "hello"], tty: nil),
            process(31, tool: brew, arguments: ["-p", "hello"]),
        ]
        let found = AgentProcesses.classify(running, rule: .copilot, home: "/Users/a", resolve: {
            $0 == npm ? .init(path: npm, executable: true) : nil
        })
        #expect(found.candidates.map(\.pid) == [10, 20, 31])
        #expect(found.candidates.map(\.agent) == ["copilot", "copilot", "copilot"])
        #expect(found.candidates.map(\.setup) == ["/Users/a/.copilot", "/Users/a/work-copilot", "/Users/a/.copilot"])
        #expect(found.candidates.map(\.tool) == [brew, npm, brew])
        #expect(found.candidates.map(\.runtime) == [nil, node, nil])
    }

    private func process(
        _ pid: Int, parent: Int = 1, tool: String, arguments: [String] = [], environment: [String: String] = [:], tty: String? = "/dev/ttys001"
    ) -> TerminalProcess {
        TerminalProcess(
            pid: pid, parent: parent, tty: tty, arguments: [tool] + arguments, environment: environment,
            executable: tool, app: nil, directory: "/src/work", startedAt: pid, argumentsReadable: true)
    }
}
