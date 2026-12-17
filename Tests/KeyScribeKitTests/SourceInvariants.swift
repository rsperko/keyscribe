import Foundation

struct SourceRule: Sendable {
    let pattern: String
    let allowed: [String: Int]
    let reason: String
    var exempt: @Sendable (String) -> Bool = { _ in false }
    var own: @Sendable (String) -> String? = { _ in nil }

    func violations(in files: [String: String]) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern)
        return files.keys.sorted().filter { !exempt($0) }.flatMap { path -> [String] in
            let hits = files[path]!.components(separatedBy: "\n").enumerated().compactMap { index, line -> String? in
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { return nil }
                let checked = own(path).map { line.replacingOccurrences(of: $0, with: "", options: .caseInsensitive) } ?? line
                let range = NSRange(checked.startIndex..., in: checked)
                return regex.firstMatch(in: checked, range: range) == nil ? nil : "\(path):\(index + 1): \(line)"
            }
            return hits.count > allowed[path, default: 0] ? hits : []
        }
    }
}

enum SourceInvariants {
    static let noGPU = SourceRule(
        pattern: #"^(?!\s*case\s+\.\w+\s*:).*(?:\.cpuAndGPU\b|\.cpuAndGpu\b|\baneTailGpu\b|\bKokoroAneComputeUnits\.default\b|\bMLComputeUnits\.all\b|\bMLComputeUnits\s*=\s*\.all\b|(?:ComputeUnits|computeUnits|Compute)\s*[:=]\s*\.all\b|\bMLModelConfiguration\(\)|\bModelComputeOptions\((?![^)]*\bmelCompute:))"#,
        allowed: ["Sources/KeyScribe/VoiceSweep.swift": 1],
        reason: "Core ML must not run predictions on the GPU: an MPSGraph assertion can end the app. Name the compute "
            + "units at every Core ML load; a library default can include the GPU (docs/development/areas/stt-engines.md).",
        exempt: { !$0.hasPrefix("Sources/KeyScribe/") })

    static let rules = [
        noGPU,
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
            reason: "Only the composition root reads the real screen lock; a component's default is unlocked, so a test decides "
                + "the lock state and passes the same whether the screen is locked or not."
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
            pattern: #""(PI_CODING_AGENT_DIR|CLAUDE_CONFIG_DIR|CODEX_HOME)""#,
            allowed: [
                "Sources/KeyScribe/Integrations/Claude/ClaudeConnector.swift": 1,
                "Sources/KeyScribeKit/Integrations/Codex/CodexInstall.swift": 1,
                "Sources/KeyScribeKit/Integrations/Pi/PiAgent.swift": 1,
                "Sources/KeyScribeKit/Integrations/Omp/OmpAgent.swift": 1,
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
            ],
            reason: "Everything Ultimate needs, its conversation numbers included, lives in its own Integrations/Ultimate/ "
                + "folder; shared code speaks AgentHost, AgentHostLocation and AgentNativeAddress, so another host is another "
                + "adapter, never a branch (docs/development/areas/voice-commands.md). The composition root lists the hosts.",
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
            pattern: #"\bwriteResponse\(|AgentBridgeHTTP\.response\("#,
            allowed: [
                "Sources/KeyScribe/Adapters/AgentBridgeServer.swift": 5,
            ],
            reason: "The bridge answers with a status other than 200 only through turnAway or a refused hello, both of which "
                + "log the status and why; everything else goes through respond, which answers 200. A connector that fails "
                + "on a silent error answer leaves nothing to diagnose (docs/development/areas/voice-commands.md)."
        ),
        SourceRule(
            pattern: #"(?<![.\w])Pi(?![a-z])"#,
            allowed: [:],
            reason: "Everything Pi needs lives in its own Integrations/Pi/ folder; shared code never names an agent "
                + "(docs/development/areas/voice-commands.md).",
            own: SourceInvariants.integrationTool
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
                "Sources/KeyScribe/Integrations/Ultimate/UltimateHost.swift": 1,
                "Sources/KeyScribe/HUD/HUDPreview.swift": 1,
                "Sources/KeyScribeKit/Integrations/Claude/ClaudeRegistry.swift": 1,
                "Sources/KeyScribeKit/Integrations/Omp/OmpAgent.swift": 1,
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
