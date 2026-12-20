import Foundation

public struct CloudSpeechChoice: Codable, Equatable, Sendable {
    public var connection: String
    public var model: String

    private enum CodingKeys: String, CodingKey { case connection, model }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        connection = try values.decodeIfPresent(String.self, forKey: .connection) ?? ""
        model = try values.decodeIfPresent(String.self, forKey: .model) ?? ""
    }

    public init(connection: String, model: String) {
        self.connection = connection
        self.model = model
    }
}

public enum CloudSpeechShape: Equatable, Sendable {
    case openAITranscriptions, geminiInteractions
}

public enum CloudSpeechModels {
    public static func shape(for provider: Connection.Provider) -> CloudSpeechShape? {
        switch provider {
        case .openai, .openaiCompatible: .openAITranscriptions
        case .gemini: .geminiInteractions
        case .anthropic: nil
        }
    }

    public static func offered(for provider: Connection.Provider) -> [String]? {
        switch provider {
        case .openai: ["gpt-transcribe"]
        case .gemini: ["gemini-transcribe-1"]
        case .openaiCompatible: nil
        case .anthropic: []
        }
    }

    public static func isOffered(_ model: String, for provider: Connection.Provider) -> Bool {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return offered(for: provider)?.contains(model)
            ?? (UserInputValidation.identifierIssue(model, required: true) == nil)
    }
}

public enum CloudSpeechRequest {
    private static let openAIFileLimit = 25 * 1024 * 1024
    private static let geminiInlineRequestLimit = 20_000_000
    private static let requestHeadroom = 64 * 1024

    public enum ReplyError: Error, Equatable, Sendable {
        case malformed, incomplete
    }

    public static func endpoint(for connection: Connection) -> URL? {
        switch CloudSpeechModels.shape(for: connection.provider) {
        case .openAITranscriptions:
            let configuredBase = (connection.baseUrl ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).removingTrailingSlash
            let base = configuredBase.isEmpty && connection.provider == .openai
                ? "https://api.openai.com/v1" : configuredBase
            guard UserInputValidation.endpointIssue(base) == nil else { return nil }
            return URL(string: base)?.appendingPathComponent("audio/transcriptions")
        case .geminiInteractions:
            return URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")
        case nil:
            return nil
        }
    }

    public static func body(shape: CloudSpeechShape, model: String, wav: Data, boundary: String) -> (contentType: String, body: Data) {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        switch shape {
        case .openAITranscriptions:
            var body = Data()
            body.reserveCapacity(wav.count + 512)
            for (name, value) in [("model", model), ("response_format", "json")] {
                body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
            }
            let file = "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"clip.wav\"\r\nContent-Type: audio/wav\r\n\r\n"
            body.append(contentsOf: file.utf8)
            body.append(wav)
            body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
            return ("multipart/form-data; boundary=\(boundary)", body)
        case .geminiInteractions:
            let json: [String: Any] = [
                "model": model, "store": false,
                "input": [["type": "audio", "mime_type": "audio/wav", "data": wav.base64EncodedString()]],
            ]
            return ("application/json", try! JSONSerialization.data(withJSONObject: json, options: .withoutEscapingSlashes))
        }
    }

    public static func bodyByteCount(shape: CloudSpeechShape, model: String, wavByteCount: Int, boundary: String) -> Int {
        let overhead = body(shape: shape, model: model, wav: Data(), boundary: boundary).body.count
        return overhead + (shape == .geminiInteractions ? 4 * ((wavByteCount + 2) / 3) : wavByteCount)
    }

    public static func transcript(shape: CloudSpeechShape, from data: Data) throws -> String {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ReplyError.malformed
        }
        switch shape {
        case .openAITranscriptions:
            guard let text = json["text"] as? String else { throw ReplyError.malformed }
            return text
        case .geminiInteractions:
            guard let status = json["status"] as? String else { throw ReplyError.malformed }
            guard status == "completed" else { throw ReplyError.incomplete }
            if let value = json["output_text"], !(value is NSNull) {
                guard let text = value as? String else { throw ReplyError.malformed }
                if !text.isEmpty { return text }
            }
            let outputs = textItems(json["outputs"])
            return (outputs.isEmpty ? textItems(json["steps"]) : outputs).joined()
        }
    }

    private static func textItems(_ node: Any?) -> [String] {
        if let items = node as? [Any] { return items.flatMap { textItems($0) } }
        guard let item = node as? [String: Any] else { return [] }
        if item["type"] as? String == "text", let text = item["text"] as? String { return [text] }
        return textItems(item["content"])
    }

    public static func maxAudioSeconds(shape: CloudSpeechShape, sampleRate: Int) -> Double {
        guard sampleRate > 0 else { return 0 }
        let pcmBytesPerSecond = Double(sampleRate) * 2
        switch shape {
        case .openAITranscriptions:
            return Double(openAIFileLimit - requestHeadroom) / pcmBytesPerSecond
        case .geminiInteractions:
            return Double(geminiInlineRequestLimit - requestHeadroom) * 3 / 4 / pcmBytesPerSecond
        }
    }
}

public enum CloudSpeechCopy {
    public static func name(connection: String, model: String) -> String { "\(connection) · \(model)" }
    public static func cloudModel(connection: String, model: String) -> String { "\(name(connection: connection, model: model)) (cloud)" }
    public static func status(connection: String) -> String { "\(connection) (cloud)" }
    public static func localModel(_ model: String) -> String { "\(model) (on this Mac)" }
    public static func everyMode(connection: String) -> String { "Speech: \(status(connection: connection)), every mode" }
    public static func modeFact(connection: String) -> String { "Your voice is sent to \(connection) to transcribe" }
    public static let redactionNote = "This hides text only; your voice is sent as audio."
    public static func keptOutOfHistory(connection: String) -> String {
        "Your voice still goes to \(connection), so the HUD is then the only record of where it went."
    }
    public static func historyHelp(_ help: String, excluded: Bool, connection: String?) -> String {
        guard excluded, let connection else { return help }
        return "\(help) \(keptOutOfHistory(connection: connection))"
    }
    public static func redactionHelp(_ help: String, connection: String?) -> String {
        connection == nil ? help : "\(help) \(redactionNote)"
    }
    public static func speechLine(model: String) -> String { "Speech: \(model)" }
    public static func rewriteLine(model: String) -> String {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return "Rewrite: \(model.isEmpty ? "not set" : model)"
    }
    public static func serviceSummary(service: String, rewriteModel: String, speechModel: String?) -> String {
        guard let speechModel else { return "\(service) · \(rewriteModel)" }
        return "\(speechLine(model: speechModel))\n\(rewriteLine(model: rewriteModel))"
    }
}

public enum CloudSpeechTest {
    public enum ClipResult: Equatable, Sendable {
        case text(String)
        case failed(String)
    }

    public static func failure(speech: ClipResult, silence: ClipResult) -> String? {
        switch (speech, silence) {
        case (.failed(let reason), _), (_, .failed(let reason)):
            return reason
        case (.text(let speech), .text(let silence)):
            if speech.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "No text came back for the speech clip."
            }
            if !silence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "This model invents words on silence."
            }
        }
        return nil
    }
}
