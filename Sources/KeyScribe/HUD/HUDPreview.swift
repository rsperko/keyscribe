import AppKit
import KeyScribeKit

enum HUDPreview {
    @MainActor static func escapeRegistrar(from arguments: [String]) -> any ChordRegistering {
        if arguments.contains("--hud-escape-unavailable"), state(from: arguments) != nil {
            return UnavailableEscape()
        }
        return CarbonHotKeys()
    }

    static func hint(from arguments: [String]) -> HUDHint? {
        guard state(from: arguments) != nil,
              let index = arguments.firstIndex(of: "--hud-hint"), index + 1 < arguments.count else { return nil }
        return .detail(arguments[index + 1])
    }

    @MainActor private final class UnavailableEscape: ChordRegistering {
        func update(_ registrations: [CarbonHotKeys.Registration]) -> Bool { false }
    }

    static let names = [
        "ready", "recording", "recording-latched", "loading-model", "transcribing", "cloud-recording", "cloud-recording-too-long", "cloud-sending", "cloud-transcribing",
        "cloud-password-field", "cloud-not-sent", "cloud-may-have-been-received", "cloud-cancelled", "waiting-front", "waiting-check", "waiting-check-stalled",
        "rewriting", "rewriting-three-badges", "redacted-rewrite", "rewriting-with-local-transcript",
        "inserted", "copied", "copied-long-reason", "no-speech", "nothing-heard", "failed", "rewrite-fallback",
        "rewrite-fallback-reasoning", "rewrite-fallback-copied", "rewrite-fallback-copied-accessibility", "rewrite-skipped",
        "reasoning-notice", "clipboard-not-kept",
        "microphone-error", "command-not-recognized", "command-not-recognized-long", "accessibility-error",
        "recording-countdown", "stopped-at-limit", "stopped-at-limit-local", "choice", "choice-five",
        "choice-listening", "choice-retry", "choice-heard", "choice-heard-long", "recording-agents", "recording-agents-long",
        "recording-agents-long-name", "choice-paths", "choice-long-titles", "recording-agents-unfocused", "recording-agents-mixed", "agent-sending", "agent-sent",
        "help-agent", "help-agent-unfocused", "help-dictation", "help-voice", "help-short", "help-long-phrase",
    ]

    static let cloudHost = "speech.example.com"

    static let reasoningLimitReason = ProviderTransportError.limitBeforeAnswer(reasoningEvidence: true).rewriteFailureReason

    static let choicePrompt = VoiceCommandChoicePrompt(
        id: 1, title: "Which one?",
        rows: [
            VoiceCommandChoiceRow(number: 1, name: "Personal Mail", detail: "Safari \u{00B7} mail.example.net", identity: "place:personal mail"),
            VoiceCommandChoiceRow(number: 2, name: "Work Mail", detail: "Google Chrome \u{00B7} inbox.example.org", identity: "place:work mail"),
        ],
        note: nil, shortcut: try? KeyDescriptor(parsing: "right_option"))

    static let fiveChoicePrompt = VoiceCommandChoicePrompt(
        id: 2, title: "Which one?",
        rows: (1...5).map {
            VoiceCommandChoiceRow(
                number: $0, name: $0 == 3 ? "Quarterly Planning Notes for the Platform Infrastructure Team" : "Notes \($0)",
                detail: $0 == 4 ? "com.example.notes.enterprise.preview" : "App", identity: "app:\($0)")
        },
        note: nil, shortcut: choicePrompt.shortcut)

    static func state(from arguments: [String], allowsDevelopmentTools: Bool = KeyScribePaths.allowsDevelopmentTools) -> HUDState? {
        guard allowsDevelopmentTools,
              let index = arguments.firstIndex(of: "--hud-preview"), index + 1 < arguments.count else {
            return nil
        }
        return state(named: arguments[index + 1])
    }

    struct Speaking {
        let name: String
        let summary: String
        let expanded: Bool
        var screenHeight: Double?
    }

    static func speaking(from arguments: [String], allowsDevelopmentTools: Bool = KeyScribePaths.allowsDevelopmentTools) -> Speaking? {
        guard allowsDevelopmentTools,
              let index = arguments.firstIndex(of: "--speaking-preview"), index + 1 < arguments.count else {
            return nil
        }
        let expanded = arguments.contains("--speaking-expanded")
        let longest = "The suite failed in two places: the parser rejects empty tables and one migration test timed out. It is waiting on you to choose whether to skip that test or raise its limit before the next release goes out today."
        switch arguments[index + 1] {
        case "short": return Speaking(name: "keyscribe blue", summary: "Done. The tests pass.", expanded: expanded)
        case "long": return Speaking(name: "keyscribe blue", summary: longest, expanded: expanded)
        case "overflow":
            return Speaking(
                name: "keyscribe blue", summary: String(repeating: "A long sentence that keeps going. ", count: 12),
                expanded: expanded, screenHeight: 120)
        case "long-name":
            return Speaking(name: "platform infrastructure migration review green", summary: longest, expanded: expanded)
        default: return nil
        }
    }

    static func appearance(
        from arguments: [String], allowsDevelopmentTools: Bool = KeyScribePaths.allowsDevelopmentTools
    ) -> HUDAppearance? {
        guard allowsDevelopmentTools,
              let index = arguments.firstIndex(of: "--hud-appearance"), index + 1 < arguments.count else {
            return nil
        }
        return HUDAppearance(rawValue: arguments[index + 1])
    }

    static func anchor(from arguments: [String], allowsDevelopmentTools: Bool = KeyScribePaths.allowsDevelopmentTools) -> HUDAnchor? {
        guard allowsDevelopmentTools,
              let index = arguments.firstIndex(of: "--hud-anchor"), index + 1 < arguments.count else {
            return nil
        }
        return HUDAnchor(rawValue: arguments[index + 1])
    }

    static let pathChoicePrompt = VoiceCommandChoicePrompt(
        id: 3, title: "Which one?",
        rows: [
            VoiceCommandChoiceRow(number: 1, name: "Notes", detail: "~/Documents/Projects/Quarterly planning", identity: "file:1"),
            VoiceCommandChoiceRow(number: 2, name: "Notes", detail: "~/Documents/Archive/2025/Quarterly planning", identity: "file:2"),
        ],
        note: nil, shortcut: choicePrompt.shortcut)

    static let longTitleChoicePrompt = VoiceCommandChoicePrompt(
        id: 4, title: "Which one?",
        rows: [
            VoiceCommandChoiceRow(
                number: 1, name: "Quarterly Planning \u{2014} Platform Infrastructure Team \u{2014} Draft", detail: "Pages", identity: "window:1"),
            VoiceCommandChoiceRow(
                number: 2, name: "Quarterly Planning \u{2014} Platform Reliability Team \u{2014} Draft", detail: "Pages", identity: "window:2"),
        ],
        note: nil, shortcut: choicePrompt.shortcut)

    static func state(named name: String) -> HUDState? {
        switch name {
        case "ready":
            .ready(mode: "Edit Selection")
        case "recording":
            .recording(mode: "Plain Dictation", level: 0.7, latchedTrigger: nil)
        case "recording-latched":
            .recording(mode: "Plain Dictation", level: 0.7, latchedTrigger: "Right-⌥")
        case "recording-countdown":
            .recording(mode: "Plain Dictation", level: 0.7, latchedTrigger: nil,
                       countdown: RecordingCountdown(secondsLeft: 18, totalSeconds: 30))
        case "loading-model":
            .loadingModel(mode: "Email")
        case "transcribing":
            .transcribing(mode: "Markdown")
        case "cloud-recording":
            .recording(mode: "Plain Dictation", level: 0.7, latchedTrigger: nil,
                       speechBadge: DataBoundary.speechRecordingLabel(host: cloudHost))
        case "cloud-recording-too-long":
            .recording(mode: "Plain Dictation", level: 0.7, latchedTrigger: nil, speechBadge: DataBoundary.speechTooLongLabel)
        case "cloud-sending":
            .cloudTranscribing(mode: "Plain Dictation", status: DataBoundary.speechSendingLabel(host: cloudHost))
        case "cloud-transcribing":
            .cloudTranscribing(mode: "Plain Dictation", status: DataBoundary.speechTranscribingLabel(service: "Speech Service"),
                               offerBackup: true)
        case "cloud-password-field":
            .transcribing(mode: "Plain Dictation", note: DataBoundary.speechPasswordFieldLabel)
        case "cloud-not-sent":
            .complete(outcome: .inserted, mode: "Plain Dictation", notice: DataBoundary.speechFallbackNote(
                SpeechAudio(fate: .notSent, reason: DataBoundary.speechRefusalReason(.offline, service: "Speech Service"),
                            service: "Speech Service", model: "speech-model", textSource: .backup)))
        case "cloud-may-have-been-received":
            .complete(outcome: .inserted, mode: "Plain Dictation", notice: DataBoundary.speechFallbackNote(
                SpeechAudio(fate: .mayHaveBeenReceived, host: cloudHost, seconds: 4, reason: DataBoundary.speechTimedOutReason,
                            service: "Speech Service", model: "speech-model", textSource: .backup)))
        case "cloud-cancelled":
            .advisory(message: DataBoundary.speechCancelReceipt(
                SpeechAudio(fate: .mayHaveBeenReceived, host: cloudHost, seconds: 4,
                            service: "Speech Service", model: "speech-model", textSource: .none)) ?? "")
        case "waiting-front":
            .waitingForFront(mode: "Agent", host: "Example Agents")
        case "waiting-check":
            .waitingForCheck(mode: "Plain Dictation", stalled: false)
        case "waiting-check-stalled":
            .waitingForCheck(mode: "Plain Dictation", stalled: true)
        case "rewriting":
            .rewriting(
                connection: "Example Service", mode: "Cleanup", redacted: false,
                contextCategories: ["app", "preceding text"], offerLocalTranscript: false)
        case "rewriting-three-badges":
            .rewriting(
                connection: "Example Service", mode: "Cleanup", redacted: true,
                contextCategories: ["app", "preceding text"], offerLocalTranscript: false)
        case "redacted-rewrite":
            .rewriting(
                connection: "Example Service", mode: "Private Note", redacted: true,
                contextCategories: [], offerLocalTranscript: false)
        case "rewriting-with-local-transcript":
            .rewriting(
                connection: "Example Service", mode: "Cleanup", redacted: false,
                contextCategories: ["app"], offerLocalTranscript: true)
        case "inserted":
            .complete(outcome: .inserted, mode: "Plain Dictation")
        case "copied":
            .complete(outcome: .copied(.focusChanged), mode: "Edit Selection")
        case "copied-long-reason":
            .complete(outcome: .copied(.secureField), mode: "Plain Dictation")
        case "no-speech":
            .complete(outcome: .noSpeech, mode: "Plain Dictation")
        case "nothing-heard":
            .error(message: "Nothing heard — check your microphone", action: .openMicrophoneSettings)
        case "failed":
            .complete(outcome: .failed, mode: "Plain Dictation")
        case "rewrite-fallback":
            .localFallback(outcome: .inserted, mode: "Cleanup")
        case "rewrite-fallback-reasoning":
            .localFallback(outcome: .inserted, mode: "Cleanup", reason: reasoningLimitReason, connectionId: "preview-service")
        case "rewrite-fallback-copied":
            .localFallback(outcome: .copied(.focusChanged), mode: "Cleanup", reason: reasoningLimitReason, connectionId: "preview-service")
        case "rewrite-fallback-copied-accessibility":
            .localFallback(outcome: .copied(.accessibilityDenied), mode: "Cleanup", reason: reasoningLimitReason, connectionId: "preview-service")
        case "rewrite-skipped":
            .rewriteSkipped(outcome: .inserted, mode: "Cleanup", seconds: 17.5)
        case "reasoning-notice":
            .complete(
                outcome: .inserted, mode: "Cleanup",
                notice: ReasoningOutcome(kind: .notSettable).titledNotice(service: "Example Service", model: "example-model"))
        case "clipboard-not-kept":
            .complete(outcome: .inserted, mode: "Cleanup", notice: ClipboardLoss.textOnly.message)
        case "microphone-error":
            .error(message: "Nothing heard — check your microphone", action: .openMicrophoneSettings)
        case "command-not-recognized":
            .error(message: "Command not recognized", action: nil, heard: HeardExcerpt(heard: "stitch to Mail"))
        case "command-not-recognized-long":
            .error(message: "Command not recognized", action: nil, heard: HeardExcerpt(heard: longHeard))
        case "accessibility-error":
            .error(message: "Accessibility is off", action: .openAccessibilitySettings)
        case "stopped-at-limit":
            .stoppedAtLimit(outcome: .inserted, limit: "5-minute", rewriteSkipped: true)
        case "stopped-at-limit-local":
            .stoppedAtLimit(outcome: .inserted, limit: "5-minute", rewriteSkipped: false)
        case "choice":
            .choice(choicePrompt, status: .waiting(note: nil))
        case "choice-five":
            .choice(fiveChoicePrompt, status: .waiting(note: nil))
        case "choice-listening":
            .choice(choicePrompt, status: .listening(latchedTrigger: nil), level: 0.6)
        case "choice-retry":
            .choice(choicePrompt, status: .waiting(note: "Choose 1\u{2013}2, say \u{201C}cancel\u{201D}, or give a new command."))
        case "choice-heard":
            .choice(choicePrompt, status: .waiting(note: nil, heard: HeardExcerpt(heard: "tube")))
        case "choice-heard-long":
            .choice(choicePrompt, status: .waiting(note: nil, heard: HeardExcerpt(heard: longHeard)))
        case "recording-agents":
            .recording(mode: "Agent", level: 0.7, latchedTrigger: nil, agents: AgentRoster(
                frozen: agentConversations, live: agentConversations, focused: "b", apps: agentApps))
        case "recording-agents-long":
            .recording(mode: "Agent", level: 0.7, latchedTrigger: nil, agents: AgentRoster(
                frozen: longAgentConversations, live: longAgentConversations, focused: "web",
                apps: Dictionary(uniqueKeysWithValues: longAgentConversations.map { ($0.id, "com.apple.Terminal") })))
        case "recording-agents-long-name":
            .recording(mode: "Agent", level: 0.7, latchedTrigger: nil, agents: AgentRoster(
                frozen: longNameConversations, live: longNameConversations, focused: "long"))
        case "choice-long-titles":
            .choice(longTitleChoicePrompt, status: .waiting(note: nil))
        case "help-long-phrase":
            .help(SpokenHelp(title: "Voice Commands", groups: [.init(heading: SpokenHelp.Heading.saved, rows: [
                SpokenHelp.Row(said: "open the quarterly planning document for the platform infrastructure team", effect: "Opens it in Pages"),
                SpokenHelp.Row(said: "deploy", effect: "Runs Deploy"),
            ])]))
        case "choice-paths":
            .choice(pathChoicePrompt, status: .waiting(note: nil))
        case "recording-agents-unfocused":
            .recording(mode: "Agent", level: 0.7, latchedTrigger: nil, agents: AgentRoster(
                frozen: agentConversations, live: agentConversations, focused: nil))
        case "recording-agents-mixed":
            .recording(mode: "Agent", level: 0.7, latchedTrigger: nil, agents: AgentRoster(
                frozen: mixedAgentConversations, live: mixedAgentConversations, focused: mixedAgentKinds.first?.id,
                agentNames: Dictionary(uniqueKeysWithValues: mixedAgentKinds.map { ($0.id, $0.displayName) }),
                agentSymbols: Dictionary(uniqueKeysWithValues: mixedAgentKinds.compactMap { kind in kind.symbol.map { (kind.id, $0) } })))
        case "agent-sending":
            .transcribing(mode: "backend", status: "Sending\u{2026}")
        case "agent-sent":
            .commandDone(summary: "backend", detail: "Sent")
        case "help-agent":
            .help(SpokenHelp.agent(
                title: "Agent", focused: "backend", example: nil, readsReplies: true, canRepeat: false,
                stages: TakeStages.text(liveEdits: true, rules: [
                    ReplacementRule(heard: "slash resume", replace: "/resume", isRegex: false, wholeDictation: true),
                ], numbers: false, dictionary: [])))
        case "help-agent-unfocused":
            .help(SpokenHelp.agent(
                title: "Agent", focused: nil, example: "backend", readsReplies: false, canRepeat: false, stages: []))
        case "help-voice":
            .help(SpokenHelp.voiceCommands(
                title: "Voice Commands", apps: ["Safari", "Notes"], browser: "Safari",
                places: [
                    VoiceCommandPlace(name: "Reading list", target: .url("https://example.com/list")),
                    VoiceCommandPlace(name: "Browser", target: .tabSearch),
                ],
                scripts: [VoiceCommandScript(name: "New note", run: ["/bin/note", "{text}"])],
                findsInApps: true, readsReplies: true, canRepeat: true,
                stages: TakeStages.text(liveEdits: false, rules: [
                    ReplacementRule(heard: "slash resume", replace: "/resume", isRegex: false, wholeDictation: true),
                ], numbers: false, dictionary: [])))
        case "help-dictation":
            .help(SpokenHelp.dictation(
                title: "Email",
                stages: TakeStages.text(liveEdits: true, rules: ModeStore.starterModes().first { $0.id == "email" }.map { mode in
                    mode.replacements.rules.map { ReplacementRule(heard: $0.heard, replace: $0.replace, isRegex: $0.regex) }
                } ?? [], numbers: false, dictionary: []),
                current: "email", eligible: ModeStore.starterModes().map { mode in
                    var mode = mode
                    mode.enabled = true
                    return mode
                }))
        case "help-short":
            .help(SpokenHelp.voiceCommands(title: "Voice Commands", apps: [], places: [], scripts: [], stages: []))
        default:
            nil
        }
    }

    private static let sampleAgent = "sample-agent"

    static let agentApps = ["a": "com.apple.Terminal", "b": "com.apple.Terminal", "c": "com.apple.Safari", "d": "com.apple.Terminal"]

    static let agentConversations = [
        AgentConversation(id: "a", agent: sampleAgent, pid: 1, cwd: "/src/api", handle: "api", state: .working, connectorLive: true),
        AgentConversation(id: "b", agent: sampleAgent, pid: 2, cwd: "/src/api", handle: "api blue", state: .idle, connectorLive: true),
        AgentConversation(id: "c", agent: sampleAgent, pid: 3, cwd: "/src/web", handle: "frontend", state: .waitingApproval, connectorLive: true),
        AgentConversation(id: "d", agent: sampleAgent, pid: 4, cwd: "/src/docs", handle: "docs", state: .idle, connectorLive: false),
    ]

    static let longNameConversations = [
        AgentConversation(
            id: "long", agent: sampleAgent, pid: 1, cwd: "/src/platform",
            handle: "platform infrastructure migration review green", state: .working, connectorLive: true),
    ] + agentConversations

    static let mixedAgentKinds: [AgentKind] = {
        let integrations = AgentIntegrations.builtIn
        return integrations.agents.map(\.kind) + integrations.hosts.map(\.kind)
            + [AgentKind(id: "sample-d", displayName: "Sample D", connectorName: "")]
    }()

    static let mixedAgentConversations = {
        let folders = ["api", "web", "docs", "tests"]
        let handles = ["keyscribe", "reviews", "docs", "tests", "backend", "frontend", "worker", "release"]
        return mixedAgentKinds.enumerated().map { index, kind in
            AgentConversation(
                id: kind.id, agent: kind.id, pid: index + 1, cwd: "/src/\(folders[index % folders.count])", handle: handles[index % handles.count],
                state: index == 1 ? .working : .idle, connectorLive: true)
        }
    }()

    static let longAgentConversations = [
        "api", "api blue", "backend", "backend blue", "build", "docs", "frontend", "frontend blue", "tests", "web", "web blue", "worker",
    ].map { name in
        AgentConversation(
            id: name, agent: sampleAgent, pid: 1, cwd: "/src/project", handle: name,
            state: name == "web" ? .working : .idle, connectorLive: true,
            title: "Check the database migration and verify recovery after a failed deployment")
    }

    static let longHeard = "switch over to the window where I was writing the quarterly budget review notes for the "
        + "planning meeting with everyone on Thursday afternoon"
}
