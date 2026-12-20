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

    init(id: String, title: String, summary: String) {
        self.id = id
        self.title = title
        self.summary = summary
    }

    public static let cloudTranscription = Feature(
        id: "cloud_transcription",
        title: "Cloud transcription",
        summary: "Adds a Cloud section to Speech Models: send each dictation's audio to a cloud speech model you choose, with a model on this Mac as the backup."
    )

    public static let retiredIds: Set<String> = [
        "streaming_transcription", "coding_agents", "voice_commands", "voice_command_sidebars", "consumption_driven_restore", "agents",
        "ask_about_selection"
    ]

    public static let allCases: [Feature] = [cloudTranscription]
}
