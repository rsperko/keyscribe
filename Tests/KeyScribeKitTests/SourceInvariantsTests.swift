import Foundation
import Testing

struct SourceInvariantsTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    @Test func theConnectorsNameNoTerminalOrMultiplexer() throws {
        let connectors = [
            "Sources/KeyScribe/Resources/ClaudeConnector/register.js", "Sources/KeyScribe/Resources/PiConnector/index.ts",
            "Sources/KeyScribe/Resources/BBPlugin/keyscribe.ts", "Sources/KeyScribe/Resources/BBPlugin/server.ts",
            "Sources/KeyScribe/Resources/BBPlugin/app.tsx",
        ]
        var sources: [String: String] = [:]
        for path in connectors { sources[path] = try String(contentsOf: Self.repoRoot.appendingPathComponent(path), encoding: .utf8) }
        let rule = SourceRule(
            pattern: #"(?i)herdr|tmux|zellij|ghostty|iterm|cmux|warp"#, allowed: [:],
            reason: "A connector reads the keys and runs the focus commands its configuration lists, generated from the "
                + "routes; a surface's name in a connector is a fallback no route controls (docs/development/areas/voice-commands.md).")
        #expect(sources.count == connectors.count)
        #expect(rule.violations(in: sources).isEmpty, "\(rule.reason)\n\(rule.violations(in: sources).joined(separator: "\n"))")
    }

    @Test func aConnectorArmsARepeatingTimerOnlyWhereOneIsAllowedWithItsReason() throws {
        let sources = try SourceInvariants.swiftFiles(under: Self.repoRoot, in: "Sources/KeyScribe/Resources", extensions: ["ts", "tsx", "js", "sh"])
        #expect(sources.count >= 8)
        let rule = SourceRule(
            pattern: #"\bsetInterval\("#,
            allowed: [
                "Sources/KeyScribe/Resources/UltimateConnector/page.ts": 1,
                "Sources/KeyScribe/Resources/BBPlugin/app.tsx": 1,
            ],
            reason: "A connector runs inside the user's agent and wakes it for nothing while nothing changes; it reports "
                + "on events and waits on held requests or a watched folder. A page re-read allowed here catches what the "
                + "page's own events miss, such as a dialog shown by a style change alone (docs/development/areas/voice-commands.md).")
        #expect(rule.violations(in: sources).isEmpty, "\(rule.reason)\n\(rule.violations(in: sources).joined(separator: "\n"))")
    }

    @Test func theAppSourcesKeepEveryInvariant() throws {
        let sources = try SourceInvariants.swiftFiles(under: Self.repoRoot, in: "Sources")
        #expect(!sources.isEmpty)
        for rule in SourceInvariants.rules {
            let found = rule.violations(in: sources)
            #expect(found.isEmpty, "\(rule.reason)\n\(found.joined(separator: "\n"))")
        }
    }

    @Test func theGPURuleCatchesEverySpellingOfAGPURoute() {
        let path = "Sources/KeyScribe/Adapters/Engine.swift"
        let rule = SourceInvariants.noGPU
        for line in [
            "let units: MLComputeUnits = .all", "config.computeUnits = .all", "encoderComputeUnits: .all,",
            "alignmentComputeUnits: .cpuAndGPU", "let units = fast ? .cpuAndGPU: .cpuOnly", "let units = fast ? .cpuAndGPU : .cpuOnly",
            "computeUnits: .aneTailGpu,", "computeUnits: KokoroAneComputeUnits.default,", "case \"gpu\": .aneTailGpu",
            "let config = MLModelConfiguration()", "let compute = ModelComputeOptions(",
            "let compute = ModelComputeOptions(audioEncoderCompute: .cpuAndNeuralEngine)", "melCompute: .all,",
            "let units = MLComputeUnits.all",
        ] {
            #expect(rule.violations(in: [path: line]) == ["\(path):1: \(line)"], "\(line)")
        }
        for line in [
            "case .cpuAndGPU: \"CPU and GPU\"", "case .aneTailGpu: .gpuTail", "case .all: return wipeAll()",
            "static let computeOptions = ModelComputeOptions(melCompute: .cpuOnly, audioEncoderCompute: .cpuAndNeuralEngine)",
            "MLModelConfigurationUtils.defaultConfiguration(computeUnits: .cpuOnly)",
            "computeUnits: KokoroAneComputeUnits.aneTailCpu", "// .cpuAndGPU in a comment", "let all = SpeechModelCatalog.all",
        ] {
            #expect(rule.violations(in: [path: line]).isEmpty, "\(line)")
        }
        #expect(rule.violations(in: ["Tests/KeyScribeTests/X.swift": "let units: MLComputeUnits = .all"]).isEmpty)
    }

    @Test func theControlStateRuleCatchesAReadOrACallIntoDictation() {
        let path = SourceInvariants.controlStateServerPath
        let rule = SourceInvariants.controlStateOnlyPublishes
        for line in [
            "let n = read(fd, &buffer, 64)", "let n = recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)", "let n = readv(fd, &vectors, 1)",
            "let handle = FileHandle(fileDescriptor: fd)", "let channel = DispatchIO(type: .stream, fileDescriptor: fd, queue: queue) { _ in }", "controller.cancel()",
            "weak var owner: DictationController?", "NSApp.delegate",
        ] {
            #expect(rule.violations(in: [path: line]) == ["\(path):1: \(line)"], "\(line)")
        }
        #expect(rule.violations(in: ["Sources/Other.swift": "read(fd, &buffer, 64)"]).isEmpty)
    }

    @Test func theUsageRulesCatchACollectorASenderAndATextField() {
        let rules = SourceInvariants.rules
        let found = { (path: String, line: String) in rules.flatMap { $0.violations(in: [path: line]) } }
        #expect(found("Sources/KeyScribe/Sink.swift", "final class FileSink: UsageSink {") == ["Sources/KeyScribe/Sink.swift:1: final class FileSink: UsageSink {"])
        #expect(found("Sources/KeyScribe/Sink.swift", "extension Uploader: Sendable, UsageSink {}").count == 1)
        #expect(found("Sources/KeyScribe/Sink.swift", "final class FileSink:\n    UsageSink {}").count == 1)
        #expect(found("Sources/KeyScribe/Sink.swift", "protocol LocalSink: UsageSink {}\nfinal class FileSink: LocalSink {}").count == 1)
        #expect(found("Sources/KeyScribe/Sink.swift", "typealias S = UsageSink\nfinal class FileSink: S {}").count == 1)
        let recorder = "Sources/KeyScribe/Take/TakeRecorder.swift"
        #expect(found(recorder, "channel.send(.take(UsageTake(id: id)))").count == 1)
        #expect(found(recorder, "controller.usage?.send(.take(.init(id: id)))").count == 1)
        #expect(found(recorder, "let send: (UsageEvent) -> Void").count == 1)
        #expect(found(recorder, "controller.usage?.send(.dropped(1))").count == 1)
        #expect(found(recorder, "channel.send(.take (take))").count == 1)
        #expect(found(recorder, "channel.send(.`take`(take))").count == 1)
        let seamHelper = "if dropped > 0 { await sink.record(.dropped(dropped)) }\npublic func send(_ take: UsageTake) { send(.take(take)) }"
        #expect(found(SourceInvariants.usagePath, seamHelper).count == 2)
        #expect(found("Sources/KeyScribe/DictationController.swift", "    var usage: UsageChannel?").count == 1)
        #expect(found("Sources/KeyScribe/DictationController.swift", "    private var usage: UsageChannel?").isEmpty)
        #expect(found("Sources/KeyScribe/DictationController.swift", "    private(set) var usage: UsageChannel?").count == 1)
        #expect(found("Sources/KeyScribe/DictationController.swift", "    nonisolated(unsafe) private var usage: UsageChannel?").isEmpty)
        #expect(found("Sources/KeyScribe/DictationController.swift", "    private weak var usage: UsageChannel?").isEmpty)
        #expect(found("Sources/KeyScribe/DictationController.swift", "    var usage: UsageChannel? // private let").count == 1)
        #expect(found(recorder, "usageChannel?.send(.agentDelivery(take: id, .sent))").count == 1)
        #expect(found(recorder, "channel.send(.commandResult(take: id, .done))").count == 1)
        #expect(found(recorder, "var channel: UsageChannel?").count == 2)
        #expect(found(SourceInvariants.usagePath, "    public let id: String\n    public let heard: String").count == 2)
        #expect(found("Sources/KeyScribeKit/UsageSettings.swift", "    public let historyFolder: String?") == [
            "Sources/KeyScribeKit/UsageSettings.swift:1:     public let historyFolder: String?",
        ])
        #expect(found("Sources/KeyScribeKit/UsageSpokenReply.swift", "    case voiceNamed(String)").count == 1)
        #expect(found("Sources/KeyScribe/Adapters/SpeechOutput.swift", "usage?.send(.spokenReply(reply))").count == 1)
        #expect(found("Sources/KeyScribeKit/UsageSettings.swift", "        origin = .builtIn(path)").count == 1)
        #expect(found("Sources/KeyScribe/AppDelegate.swift", "    public var usage: (any UsageSink)?").isEmpty)
        #expect(found("Sources/KeyScribe/DictationController.swift", "agent: .builtIn(name)").count == 1)
        #expect(found("Sources/KeyScribe/DictationController.swift", "agent: .custom").isEmpty)
        #expect(found("Sources/KeyScribe/Take/AgentTake.swift", "ConfigRef(AgentKind(id: name, displayName: name, connectorName: \"\"), among: kinds)").count == 1)
        #expect(found("Sources/KeyScribe/Take/AgentTake.swift", "ConfigRef(AgentKind.init(id: name, displayName: name, connectorName: \"\"), among: kinds)").count == 1)
    }

    @Test func aMatchInAFileOffTheAllowlistIsAViolation() {
        let rule = SourceRule(pattern: #"\bforbidden\("#, allowed: ["Sources/A.swift": 1], reason: "r")
        let found = rule.violations(in: ["Sources/A.swift": "forbidden()", "Sources/B.swift": "x = forbidden()"])
        #expect(found == ["Sources/B.swift:1: x = forbidden()"])
    }

    @Test func theVoiceToolsRenderWithTheFluidAudioTheAppPins() throws {
        func revisions(_ path: String) throws -> [String] {
            let text = try String(contentsOf: Self.repoRoot.appendingPathComponent(path), encoding: .utf8)
            let pattern = #/rsperko/FluidAudio\.git"[^}]*?revision"?\s*:\s*"([0-9a-f]{40})"/#
            return text.matches(of: pattern.dotMatchesNewlines()).map { String($0.output.1) }
        }
        let app = try revisions("Package.swift")
        #expect(app.count == 1)
        for tool in ["voice-replay", "voice-soak"] {
            #expect(try revisions("scripts/\(tool)/Package.swift") == app,
                    "scripts/\(tool) renders as the app does, so it pins the FluidAudio revision Package.swift pins.")
            #expect(try revisions("scripts/\(tool)/Package.resolved") == app)
        }
        let replay = try String(contentsOf: Self.repoRoot.appendingPathComponent("scripts/voice-replay/Sources/voice-replay/main.swift"), encoding: .utf8)
        #expect(replay.matches(of: #/let pinnedLibrary = "([0-9a-f]{40})"/#).map { String($0.output.1) } == app)
    }

    @Test func anAllowlistedFileMayNotExceedItsCount() {
        let rule = SourceRule(pattern: #"\bforbidden\("#, allowed: ["Sources/A.swift": 1], reason: "r")
        let found = rule.violations(in: ["Sources/A.swift": "forbidden()\nlet y = 1\nforbidden()"])
        #expect(found == ["Sources/A.swift:1: forbidden()", "Sources/A.swift:3: forbidden()"])
    }

    @Test func onlyAFileInsideOneIntegrationsToolFolderMayNameItsOwnToolAndNoOther() {
        #expect(SourceInvariants.integrationTool("Sources/KeyScribeKit/Integrations/Example/ExampleRoute.swift") == "Example")
        #expect(SourceInvariants.integrationTool("Sources/KeyScribe/Integrations/Example/Reader.swift") == "Example")
        #expect(SourceInvariants.integrationTool("Sources/KeyScribeKit/Integrations/Shared.swift") == nil)
        #expect(SourceInvariants.integrationTool("Sources/KeyScribeKit/TerminalRoutes/ExampleRoute.swift") == nil)
        let rule = SourceRule(pattern: #"(?i)herdr|tmux"#, allowed: [:], reason: "r", own: SourceInvariants.integrationTool)
        let found = rule.violations(in: [
            "Sources/KeyScribeKit/Integrations/Herdr/HerdrRoute.swift": "let name = \"herdr\"\nstruct HerdrRoute {}",
            "Sources/KeyScribeKit/Integrations/Herdr/HerdrPlaces.swift": "let inner = \"tmux\"",
            "Sources/KeyScribe/Adapters/HerdrPlaceReader.swift": "let name = \"herdr\"",
        ])
        #expect(found == [
            "Sources/KeyScribe/Adapters/HerdrPlaceReader.swift:1: let name = \"herdr\"",
            "Sources/KeyScribeKit/Integrations/Herdr/HerdrPlaces.swift:1: let inner = \"tmux\"",
        ])
    }

    @Test func commentLinesNeverCount() {
        let rule = SourceRule(pattern: #"\bforbidden\("#, allowed: [:], reason: "r")
        let found = rule.violations(in: ["Sources/A.swift": "    // never call forbidden() here\n/// forbidden() too"])
        #expect(found.isEmpty)
    }
}
