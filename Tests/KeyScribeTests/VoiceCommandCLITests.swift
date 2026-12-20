import Foundation
import KeyScribeKit
import Testing
@testable import KeyScribeApp

@MainActor
struct VoiceCommandCLITests {
    private func supportDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keyscribe-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let note = VoiceCommandScript(name: "note", run: ["/bin/echo", "{text}"])
        try VoiceCommandStore.write(VoiceCommandConfig(scripts: [note]), to: dir)
        return dir
    }

    @Test func theCommandLineNeverRunsAScript() async throws {
        let system = VoiceCommandRunnerTests.FakeSystem()
        let status = await VoiceCommandCLI.run(
            transcript: "run note hello", supportDir: try supportDir(), system: system)
        #expect(status == 0)
        #expect(system.scriptRuns.isEmpty)
    }

    @Test func previewingWritesNothingToTheConfigFolder() async throws {
        let dir = try supportDir()
        let modes = dir.appendingPathComponent("modes")
        try FileManager.default.createDirectory(at: modes, withIntermediateDirectories: true)
        try "schema_version = 2\nname = \"Notes\"\n".write(
            to: modes.appendingPathComponent("notes.toml"), atomically: true, encoding: .utf8)
        let before = Set(try FileManager.default.subpathsOfDirectory(atPath: dir.path))
        _ = await VoiceCommandCLI.run(
            transcript: "run note hello", supportDir: dir, system: VoiceCommandRunnerTests.FakeSystem(), output: { _ in })
        let after = Set(try FileManager.default.subpathsOfDirectory(atPath: dir.path))
        #expect(after.subtracting(before).isEmpty, "preview created \(after.subtracting(before).sorted())")
    }

    @Test func theCommandLineNeverOpensAnApp() async throws {
        let system = VoiceCommandRunnerTests.FakeSystem()
        system.installed = [.init(name: "Mail", bundleId: "com.apple.mail")]
        let status = await VoiceCommandCLI.run(
            transcript: "open mail", supportDir: try supportDir(), system: system)
        #expect(status == 0)
        #expect(system.opened.isEmpty)
        #expect(system.activatedPids.isEmpty)
    }

    @Test func theDryRunUsesTheAppScopeOnlyWhenFindingItemsIsOn() async throws {
        let dir = try supportDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let system = VoiceCommandRunnerTests.FakeSystem()
        let chrome = "com.google.Chrome"
        system.running = [.init(name: "Google Chrome", bundleId: chrome, spokenNames: ["Google Chrome", "Chrome"])]
        system.tabBrowserIds = [chrome]
        system.tabs = [.init(browserBundleId: chrome, window: 1, tab: 1, url: "https://example.com", title: "Weather")]

        let found = await VoiceCommandCLI.run(
            transcript: "open chrome weather", supportDir: dir, system: system, output: { _ in })
        #expect(found == 0)
        #expect(system.tabReads == [chrome])

        var settings = Settings.defaults
        settings.voiceCommands.findInApps = false
        try SettingsStore.write(settings, to: dir)
        let skipped = await VoiceCommandCLI.run(
            transcript: "open chrome weather", supportDir: dir, system: system, output: { _ in })
        #expect(skipped != 0)
        #expect(system.tabReads == [chrome, nil])
        #expect(system.focused.isEmpty && system.opened.isEmpty)
    }

    @Test func theDryRunNamesRulesThatNeverRunAndSkipsOtherModesFiles() async throws {
        let dir = try supportDir()
        try """
        schema_version = 1
        [[rules]]
        heard = '(o+)+'
        replace = 'oh'
        regex = true
        """.write(to: dir.appendingPathComponent(ReplacementsStore.fileName), atomically: true, encoding: .utf8)
        let modesDir = dir.appendingPathComponent("modes", isDirectory: true)
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        try "name = \"Broken\"\nnot = [valid".write(
            to: modesDir.appendingPathComponent("broken.toml"), atomically: true, encoding: .utf8)
        var lines: [String] = []
        _ = await VoiceCommandCLI.run(
            transcript: "run note hello", supportDir: dir, system: VoiceCommandRunnerTests.FakeSystem()) { lines.append($0) }
        let ignored = lines.filter { $0.hasPrefix("ignored:") }
        #expect(ignored.count == 1)
        #expect(ignored.first?.contains("replacements.toml") == true)
        #expect(ignored.first?.contains("(o+)+") == true)
    }

    @Test func theDryRunNamesARuleInTheVoiceCommandsModeThatNeverRuns() async throws {
        let dir = try supportDir()
        let modesDir = dir.appendingPathComponent("modes", isDirectory: true)
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        var mode = Mode(id: Mode.voiceCommandsId, name: "Voice Commands")
        mode.replacements = .init(rules: [.init(heard: "(o+)+", replace: "oh", regex: true)])
        try ModeStore.write(mode, to: modesDir)
        var lines: [String] = []
        _ = await VoiceCommandCLI.run(
            transcript: "run note hello", supportDir: dir, system: VoiceCommandRunnerTests.FakeSystem()) { lines.append($0) }
        let ignored = lines.filter { $0.hasPrefix("ignored:") }
        #expect(ignored.count == 1)
        #expect(ignored.first?.contains("\(Mode.voiceCommandsId).toml — \u{201C}(o+)+\u{201D}") == true)
    }
}
