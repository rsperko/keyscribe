import Foundation

struct SourceRule: Sendable {
    let pattern: String
    let allowed: [String: Int]
    let reason: String
    var exempt: @Sendable (String) -> Bool = { _ in false }
    var own: @Sendable (String) -> String? = { _ in nil }
    var spansLines = false

    func violations(in files: [String: String]) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern)
        return files.keys.sorted().filter { !exempt($0) }.flatMap { path -> [String] in
            let lines = files[path]!.components(separatedBy: "\n")
            let owner = own(path)
            let checked = lines.map { line in
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { return "" }
                return owner.map { line.replacingOccurrences(of: $0, with: "", options: .caseInsensitive) } ?? line
            }
            let hits: [String]
            if spansLines {
                let source = checked.joined(separator: "\n")
                let range = NSRange(source.startIndex..., in: source)
                hits = regex.matches(in: source, range: range).compactMap { match in
                    guard let start = Range(match.range, in: source)?.lowerBound else { return nil }
                    let index = source[..<start].filter { $0 == "\n" }.count
                    return "\(path):\(index + 1): \(lines[index])"
                }
            } else {
                hits = checked.enumerated().compactMap { index, line in
                    guard !line.isEmpty else { return nil }
                    let range = NSRange(line.startIndex..., in: line)
                    return regex.firstMatch(in: line, range: range) == nil ? nil : "\(path):\(index + 1): \(lines[index])"
                }
            }
            return hits.count > allowed[path, default: 0] ? hits : []
        }
    }
}

enum SourceInvariants {
    static let gpuReason = "Core ML must not run predictions on the GPU: an MPSGraph assertion can end the app. Name the "
        + "compute units at every Core ML load; a library default can include the GPU (docs/development/areas/stt-engines.md)."

    static let gpuUnitNames = SourceRule(
        pattern: #"\.cpuAndGPU\b|\baneTailGpu\b|\bKokoroAneComputeUnits\.default\b"#,
        allowed: ["Sources/KeyScribe/VoiceSweep.swift": 1],
        reason: gpuReason,
        exempt: { !$0.hasPrefix("Sources/KeyScribe/") })

    static let allUnitsInComputeStatements = ComputeStatementRule(reason: gpuReason)

    static let explicitComputeCalls = ComputeCallRule(
        calls: [
            "KokoroAneManager(": ["computeUnits"],
            "AsrModels.downloadAndLoad(": ["configuration"],
            "AsrModels.load(": ["configuration"],
            "UnifiedAsrManager(": ["configuration"],
            "StreamingUnifiedAsrManager(": ["configuration"],
            "ModelComputeOptions(": ["melCompute", "audioEncoderCompute", "textDecoderCompute"],
            "MLModelConfiguration(": ["computeUnits"],
            "MLModelConfigurationUtils.defaultConfiguration(": ["computeUnits"],
            "CoherePipeline.loadModels(": ["encoderComputeUnits", "decoderComputeUnits", "alignmentComputeUnits"],
            "ModelHub.loadModels(": ["computeUnits"],
            "MLModel(": ["configuration"],
            "MLModel.load(": ["configuration"],
            "WhisperKitConfig(": ["computeOptions"],
            "WhisperKit(": ["computeOptions"],
        ],
        takesConfiguration: ["WhisperKit("],
        reason: gpuReason)

    static let takeErrorsLogPrivately = SourceRule(
        pattern: #"\\\(\s*(?:String\(\s*describing:\s*(?:error|err)\b[^,()]*\)|(?:error|err)\b[^,()]*)(?!\s*,\s*privacy:\s*\.private\s*\))(?:,[^()]*)?\)"#,
        allowed: [:],
        reason: "A take's error can carry what was said or what a service answered, and a public log line outlives the "
            + "take. Log LoggedError.kind(error) publicly and the error itself privately (AGENTS.md).",
        exempt: { !($0 == "Sources/KeyScribe/DictationController.swift" || $0.hasPrefix("Sources/KeyScribe/Take/")) })

    static let rules = [
        gpuUnitNames,
        takeErrorsLogPrivately,
        SourceRule(
            pattern: #"\bCloudSpeechUploader(?:\s*\.\s*init)?\s*\("#,
            allowed: ["Sources/KeyScribeMain/main.swift": 1],
            reason: "Only the upstream entry point constructs the cloud speech uploader.",
            spansLines: true),
        SourceRule(
            pattern: #"\.\s*transcribe\s*\(\s*wav\s*:"#,
            allowed: ["Sources/KeyScribe/Take/CloudTranscript.swift": 1, "Sources/KeyScribe/CloudTranscribeCommand.swift": 1],
            reason: "Only a policy-checked take or the development command can call the cloud speech uploader.",
            spansLines: true),
        SourceRule(
            pattern: #"\bCloudSpeechRequest\s*\.\s*body\s*\("#,
            allowed: ["Sources/KeyScribe/Adapters/CloudSpeechUploader.swift": 1],
            reason: "Only the cloud speech uploader assembles a body carrying the user's recording.",
            spansLines: true),
        SourceRule(
            pattern: #"multipart/form-data"#,
            allowed: ["Sources/KeyScribeKit/CloudSpeech.swift": 1],
            reason: "Cloud speech multipart encoding belongs to the request builder."),
        SourceRule(
            pattern: #"audio/transcriptions"#,
            allowed: ["Sources/KeyScribeKit/CloudSpeech.swift": 1],
            reason: "The OpenAI speech route belongs to the request builder."),
        SourceRule(
            pattern: #"/interactions"#,
            allowed: ["Sources/KeyScribeKit/CloudSpeech.swift": 1],
            reason: "The Gemini speech route belongs to the request builder."),
        SourceRule(
            pattern: #"\bTask\.detached\b"#,
            allowed: [:],
            reason: "The focus probe reads the app in front, which can be our own window; its off-main reads go through "
                + "AXApplication.read, which keeps a read of our own process on the main thread "
                + "(docs/development/areas/voice-commands.md).",
            exempt: { $0 != "Sources/KeyScribe/Adapters/ContextProbe.swift" }),
        SourceRule(
            pattern: #"\bAXUIElementCreate(Application|SystemWide)\(|\bAXUIElementCopyElementAtPosition\("#,
            allowed: ["Sources/KeyScribe/Adapters/AXApplication.swift": 2],
            reason: "An accessibility request to the app's own process is answered in this process, on the thread that "
                + "asked, and SwiftUI traps off the main thread. Every application element comes from AXApplication, which "
                + "refuses our own process off the main thread; the system-wide element and a lookup by screen position can "
                + "land in our own window, so neither is used (docs/development/areas/voice-commands.md)."),
        SourceRule(
            pattern: #"tapEnable\([^)]*enable:\s*false"#,
            allowed: [:],
            reason: "No event tap is ever turned off: macOS reports a disable the app makes itself as one by user input, and "
                + "a tap created on the thread that serves it needs no off/on pair to hold input until it is served "
                + "(docs/development/areas/hotkeys-and-permissions.md)."),
        SourceRule(
            pattern: #"\b(ReplacementsStage|FuzzyStage|NumbersStage|LiveEditsStage)\(|TokenizingStage\.(verbatim|clipboard|redaction)\("#,
            allowed: [
                "Sources/KeyScribeKit/TakeStages.swift": 9,
                "Sources/KeyScribeKit/ReplacementPreview.swift": 2,
            ],
            reason: "Every stage list is assembled by TakeStages, so the lists a take, a preview, and the "
                + "commands check run cannot drift apart; ReplacementPreview compares single rule sets, not a "
                + "pipeline (docs/development/design.md §4.2.1)."
        ),
        SourceRule(
            pattern: #"\bsetSystemDefaultInput\b"#,
            allowed: [
                "Sources/KeyScribe/Adapters/AudioInputDevices.swift": 1,
                "Sources/KeyScribe/Adapters/SystemAudioStateRestorer.swift": 1,
            ],
            reason: "Capture pins its device on its own unit and never changes the macOS default input; only the "
                + "legacy crash-recovery restorer may set it (docs/development/areas/audio-capture.md)."
        ),
        SourceRule(
            pattern: #"\bCGEvent\.tapCreate\("#,
            allowed: [
                "Sources/KeyScribe/Adapters/HotkeyMonitor.swift": 1,
                "Sources/KeyScribe/Adapters/MouseEventTap.swift": 1,
            ],
            reason: "Event taps are created only behind the Accessibility gate in HotkeyMonitor and MouseEventTap; "
                + "a tap created before the grant leaves a denied TCC record "
                + "(docs/development/areas/hotkeys-and-permissions.md)."
        ),
        SourceRule(
            pattern: #"\bSessionLockMonitor\.isSessionLocked\("#,
            allowed: [
                "Sources/KeyScribe/Adapters/SessionLockMonitor.swift": 1,
                "Sources/KeyScribe/AppDelegate.swift": 2,
            ],
            reason: "Only the composition root reads the real screen lock in production; components default to unlocked. "
                + "The only test code reading the real lock is the HUD focus check, which cancels the test if the session cannot take focus."
        ),
        SourceRule(
            pattern: #"\bhud\??\.render\("#,
            allowed: [
                "Sources/KeyScribe/Take/HUDChannel.swift": 1,
                "Sources/KeyScribe/AppDelegate.swift": 1,
            ],
            reason: "Every HUD draw goes through HUDChannel.present so a pending voice-command question "
                + "stays readable; AppDelegate's one draw is the HUD preview mode (AGENTS.md)."
        ),
        SourceRule(
            pattern: #""[^"]*\bKeyScribe\b[^"]*""#,
            allowed: [
                "Sources/KeyScribeKit/AppVariant.swift": 1,
                "Sources/KeyScribe/ConfigRepository.swift": 1,
            ],
            reason: "User-facing copy interpolates Branding.appName; the literal product name lives only in "
                + "AppVariant.production.displayName, or a downstream rebrand shows the wrong name (AGENTS.md)."
        ),
        SourceRule(
            pattern: #"(?<!self)\.(summary|facts|steps)\s*=[^=]|HistoryEntry\.(Fact|Step)\("#,
            allowed: [
                "Sources/KeyScribe/DictationController.swift": 2,
                "Sources/KeyScribe/Take/AgentOutput.swift": 2,
                "Sources/KeyScribeKit/AgentHistoryFacts.swift": 3,
                "Sources/KeyScribeKit/ClipboardLoss.swift": 1,
                "Sources/KeyScribeKit/LiveEditsStage.swift": 1,
            ],
            reason: "History shows summary, facts and steps without vetting them, so only reviewed writers fill them, with "
                + "fixed local strings and names: never an agent reply, a secret, or an environment value."
        ),
        SourceRule(
            pattern: #"(?i)herdr|tmux|zellij|ghostty|iterm|cmux|warp|wezterm|kitty"#,
            allowed: [
                "Sources/KeyScribe/AgentIntegrations.swift": 1,
                "Sources/KeyScribe/DevCLI.swift": 1,
                "Sources/KeyScribeKit/TerminalRoutes/AgentSurfaces.swift": 2,
            ],
            reason: "Everything one terminal or multiplexer needs, to focus a conversation or to read the names the user "
                + "gave its place, lives in that surface's own Integrations/<Tool>/ folder, which names no other surface; "
                + "shared code speaks Route, PlaceRoute, AgentPlace and AgentPlaceReading, so another surface is another "
                + "adapter, never a branch (docs/development/areas/voice-commands.md). The registries and the composition "
                + "root list the adapters.",
            own: SourceInvariants.integrationTool
        ),
        SourceRule(
            pattern: #"(?i)claude"#,
            allowed: [
                "Sources/KeyScribe/AppDelegate.swift": 1,
                "Sources/KeyScribe/AgentIntegrations.swift": 1,
                "Sources/KeyScribe/HUD/HUDPreview.swift": 1,
                "Sources/KeyScribeKit/AIServiceCatalog.swift": 1,
            ],
            reason: "Everything one agent needs lives in that agent's own Integrations/<Agent>/ folder; shared "
                + "code speaks AgentKind, AgentSession, AgentDiscovery and AgentConnector, so another agent is another "
                + "adapter, never a branch (docs/development/areas/voice-commands.md). The composition root lists the "
                + "agents and names the legacy agent for saved names, and the LLM catalog names a model provider.",
            own: SourceInvariants.integrationTool
        ),
        SourceRule(
            pattern: #""(PI_CODING_AGENT_DIR|CLAUDE_CONFIG_DIR|CODEX_HOME|COPILOT_HOME)""#,
            allowed: [
                "Sources/KeyScribe/Integrations/Claude/ClaudeConnector.swift": 1,
                "Sources/KeyScribeKit/Integrations/Codex/CodexInstall.swift": 1,
                "Sources/KeyScribeKit/Integrations/Pi/PiAgent.swift": 1,
                "Sources/KeyScribeKit/Integrations/Omp/OmpAgent.swift": 1,
                "Sources/KeyScribeKit/Integrations/Copilot/CopilotAgent.swift": 1,
                "Sources/KeyScribeKit/Integrations/Claude/ClaudeRegistry.swift": 1,
            ],
            reason: "An agent's setup folder comes from the conversation's own process, an enrolled setup, or a folder the "
                + "user chose; never from the app's own environment, which differs between a Finder and a terminal launch "
                + "(docs/development/areas/voice-commands.md). Each adapter names its variable once."
        ),
        SourceRule(
            pattern: #"environment\[setupVariable\]"#,
            allowed: [
                "Sources/KeyScribe/Integrations/Claude/ClaudeConnector.swift": 1,
                "Sources/KeyScribeKit/AgentProcesses.swift": 1,
            ],
            reason: "A setup variable is read only from a scanned process's environment and written only into the "
                + "environment of a command run for one chosen setup; the app's own environment never picks a setup."
        ),
        SourceRule(
            pattern: #"\bBB[A-Z]|"bb"|\bbb\."#,
            allowed: [
                "Sources/KeyScribe/AgentIntegrations.swift": 1,
            ],
            reason: "Everything an agent host needs lives in its own Integrations/<Host>/ folder; shared code speaks "
                + "AgentHost and AgentHostLocation, so another host is another adapter, never a branch "
                + "(docs/development/areas/voice-commands.md). The composition root lists the hosts.",
            own: SourceInvariants.integrationTool
        ),
        SourceRule(
            pattern: #"(?i)codex"#,
            allowed: [
                "Sources/KeyScribe/AgentIntegrations.swift": 1,
            ],
            reason: "Everything Codex needs lives in its own Integrations/Codex/ folder; shared code speaks AgentHost and "
                + "AgentHostLocation, so another host is another adapter, never a branch "
                + "(docs/development/areas/voice-commands.md). The composition root lists the hosts.",
            own: SourceInvariants.integrationTool
        ),
        SourceRule(
            pattern: #"(?i)\bultimate\b"#,
            allowed: [
                "Sources/KeyScribe/AgentIntegrations.swift": 1,
                "Sources/KeyScribe/Integrations/Roam/RoamConnector.swift": 2,
            ],
            reason: "Everything Ultimate needs, its conversation numbers included, lives in its own Integrations/Ultimate/ "
                + "folder; shared code speaks AgentHost, AgentHostLocation and AgentNativeAddress, so another host is another "
                + "adapter, never a branch (docs/development/areas/voice-commands.md). The composition root lists the hosts, and "
                + "Pi Roam's own words tell people that it covers Ultimate for Pi Roam.",
            own: SourceInvariants.integrationTool
        ),
        SourceRule(
            pattern: #"Int\([^()]*\.native\)"#,
            allowed: [:],
            reason: "A native conversation id is opaque outside its integration: only that integration's AgentNativeAddress "
                + "reads one from speech, and shared code compares ids as strings (docs/development/areas/voice-commands.md).",
            exempt: { $0.contains("/Integrations/") }
        ),
        SourceRule(
            pattern: #"(?i)opencode"#,
            allowed: ["Sources/KeyScribe/AgentIntegrations.swift": 1],
            reason: "OpenCode lives in its own Integrations/Opencode/ folder. The composition root lists the hosts.",
            own: SourceInvariants.integrationTool
        ),
        SourceRule(
            pattern: #"\bwriteResponse\(|AgentBridgeHTTP\.response\("#,
            allowed: [
                "Sources/KeyScribe/Adapters/AgentBridgeServer.swift": 5,
            ],
            reason: "The bridge answers with a status other than 200 only through turnAway or a refused hello, both of which "
                + "log the status and why; everything else goes through respond, which answers 200. A connector that fails "
                + "on a silent error answer leaves nothing to diagnose (docs/development/areas/voice-commands.md)."
        ),
        SourceRule(
            pattern: #"(?i)roam"#,
            allowed: [
                "Sources/KeyScribe/AgentIntegrations.swift": 1,
            ],
            reason: "Everything Pi Roam needs lives in its own Integrations/Roam/ folder; shared code speaks AgentHost and "
                + "AgentHostLocation, so another host is another adapter, never a branch "
                + "(docs/development/areas/voice-commands.md). The composition root lists the hosts.",
            own: SourceInvariants.integrationTool
        ),
        SourceRule(
            pattern: #"(?<![.\w])Pi(?![a-z])(?! Roam)"#,
            allowed: [
                "Sources/KeyScribe/Integrations/Roam/RoamConnector.swift": 2,
                "Sources/KeyScribeKit/Integrations/Roam/RoamAnswers.swift": 2,
            ],
            reason: "Everything Pi needs lives in its own Integrations/Pi/ folder; shared code never names an agent "
                + "(docs/development/areas/voice-commands.md). Pi Roam calls each installation a Pi, so its own folder does too.",
            exempt: { $0.contains("/Integrations/Pi/") }
        ),
        SourceRule(
            pattern: #"(?<![A-Za-z0-9_-])[Oo]mp(?![a-z])"#,
            allowed: [
                "Sources/KeyScribe/AgentIntegrations.swift": 1,
            ],
            reason: "Everything omp needs lives in its own Integrations/Omp/ folder; shared code never names an agent "
                + "(docs/development/areas/voice-commands.md). The composition root lists the agents.",
            own: SourceInvariants.integrationTool
        ),
        SourceRule(
            pattern: #"(?i)copilot"#,
            allowed: ["Sources/KeyScribe/AgentIntegrations.swift": 1],
            reason: "GitHub Copilot behavior belongs to its adapter; the composition root only registers it.",
            own: SourceInvariants.integrationTool
        ),
        SourceInvariants.controlStateOnlyPublishes,
        SourceRule(
            pattern: #"\bUsageSink\b"#,
            allowed: [SourceInvariants.usagePath: 2, "Sources/KeyScribe/AppDelegate.swift": 1],
            reason: "The app ships no usage collector: only the seam and its wiring name UsageSink, which a separate build "
                + "fills from its own entry file (docs/development/areas/build-and-release.md)."),
        SourceRule(
            pattern: #"\bUsageChannel\b"#,
            allowed: [
                SourceInvariants.usagePath: 2,
                "Sources/KeyScribe/AppDelegate.swift": 2,
                "Sources/KeyScribe/DictationController.swift": 2,
                "Sources/KeyScribe/Take/AgentOutput.swift": 2,
                "Sources/KeyScribe/Take/VoiceCommandOutput.swift": 2,
                "Sources/KeyScribe/Take/SpokenResultOutput.swift": 2,
                "Sources/KeyScribe/SpokenReplyDiagnostics.swift": 2,
            ],
            reason: "Only the composition root makes the usage channel and only the senders hold it; nothing on "
                + "the capture path sends an event (docs/development/areas/build-and-release.md)."),
        SourceRule(
            pattern: #"^(?=.*\bUsageChannel\b)(?!\s*(?:[@\w()]+\s+)*?private\s+(?:\w+\s+)*?(?:var|let)\b).*\b(var|let)\s+\w+\s*:\s*UsageChannel\b"#,
            allowed: [:],
            reason: "A sender keeps its usage channel private and receives it through attach(usage:), so no other file can "
                + "reach send() through it; a typed local trips this rule too, so let a local's type be inferred "
                + "(docs/development/areas/build-and-release.md)."),
        SourceRule(
            pattern: #"\bUsageEvent\b"#,
            allowed: [:],
            reason: "Only the usage seam names UsageEvent: a closure or stream of events outside it would let a component "
                + "that holds no channel send one (docs/development/areas/build-and-release.md).",
            exempt: { $0 == SourceInvariants.usagePath }),
        SourceRule(
            pattern: #"\.`?(take|agentDelivery|commandResult|settings|spokenReply|spokenReplyFollowUp|dropped)`?\s*\((?!\s*\))"#,
            allowed: [
                SourceInvariants.usagePath: 1,
                "Sources/KeyScribe/DictationController.swift": 1,
                "Sources/KeyScribe/Take/AgentOutput.swift": 1,
                "Sources/KeyScribe/Take/VoiceCommandOutput.swift": 1,
                "Sources/KeyScribe/AppDelegate.swift": 1,
                "Sources/KeyScribe/Take/SpokenResultOutput.swift": 1,
                "Sources/KeyScribe/SpokenReplyDiagnostics.swift": 1,
            ],
            reason: "Usage events are built in six places: a take's end, a late agent receipt, a command result after the "
                + "take (late or from a clicked choice), the settings snapshot after a change, a spoken reply's end, and a "
                + "spoken reply's follow-up; the channel builds the drop count. Every event names its case and carries a "
                + "payload. A method that shares a case's name and takes an argument, or a payload case of another enum, "
                + "trips this rule too; rename it or bind it differently (docs/development/areas/build-and-release.md)."),
        SourceRule(
            pattern: #"\bString\b"#,
            allowed: SourceInvariants.usageEventPaths,
            reason: "A usage event carries no text: its one string is a built-in ConfigRef, the id of a mode, engine, service, "
                + "model, agent kind, voice, or feature flag this build ships, so a transcript, an error message, a path, or a "
                + "name the user chose cannot ride along (docs/development/areas/build-and-release.md).",
            exempt: { SourceInvariants.usageEventPaths[$0] == nil }),
        SourceRule(
            pattern: #"\bAgentKind(\.init)?\("#,
            allowed: [
                "Sources/KeyScribe/Integrations/BB/BBHost.swift": 1,
                "Sources/KeyScribe/Integrations/Codex/CodexHost.swift": 1,
                "Sources/KeyScribe/Integrations/Opencode/OpencodeHost.swift": 1,
                "Sources/KeyScribe/Integrations/Roam/RoamHost.swift": 1,
                "Sources/KeyScribe/Integrations/Ultimate/UltimateHost.swift": 1,
                "Sources/KeyScribe/HUD/HUDPreview.swift": 1,
                "Sources/KeyScribeKit/Integrations/Claude/ClaudeRegistry.swift": 1,
                "Sources/KeyScribeKit/Integrations/Omp/OmpAgent.swift": 1,
                "Sources/KeyScribeKit/Integrations/Copilot/CopilotAgent.swift": 1,
                "Sources/KeyScribeKit/Integrations/Pi/PiAgent.swift": 1,
            ],
            reason: "Agent kinds are fixed values an integration declares once, so a usage event can report one as built in "
                + "only when the build registered it; a kind made from a string a connector reported would pass that check "
                + "(docs/development/areas/build-and-release.md)."),
        SourceRule(
            pattern: #"\.builtIn\("#,
            allowed: [SourceInvariants.usagePath: 7],
            reason: "Only ConfigRef's own initializers decide that a reference is built in, from this build's catalogs; a "
                + "caller that writes .builtIn(...) itself could hand out a name the user chose "
                + "(docs/development/areas/build-and-release.md)."),
        SourceRule(
            pattern: #"\bControlStateServer\("#,
            allowed: ["Sources/KeyScribe/AppDelegate.swift": 1],
            reason: "The control-state socket has one owner, the app delegate, which feeds it the recording state; a second "
                + "server or a caller elsewhere would be a new path into it (docs/control_state_socket.md)."
        ),
    ]

    static let controlStateServerPath = "Sources/KeyScribe/Adapters/ControlStateServer.swift"
    static let usagePath = "Sources/KeyScribeKit/Usage.swift"
    static let usageEventPaths = [
        usagePath: 1,
        "Sources/KeyScribeKit/UsageSettings.swift": 0,
        "Sources/KeyScribeKit/UsageSpokenReply.swift": 0,
    ]

    static let controlStateOnlyPublishes = SourceRule(
        pattern: #"DictationController|AppDelegate|\bcontroller\b|handleStart|handleCommit|beginCapture|TakeRecorder|"#
            + #"onRecordingChanged|NSApp\b|Hotkey|\bread\(|\breadv\(|\brecvmsg\(|\brecvfrom\(|\brecv\(|FileHandle\(fileDescriptor|DispatchIO"#,
        allowed: [:],
        reason: "The control-state socket only publishes: it never reads what a client sends and cannot reach anything that "
            + "starts or stops a dictation. A command path needs a setting and a client check first (docs/control_state_socket.md).",
        exempt: { $0 != SourceInvariants.controlStateServerPath })

    @Sendable static func integrationTool(_ path: String) -> String? {
        let parts = path.split(separator: "/")
        guard let folder = parts.firstIndex(of: "Integrations"), parts.count == folder + 3 else { return nil }
        return String(parts[folder + 1])
    }

    static func swiftFiles(under root: URL, in directory: String, extensions: Set<String> = ["swift"]) throws -> [String: String] {
        let base = root.appendingPathComponent(directory).resolvingSymlinksInPath()
        let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)
        var files: [String: String] = [:]
        while let url = enumerator?.nextObject() as? URL {
            guard extensions.contains(url.pathExtension) else { continue }
            let relative = String(url.resolvingSymlinksInPath().path.dropFirst(base.path.count + 1))
            files["\(directory)/\(relative)"] = try String(contentsOf: url, encoding: .utf8)
        }
        return files
    }
}

enum SourceText {
    static func codeLines(_ text: String) -> [String] {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces).hasPrefix("//") ? "" : $0 }
    }

    static func statements(_ text: String) -> [(line: Int, text: String)] {
        let lines = codeLines(text)
        let continuesAfter = ["(", "[", ",", "?", ":", "=", "&&", "||"]
        let continuesBefore = [".", "?", ":", ")", "]"]
        var result: [(line: Int, text: String)] = []
        var start = 0
        var current = ""
        var depth = 0
        for (index, line) in lines.enumerated() {
            if current.isEmpty { start = index }
            current += (current.isEmpty ? "" : " ") + line
            depth += line.filter { $0 == "(" || $0 == "[" }.count - line.filter { $0 == ")" || $0 == "]" }.count
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let label = (trimmed.hasPrefix("case ") || trimmed.hasPrefix("default")) && trimmed.hasSuffix(":")
            let next = index + 1 < lines.count ? lines[index + 1].trimmingCharacters(in: .whitespaces) : ""
            let joins = depth > 0 || (!label && continuesAfter.contains { trimmed.hasSuffix($0) })
                || continuesBefore.contains { next.hasPrefix($0) }
            if !joins || index == lines.count - 1 {
                result.append((start + 1, current))
                current = ""
                depth = 0
            }
        }
        return result
    }

    static func computeUnitsBodies(_ text: String) -> [(line: Int, text: String)] {
        let code = codeLines(text).joined(separator: "\n")
        let declaration = try! NSRegularExpression(pattern: #"(?:->|:)\s*MLComputeUnits\s*\{"#)
        return declaration.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap { match in
            guard let range = Range(match.range, in: code) else { return nil }
            var depth = 1
            var end = range.upperBound
            while end < code.endIndex, depth > 0 {
                if code[end] == "{" { depth += 1 } else if code[end] == "}" { depth -= 1 }
                end = code.index(after: end)
            }
            let line = code[..<range.lowerBound].filter { $0 == "\n" }.count + 1
            return (line, String(code[range.lowerBound..<end]))
        }
    }

    static func calls(of call: String, in text: String) -> [(line: Int, arguments: String)] {
        let code = codeLines(text).joined(separator: "\n")
        var result: [(line: Int, arguments: String)] = []
        var searchStart = code.startIndex
        while let range = code.range(of: call, range: searchStart..<code.endIndex) {
            searchStart = range.upperBound
            if range.lowerBound > code.startIndex {
                let before = code[code.index(before: range.lowerBound)]
                if before.isLetter || before.isNumber || before == "_" { continue }
            }
            var depth = 1
            var end = range.upperBound
            while end < code.endIndex, depth > 0 {
                if code[end] == "(" { depth += 1 } else if code[end] == ")" { depth -= 1 }
                end = code.index(after: end)
            }
            let line = code[..<range.lowerBound].filter { $0 == "\n" }.count + 1
            result.append((line, String(code[range.upperBound..<end])))
        }
        return result
    }
}

struct ComputeStatementRule: Sendable {
    let reason: String

    func violations(in files: [String: String]) -> [String] {
        let compute = try! NSRegularExpression(pattern: #"(?i)compute"#)
        let all = try! NSRegularExpression(pattern: #"(?<![\w)\]])\.all\b|\bMLComputeUnits\.all\b"#)
        func has(_ regex: NSRegularExpression, _ text: String) -> Bool {
            regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        return files.keys.sorted().filter { $0.hasPrefix("Sources/KeyScribe/") }.flatMap { path in
            var found: [Int: String] = [:]
            for statement in SourceText.statements(files[path]!) where has(compute, statement.text) && has(all, statement.text) {
                found[statement.line] = statement.text.trimmingCharacters(in: .whitespaces)
            }
            for body in SourceText.computeUnitsBodies(files[path]!) where has(all, body.text) {
                found[body.line] = found[body.line] ?? body.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return found.keys.sorted().map { "\(path):\($0): \(found[$0]!)" }
        }
    }
}

struct ComputeCallRule: Sendable {
    let calls: [String: [String]]
    var takesConfiguration: Set<String> = []
    let reason: String

    func violations(in files: [String: String]) -> [String] {
        files.keys.sorted().filter { $0.hasPrefix("Sources/KeyScribe/") }.flatMap { path in
            calls.keys.sorted().flatMap { call in
                SourceText.calls(of: call, in: files[path]!).compactMap { found -> String? in
                    if takesConfiguration.contains(call),
                       String(found.arguments.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                        .range(of: #"^[A-Za-z_][\w.]*$"#, options: .regularExpression) != nil { return nil }
                    let missing = calls[call]!.filter { label in
                        found.arguments.range(of: #"\b\#(label)\s*:"#, options: .regularExpression) == nil
                    }
                    return missing.isEmpty ? nil : "\(path):\(found.line): \(call) without \(missing.joined(separator: ", "))"
                }
            }
        }
    }
}
