import Foundation

public struct DataBoundary: Sendable {
    private enum TextDestination {
        case onThisMac
        case cloudRewrite
        case cloudAnswer

        var label: String {
            switch self {
            case .onThisMac: DataBoundary.onThisMacLabel
            case .cloudRewrite: "Cloud rewrite"
            case .cloudAnswer: "Cloud answer"
            }
        }
    }

    private static let localDevice = "this Mac"
    public static let onThisMacLabel = "On \(localDevice)"
    public static let noCloudRewriteLabel = "No cloud rewrite"
    public static let redactionLabel = "Best-effort redaction"
    public static let cloudTranscriptionLabel = "Cloud transcription"
    public static let audioTitle = "Audio"
    public static let textFromTitle = "Text from"
    public static let noTextLabel = "No text"

    private static let passwordFieldReason = "password field"
    private static let tooLongReason = "too long to send"
    public static let speechPasswordFieldLabel = "Kept on \(localDevice) — \(passwordFieldReason)"
    public static let speechTooLongLabel = "\(onThisMacLabel) — \(tooLongReason)"
    public static let transcribeOnThisMacLabel = "Transcribe on \(localDevice)"
    public static let speechChoseLocalReason = "you chose \(transcribeOnThisMacLabel)"
    public static let speechMicrophoneStoppedReason = "the microphone stopped"
    public static let speechPromptShowingReason = "another prompt was showing"
    public static let speechAudioPreparationReason = "the audio couldn't be prepared"
    public static let speechTimedOutReason = "timed out"
    public static let speechConnectionLostReason = "connection lost"
    public static let speechUnreachableReason = "couldn't reach the service"
    public static let speechUploadCancelledReason = "request cancelled"
    public static let speechUnexpectedReplyReason = "unexpected reply"

    public static func speechHTTPFailureReason(_ status: Int) -> String { "HTTP \(status)" }

    private let text: TextDestination
    private let redaction: Bool
    private let contextCategories: [String]
    private let replySummary: Bool
    private let sendsToAgent: Bool
    public let textFromLabel: String
    private let speechAudio: SpeechAudio?
    private let cloudSpeech: Bool

    private var audioMayHaveLeft: Bool { speechAudio?.mayHaveLeft == true }

    public init(history entry: HistoryEntry) {
        text = entry.cloudInvolved ? (entry.outcome == .answered ? .cloudAnswer : .cloudRewrite) : .onThisMac
        redaction = entry.redaction
        contextCategories = entry.contextCategories
        replySummary = entry.spokenReply?.connection != nil
        sendsToAgent = false
        speechAudio = entry.speechAudio
        cloudSpeech = false
        let onDevice = entry.engine.map { "\($0) (on \(Self.localDevice))" } ?? Self.onThisMacLabel
        if let audio = entry.speechAudio {
            textFromLabel = switch audio.textSource {
            case .cloud: audio.model
            case .backup: onDevice
            case .none: Self.noTextLabel
            }
        } else {
            textFromLabel = onDevice
        }
    }

    public init(answering: Bool, redacted: Bool, contextCategories: [String]) {
        text = answering ? .cloudAnswer : .cloudRewrite
        redaction = redacted
        self.contextCategories = contextCategories
        replySummary = false
        sendsToAgent = false
        textFromLabel = Self.onThisMacLabel
        speechAudio = nil
        cloudSpeech = false
    }

    public init(mode: Mode, cloudSpeech: Bool = false) {
        text = mode.aiRewrite == nil ? .onThisMac : (mode.answersAloud ? .cloudAnswer : .cloudRewrite)
        redaction = mode.commands.privacy
        contextCategories = []
        replySummary = false
        sendsToAgent = mode.output == .agent
        textFromLabel = Self.onThisMacLabel
        speechAudio = nil
        self.cloudSpeech = cloudSpeech
    }

    public var contextLabels: [String] {
        contextCategories.compactMap { category in
            switch category {
            case "app": "App shared"
            case "preceding text": "Preceding text shared"
            default: nil
            }
        }
    }

    public var badges: [String] {
        var labels = audioMayHaveLeft ? [Self.cloudTranscriptionLabel] : []
        let redactedRequest = text != .onThisMac && redaction
        if text != .onThisMac {
            labels.append(text.label)
            if redactedRequest { labels.append(Self.redactionLabel) }
            labels.append(contentsOf: contextLabels)
        }
        if replySummary {
            labels.append("Reply summary")
            if !redactedRequest { labels.append(Self.redactionLabel) }
        }
        return labels.isEmpty ? [Self.onThisMacLabel] : labels
    }

    private var modeTextLabel: String {
        text == .onThisMac && cloudSpeech ? Self.noCloudRewriteLabel : text.label
    }

    public var modeListLabel: String {
        guard sendsToAgent else { return modeTextLabel }
        return text == .onThisMac ? "Sends to agent" : "\(text.label), sends to agent"
    }

    public var templateRunsLabel: String {
        text == .onThisMac ? modeTextLabel : "Needs an AI service"
    }

    public func editorServiceLabel(_ name: String) -> String {
        let redactionSuffix = redaction ? ", \(Self.redactionLabel.lowercased()) on" : ""
        return "\(text.label) via \(name)\(redactionSuffix)"
    }

    public var audioLabel: String {
        guard let speechAudio else { return Self.onThisMacLabel }
        let destination = speechAudio.host ?? speechAudio.service
        var label: String
        switch speechAudio.fate {
        case .sent: label = "Sent to \(destination)"
        case .mayHaveBeenReceived: label = "May have been received by \(destination)"
        case .notSent: label = "Not sent"
        }
        if audioMayHaveLeft, let seconds = speechAudio.seconds {
            let duration = seconds < 1 ? "<1 s" : String(format: "%.0f s", seconds.rounded())
            label += " · \(duration)"
        }
        if let reason = speechAudio.reason { label += " — \(reason)" }
        return label
    }

    public var noRewriteLabel: String { audioMayHaveLeft ? "None" : "None — local only" }

    public var historyComparisonLabel: String { audioMayHaveLeft ? "Before rewrite" : Self.onThisMacLabel }

    public static func speechRecordingLabel(host: String) -> String {
        "\(cloudTranscriptionLabel) · \(host)"
    }

    public static func speechSendingLabel(host: String) -> String {
        "Sending audio to \(host)…"
    }

    public static func speechTranscribingLabel(service: String) -> String {
        "Transcribing with \(service)"
    }

    public static func speechRefusalReason(_ refusal: CloudTranscriptionPolicy.Refusal, service: String) -> String {
        switch refusal {
        case .unavailable: "cloud transcription is off"
        case .noConnection, .connectionIssue, .modelNotOffered: "\(service) isn't set up for speech"
        case .notPermitted: "not allowed in this build"
        case .passwordField: passwordFieldReason
        case .speechNotConfirmed: "speech wasn't confirmed"
        case .tooLong: tooLongReason
        case .offline: "no network connection"
        case .notARealTake: "test take"
        case .noCredential: "no sign-in for \(service)"
        }
    }

    public static func speechEmptyReplyReason(service: String) -> String {
        "\(service) returned no text"
    }

    public static func speechFallbackNote(_ audio: SpeechAudio) -> String? {
        guard audio.textSource != .cloud else { return nil }
        let delivery: String
        switch audio.fate {
        case .sent: delivery = "Sent — \(speechEmptyReplyReason(service: audio.service))"
        case .mayHaveBeenReceived: delivery = "Sent — may have been received"
        case .notSent: delivery = audio.reason.map { "Not sent — \($0)" } ?? "Not sent"
        }
        let result = audio.textSource == .backup ? "transcribed on \(localDevice)" : "no text from the Backup"
        return "\(delivery); \(result). \(audio.service) is still your speech model."
    }

    public static func speechCancelReceipt(_ audio: SpeechAudio) -> String? {
        let destination = audio.host ?? audio.service
        switch audio.fate {
        case .sent: return "Cancelled — audio sent to \(destination)"
        case .mayHaveBeenReceived: return "Cancelled — audio may have been received by \(destination)"
        case .notSent: return nil
        }
    }
}
