import Foundation

// A cheap fingerprint of text crossing a pipeline boundary — verifies what reached each stage and catches
// whitespace/encoding mangling WITHOUT logging the text. `hash` is FNV-1a 64-bit over UTF-8; the counts
// catch grapheme/byte/whitespace drift the hash alone would only flag as "different".
public struct TextFingerprint: Codable, Equatable, Sendable {
    public let hash: UInt64
    public let chars: Int
    public let bytes: Int
    public let newlines: Int
    public let tabs: Int

    public init(hash: UInt64, chars: Int, bytes: Int, newlines: Int, tabs: Int) {
        self.hash = hash
        self.chars = chars
        self.bytes = bytes
        self.newlines = newlines
        self.tabs = tabs
    }

    public static func of(_ text: String) -> TextFingerprint {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        var bytes = 0, newlines = 0, tabs = 0
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* prime
            bytes += 1
            if byte == 0x0A { newlines += 1 }
            if byte == 0x09 { tabs += 1 }
        }
        return TextFingerprint(hash: hash, chars: text.count, bytes: bytes, newlines: newlines, tabs: tabs)
    }

    public var hex: String { String(format: "%016llx", hash) }
}

// In-memory record of the most recent dictation, kept UNCONDITIONALLY (even when persistent history is off)
// so a dictation is auditable without logs (`log show` is unreliable on this machine, AGENTS).
//
// Privacy (hard footgun, design.md §4.2): the token→original map NEVER enters this record — only
// `issuedTokenCount` and fingerprints (one-way hashes). `humanSummary()` emits only hashes/counts/ms, never
// transcript text.
public struct DictationRecord: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case inserted, copied, localFallback, noSpeech, failed, command, answered, cancelled
    }

    // Wall-clock stage timings, stamped by the app layer, chronological. `grace` is the physical press until
    // the controller sees it (chord grace + main-queue hop); `arm` is physical press→recording and INCLUDES
    // `grace`; `modelWait` is the commit-time load await.
    public enum Stage: String, Codable, Sendable, CaseIterable {
        case grace, arm, drain, modelWait, transcribe, localProcess, selection, rewrite, targetCheck, insert, firstAudio
    }

    // The text boundaries a fingerprint is taken at, in pipeline order.
    public enum Boundary: String, Codable, Sendable, CaseIterable {
        case raw, localProcessed, sentToLLM, llmOut, final
    }

    public var modeName: String
    public var outcome: Outcome?
    public var stageMillis: [Stage: Double]
    public var fingerprints: [Boundary: TextFingerprint]
    public var audioSeconds: Double?
    public var speechAudio: SpeechAudio?
    public var cloudInvolved: Bool
    public var redaction: Bool
    public var issuedTokenCount: Int
    public var connection: String?
    public var model: String?
    public var error: String?
    public var targetBundleId: String?
    // The insertion action chosen before actuating, plus the reason when it was diverted to the clipboard.
    // An AX insert can still fall back to paste inside the inserter, so this is the attempt, not the result.
    public var delivery: String?
    public var fallbackReason: String?
    public var stoppedAtLimit: Bool

    public init(modeName: String) {
        self.modeName = modeName
        self.outcome = nil
        self.stageMillis = [:]
        self.fingerprints = [:]
        self.audioSeconds = nil
        self.speechAudio = nil
        self.cloudInvolved = false
        self.redaction = false
        self.issuedTokenCount = 0
        self.connection = nil
        self.model = nil
        self.error = nil
        self.targetBundleId = nil
        self.delivery = nil
        self.fallbackReason = nil
        self.stoppedAtLimit = false
    }

    // Real-time factor: STT time / audio duration (< 1 is faster than real time). nil unless both are known.
    public var rtf: Double? {
        guard let transcribe = stageMillis[.transcribe], let audio = audioSeconds, audio > 0 else { return nil }
        return (transcribe / 1000) / audio
    }

    // One line, hashes + counts + milliseconds + metadata, NO transcript text. Safe to log.
    public func humanSummary() -> String {
        var parts: [String] = [modeName, outcome?.rawValue ?? "incomplete"]

        let stages = Stage.allCases.compactMap { stage -> String? in
            stageMillis[stage].map { "\(stage.rawValue) \(Int($0.rounded()))ms" }
        }
        if !stages.isEmpty { parts.append(stages.joined(separator: " ")) }

        let prints = Boundary.allCases.compactMap { boundary -> String? in
            fingerprints[boundary].map { "\(boundary.rawValue)=\($0.hex.prefix(8))(\($0.chars)c/\($0.bytes)b)" }
        }
        if !prints.isEmpty { parts.append(prints.joined(separator: " ")) }

        if let audio = audioSeconds {
            var av = String(format: "audio %.2fs", audio)
            if let rtf { av += String(format: " rtf %.2f", rtf) }
            parts.append(av)
        }

        if cloudInvolved {
            var cloud = "cloud conn=\(connection ?? "?") model=\(model ?? "?") tokens=\(issuedTokenCount)"
            if redaction { cloud += " redaction" }
            parts.append(cloud)
        } else {
            parts.append("local")
        }

        if let targetBundleId { parts.append("target=\(targetBundleId)") }
        if let fallbackReason { parts.append("fallback=\(fallbackReason)") }
        if stoppedAtLimit { parts.append("stopped-at-limit") }
        if let error { parts.append("error=\(error)") }

        if let speechAudio {
            var speech = "speech=\(speechAudio.fate.rawValue)"
            if let host = speechAudio.host { speech += " host=\(host)" }
            if let seconds = speechAudio.seconds { speech += String(format: " %.1fs", seconds) }
            if let reason = speechAudio.reason { speech += " reason=\(reason)" }
            speech += speechAudio.textFromCloud ? " text=cloud" : " text=local"
            parts.append(speech)
        }

        return parts.joined(separator: " · ")
    }
}
