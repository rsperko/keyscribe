import Foundation

// Single source of truth for in-development feature flags. Each value is one opt-in toggle under
// Settings → Advanced → Experimental features, read at its gate via `settings.features.isEnabled(.someFlag)`.
//
// Add:      a `static let` with a unique snake_case id, listed in `allCases`; gate on isEnabled. The toggle
//           renders automatically.
// Roll out: delete the `static let` + its `allCases` entry, add its id to `retiredIds`, and make the gate
//           unconditional. A retired id in a user's settings.toml is dropped on next write; any other id this
//           build does not know is kept, since a newer version may own it.
//
// Strictly opt-in (unset = off, no per-flag default-on), so a half-built feature can never silently ship
// enabled. A struct with an empty catalog rather than an empty enum, so empty state doesn't read as
// unreachable code (and the UI section hides itself). `id` is the stable TOML key — snake_case, unique
// (FeaturesTests guards it), never renamed once shipped.
public struct Feature: CaseIterable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let summary: String
    private let namesAgents: Bool

    init(id: String, title: String, summary: String, namesAgents: Bool = false) {
        self.id = id
        self.title = title
        self.summary = summary
        self.namesAgents = namesAgents
    }

    public func summary(agents: [String]) -> String {
        guard namesAgents, !agents.isEmpty else { return summary }
        return "\(summary) Works with \(ListFormatter.localizedString(byJoining: agents))."
    }

    // Consumption-driven clipboard restore: instead of holding the dictation on the clipboard for a fixed
    // delay, publish it as a lazy pasteboard flavor and restore as soon as the target has actually read it.
    // Flagged until verified live: target-side paste latency (the read is fulfilled through this app's main
    // run loop, so the target's ⌘V waits on it), a clipboard manager that ignores the concealed marker (its
    // read is indistinguishable from the target's), and the 100 ms grace against a real Chromium paste.
    public static let consumptionDrivenRestore = Feature(
        id: "consumption_driven_restore",
        title: "Restore clipboard on paste",
        summary: "Put your clipboard back as soon as the app has taken the dictation, instead of after a fixed delay. Shortens the window where pressing ⌘V pastes the dictation again."
    )

    public static let agents = Feature(
        id: "agents",
        title: "Talk to agents",
        summary: "Send what you say to an agent conversation and hear when it finishes. Requires installing the agent connector.",
        namesAgents: true
    )

    public static let askAboutSelection = Feature(
        id: "ask_about_selection",
        title: "Ask about selected text",
        summary: "Adds an Ask About Selection mode template: select text, use its shortcut, and ask a question. The selected text and your question go to the mode\u{2019}s AI service, and the answer is shown and read aloud. Your text is not changed."
    )

    public static let cloudTranscription = Feature(
        id: "cloud_transcription",
        title: "Cloud transcription",
        summary: "Adds a Cloud section to Speech Models: send each dictation's audio to a cloud speech model you choose, with a model on this Mac as the backup."
    )

    public static let retiredIds: Set<String> = ["streaming_transcription", "coding_agents", "voice_commands", "voice_command_sidebars"]

    public static let allCases: [Feature] = [consumptionDrivenRestore, agents, askAboutSelection, cloudTranscription]
}
