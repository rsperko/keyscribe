import Foundation

public struct SpeechAudio: Codable, Equatable, Sendable {
    public enum Fate: String, Codable, Sendable {
        case sent
        case mayHaveBeenReceived = "may_have_been_received"
        case notSent = "not_sent"
    }

    public enum TextSource: String, Codable, Sendable {
        case cloud, backup, none
    }

    public let fate: Fate
    public let host: String?
    public let seconds: Double?
    public var reason: String?
    public let service: String
    public let model: String
    public var textSource: TextSource

    public var mayHaveLeft: Bool {
        switch fate {
        case .sent, .mayHaveBeenReceived: true
        case .notSent: false
        }
    }

    func diagnosticSummary() -> String {
        var summary = "speech=\(fate.rawValue)"
        if let host { summary += " host=\(host)" }
        if let seconds { summary += String(format: " %.1fs", seconds) }
        if let reason { summary += " reason=\(reason)" }
        return summary + " text=\(textSource == .backup ? "local" : textSource.rawValue)"
    }

    enum CodingKeys: String, CodingKey {
        case fate, host, seconds, reason, service, model
        case textSource = "text_source"
    }

    public init(
        fate: Fate, host: String? = nil, seconds: Double? = nil, reason: String? = nil,
        service: String, model: String, textSource: TextSource
    ) {
        self.fate = fate
        self.host = host
        self.seconds = seconds
        self.reason = reason
        self.service = service
        self.model = model
        self.textSource = textSource
    }
}
