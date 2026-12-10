import Foundation

// One local-history record (design.md §4.7): raw transcription, mode, the exact LLM prompt (carrying the
// ⟦SN:…⟧ tokens, never their originals), the final inserted text, and data-boundary metadata. Audio and the
// redaction map are NEVER stored. The transcription/result still contain real values, so the privacy lever
// is per-mode `exclude_from_history`.
public struct HistoryEntry: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case inserted
        case copied
        case localFallback = "local_fallback"
        case failed
        case command
        case commandFailed = "command_failed"
        case commandStarted = "command_started"
        case commandNeedsChoice = "command_needs_choice"
        case commandCancelled = "command_cancelled"
        case rewrittenLater = "rewritten_later"
        case answered
        case cancelled

        public var isCommand: Bool {
            switch self {
            case .command, .commandFailed, .commandStarted, .commandNeedsChoice, .commandCancelled: true
            case .inserted, .copied, .localFallback, .failed, .rewrittenLater, .answered, .cancelled: false
            }
        }
    }

    public struct Fact: Codable, Equatable, Sendable {
        public var label: String
        public var value: String
        public init(label: String, value: String) {
            self.label = label
            self.value = value
        }
    }

    // A line an agent's spoken reply read aloud, exactly as it was heard, kept apart from `heard` and
    // `result` so nothing that learns from the user's own speech ever reads an agent's words.
    public struct SpokenReply: Codable, Equatable, Sendable {
        public var at: Date
        public var conversation: String
        public var text: String
        public var connection: String?
        public var voice: String?
        public var reason: String?
        public var returned: String?
        public var failure: String?
        public var check: SpokenReplyCheck.Result?
        public var kept: Bool?
        public var rendering: Rendering?
        public var answers: String?

        public static func answers(_ cause: SpokenResult.Cause?) -> String? {
            switch cause {
            case .request: "request"
            case .sender(let sender): sender.rawValue
            case nil: nil
            }
        }

        public var answersLabel: String? {
            if answers == "request" { return "This dictation" }
            return switch answers.flatMap(AgentTurnInput.Sender.init(rawValue:)) {
            case .agent: "Another agent"
            case .task: "A background task"
            case .schedule: "A scheduled prompt"
            case .other: "A message from someone else"
            case nil: nil
            }
        }

        public struct Rendering: Codable, Equatable, Sendable {
            public var voice: String
            public var sentences: [String]
            public var pausesAfter: [Double]?

            enum CodingKeys: String, CodingKey {
                case voice, sentences
                case pausesAfter = "pauses_after"
            }

            public init(voice: String, sentences: [String], pausesAfter: [Double] = []) {
                self.voice = voice
                self.sentences = sentences
                self.pausesAfter = pausesAfter.contains { $0 > 0 } ? pausesAfter : nil
            }
        }

        public init(
            at: Date, conversation: String, text: String, connection: String? = nil, voice: String? = nil, reason: String? = nil,
            returned: String? = nil, failure: String? = nil
        ) {
            self.at = at
            self.conversation = conversation
            self.text = text
            self.connection = connection
            self.voice = voice
            self.reason = reason
            self.returned = returned
            self.failure = failure
        }
    }

    public struct Step: Codable, Equatable, Sendable {
        public var at: Date
        public var text: String
        public init(at: Date, text: String) {
            self.at = at
            self.text = text
        }
    }

    // Stable across in-place updates (a late command result, a clicked choice), so a row and a delete
    // keep pointing at the same record. nil on older entries.
    public var id: String?
    public var timestamp: Date
    public var modeName: String
    // Display name of the STT engine that produced `heard`. nil on older entries (detail shows "On-device").
    public var engine: String?
    // Human-readable name of the input device this dictation actually recorded from (the truly-bound
    // device, not the preferred selection — a disconnected preferred mic falls back to the default here).
    // Recorded so a "my transcripts got worse" report can be traced to the mic. nil on older entries.
    public var device: String?
    public var heard: String
    // Local text after replacements and spoken edits, before any AI rewrite — the middle of Heard →
    // Transformed → Result (ui_design.md §8). Recorded on every entry (equals Heard when nothing changed)
    // as durable proof the local pipeline ran. nil only on older entries.
    public var transformed: String?
    public var result: String
    public var outcome: Outcome
    public var cloudInvolved: Bool
    public var redaction: Bool
    public var contextCategories: [String]
    public var connection: String?
    public var model: String?
    public var prompt: String?
    // The provider's raw reply, verbatim (pre-enforcement, carrying tokens like `prompt` does) — the
    // "Show exactly what was received" mirror of `prompt`. On a localFallback entry it is the rejected
    // reply that explains `fallbackReason`. nil on local-only and older entries, and when the call failed.
    public var received: String?
    // How this mode was chosen — additive optional fields, nil on older rows.
    public var modeChoice: ModeChoiceReason?
    public var routedPhrase: String?
    // Display string of the shortcut that started this dictation, when the mode was chosen by its trigger
    // key (modeChoice == .triggerKey). Lets History show "Started by its shortcut (Right-⌥)". nil otherwise.
    public var triggerKey: String?
    // Why a `localFallback` entry kept the local text (an HTTP error, missing key, or validation failure).
    // Provider error text or a fixed local string, never user content. nil on non-fallback and older rows.
    public var fallbackReason: String?
    // Where a cloud rewrite's reasoning setting landed ("Off", "Low — the lowest this model accepts"). A fixed
    // local summary, never provider text. nil on local-only and older rows.
    public var reasoning: String?
    // How long the rewrite had run when the user inserted the local text instead. Its presence is what tells a
    // deliberate skip from a rewrite that failed; nil otherwise and on older rows.
    public var rewriteSkippedMs: Int?
    public var stoppedAtLimit: Bool?
    public var failureReason: String?
    public var reported: String?
    // Never shown in the History detail; it reaches a person only through Copy Report.
    public var appVersion: String?
    public var osVersion: String?
    public var targetApp: String?
    public var deliveryAttempted: String?
    public var stageMillis: [String: Int]?
    public var audioSeconds: Double?
    public var error: String?
    public var shortcutCandidates: [ModeCandidate]?
    // Written finished by whatever recorded the take, so History shows them without knowing what produced
    // them: the strongest outcome in words, labelled context frozen at the time, and later transitions.
    // Fixed local strings and names only, never a reply, a secret, or an environment value.
    public var summary: String?
    public var facts: [Fact]?
    public var steps: [Step]?
    public var spokenReply: SpokenReply?

    enum CodingKeys: String, CodingKey {
        case id
        case timestamp
        case modeName = "mode"
        case engine
        case device
        case heard
        case transformed
        case result
        case outcome
        case cloudInvolved = "cloud_involved"
        case redaction
        case contextCategories = "context_categories"
        case connection
        case model
        case prompt
        case received
        case modeChoice = "mode_choice"
        case routedPhrase = "routed_phrase"
        case triggerKey = "trigger_key"
        case fallbackReason = "fallback_reason"
        case reasoning
        case rewriteSkippedMs = "rewrite_skipped_ms"
        case stoppedAtLimit = "stopped_at_limit"
        case failureReason = "failure_reason"
        case reported
        case appVersion = "app_version"
        case osVersion = "os_version"
        case targetApp = "target_app"
        case deliveryAttempted = "delivery_attempted"
        case stageMillis = "stage_ms"
        case audioSeconds = "audio_seconds"
        case error
        case shortcutCandidates = "shortcut_candidates"
        case summary
        case facts
        case steps
        case spokenReply = "spoken_reply"
    }

    public init(
        id: String? = nil, timestamp: Date, modeName: String, engine: String? = nil, device: String? = nil,
        heard: String, transformed: String? = nil,
        result: String, outcome: Outcome,
        cloudInvolved: Bool, redaction: Bool, contextCategories: [String],
        connection: String? = nil, model: String? = nil, prompt: String? = nil, received: String? = nil,
        modeChoice: ModeChoiceReason? = nil, routedPhrase: String? = nil,
        triggerKey: String? = nil, fallbackReason: String? = nil, stoppedAtLimit: Bool? = nil,
        failureReason: String? = nil, reported: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.modeName = modeName
        self.engine = engine
        self.device = device
        self.heard = heard
        self.transformed = transformed
        self.result = result
        self.outcome = outcome
        self.cloudInvolved = cloudInvolved
        self.redaction = redaction
        self.contextCategories = contextCategories
        self.connection = connection
        self.model = model
        self.prompt = prompt
        self.received = received
        self.modeChoice = modeChoice
        self.routedPhrase = routedPhrase
        self.triggerKey = triggerKey
        self.fallbackReason = fallbackReason
        self.stoppedAtLimit = stoppedAtLimit
        self.failureReason = failureReason
        self.reported = reported
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    // One JSONL line. JSON escapes embedded newlines, so a multi-line transcript stays on one line —
    // load-bearing for the one-entry-per-line format.
    public func jsonLine() throws -> String {
        String(decoding: try Self.encoder.encode(self), as: UTF8.self)
    }

    public init(jsonLine: String) throws {
        self = try Self.decoder.decode(HistoryEntry.self, from: Data(jsonLine.utf8))
    }

    public static func contextLabel(for category: String) -> String? {
        switch category {
        case "app": "App shared"
        case "preceding text": "Preceding text shared"
        default: nil
        }
    }

    public var contextLabels: [String] { contextCategories.compactMap(Self.contextLabel) }

    public var keptLocalText: Bool {
        outcome != .rewrittenLater && (outcome == .localFallback || fallbackReason != nil || rewriteSkippedMs != nil)
    }

    public var canRewriteAgain: Bool {
        outcome == .localFallback && summary == nil && id != nil && !heard.isEmpty
    }

    // Nothing was inserted: the user takes the new result from History. No context was sent, because the
    // context of the original dictation is never stored.
    public func rewrittenAgain(
        _ text: String, connection: String, model: String, redaction: Bool, prompt: String, received: String?,
        reasoning: String?
    ) -> HistoryEntry {
        var next = self
        next.result = text
        next.outcome = .rewrittenLater
        next.cloudInvolved = true
        next.connection = connection
        next.model = model
        next.redaction = redaction
        next.prompt = prompt
        next.received = received
        next.reasoning = reasoning
        next.contextCategories = []
        next.rewriteSkippedMs = nil
        return next
    }

    public var listTextIsHeard: Bool { result.isEmpty && !heard.isEmpty }

    public var isSpokenReplyOnly: Bool { spokenReply != nil && heard.isEmpty && result.isEmpty }

    public var listText: String {
        if !result.isEmpty { return result }
        if !heard.isEmpty { return heard }
        return spokenReply?.text ?? "(no text)"
    }

    public var dataBoundaryLabels: [String] {
        var labels: [String] = []
        if cloudInvolved {
            labels.append(outcome == .answered ? "Cloud answer" : "Cloud rewrite")
            if redaction { labels.append("Best-effort redaction") }
            labels.append(contentsOf: contextLabels)
        }
        if spokenReply?.connection != nil {
            labels.append("Reply summary")
            if !labels.contains("Best-effort redaction") { labels.append("Best-effort redaction") }
        }
        return labels.isEmpty ? ["On this Mac"] : labels
    }
}
