import Foundation

public struct SpeechAudio: Codable, Equatable, Sendable {
    public enum Fate: String, Codable, Sendable {
        case sent
        case mayHaveBeenReceived = "may_have_been_received"
        case notSent = "not_sent"
    }

    public let fate: Fate
    public let host: String?
    public let seconds: Double?
    public let reason: String?
    public let service: String
    public let model: String
    public let textFromCloud: Bool

    public var mayHaveLeft: Bool {
        switch fate {
        case .sent, .mayHaveBeenReceived: true
        case .notSent: false
        }
    }

    func diagnosticSummary(hasText: Bool) -> String {
        var summary = "speech=\(fate.rawValue)"
        if let host { summary += " host=\(host)" }
        if let seconds { summary += String(format: " %.1fs", seconds) }
        if let reason { summary += " reason=\(reason)" }
        let textSource = hasText ? (textFromCloud ? "cloud" : "local") : "none"
        return summary + " text=\(textSource)"
    }

    enum CodingKeys: String, CodingKey {
        case fate, host, seconds, reason, service, model
        case textFromCloud = "text_from_cloud"
    }

    public init(
        fate: Fate, host: String? = nil, seconds: Double? = nil, reason: String? = nil,
        service: String, model: String, textFromCloud: Bool
    ) {
        self.fate = fate
        self.host = host
        self.seconds = seconds
        self.reason = reason
        self.service = service
        self.model = model
        self.textFromCloud = textFromCloud
    }
}
