import AVFoundation
import Foundation
import KeyScribeKit

enum CloudTranscribeCommand {
    static let flag = "--cloud-transcribe"

    private struct Result: Encodable {
        var audioSeconds: Double?
        var transcript: String?
        var failure: String?
    }

    static func run(_ args: [String], uploader: CloudSpeechUploader) async -> Int32 {
        func value(_ flag: String) -> String? {
            guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
            let argument = args[index + 1]
            return argument.isEmpty || argument.hasPrefix("--") ? nil : argument
        }
        func report(_ result: Result) -> Int32 {
            if args.contains("--json"), let data = try? JSONEncoder().encode(result) {
                print(String(decoding: data, as: UTF8.self))
            } else {
                if let seconds = result.audioSeconds { print("Audio: \(seconds) s") }
                if let text = result.transcript { print(text) }
                if let failure = result.failure { print(failure) }
            }
            return result.failure == nil ? 0 : 1
        }
        guard let path = value(flag), let id = value("--connection"), let model = value("--model") else {
            print("Usage: \(Branding.appName) \(flag) <wav> --connection <id> --model <name> [--json]")
            return 2
        }
        let set = ConnectionStore.loadOrDefault(supportDir: KeyScribePaths.supportDir)
        guard let connection = set.connection(id: id) else {
            return report(Result(failure: "No saved connection with that ID."))
        }
        var seconds: Double?
        do {
            let session = try CloudSpeechTestRequest(connection: connection, model: model)
            let clip = try session.clip(at: URL(fileURLWithPath: path))
            seconds = clip.seconds
            let credential = try await session.credential(using: uploader)
            let text = try await session.send(clip, credential: credential, using: uploader)
            return report(Result(audioSeconds: seconds, transcript: text))
        } catch {
            return report(Result(audioSeconds: seconds ?? CloudSpeechTestRequest.failureSeconds(error),
                                 failure: CloudSpeechTestRequest.failureMessage(error)))
        }
    }
}

struct CloudSpeechTestRequest {
    struct Clip {
        let wav: Data
        let seconds: Double
    }

    private struct Failure: Error {
        let message: String
        let seconds: Double?

        init(_ message: String, seconds: Double? = nil) {
            self.message = message
            self.seconds = seconds
        }
    }

    let connection: Connection
    let model: String
    private let shape: CloudSpeechShape

    init(connection: Connection, model: String, permits: (Connection) -> Bool = AIServiceCatalog.permits) throws {
        guard connection.speechConfigIssue(permits: permits) == nil,
              CloudSpeechModels.isOffered(model, for: connection.provider),
              let shape = CloudSpeechModels.shape(for: connection.provider),
              CloudSpeechRequest.endpoint(for: connection) != nil else {
            throw Failure("The connection and model cannot be used for cloud speech.")
        }
        self.connection = connection
        self.model = model
        self.shape = shape
    }

    func clip(at url: URL) throws -> Clip {
        guard let file = try? AVAudioFile(forReading: url),
              let rate = Int(exactly: file.fileFormat.sampleRate), rate > 0,
              rate <= Int(UInt32.max / 2) else { throw Failure("Could not read the WAV.") }
        let seconds = Double(file.length) / Double(rate)
        guard seconds >= 0, seconds <= CloudSpeechRequest.maxAudioSeconds(shape: shape, sampleRate: rate) else {
            throw Failure("The recording is too long for this service.", seconds: seconds)
        }
        guard let samples = try? AudioDecoder.pcmMono(url, sampleRate: rate),
              Double(samples.count) / Double(rate) <= CloudSpeechRequest.maxAudioSeconds(shape: shape, sampleRate: rate) else {
            throw Failure("Could not encode the WAV within the service limit.", seconds: seconds)
        }
        return Clip(wav: WAVEncoding.pcm16(samples, sampleRate: rate), seconds: seconds)
    }

    func credential(using uploader: any CloudSpeechTranscribing) async throws -> String? {
        try Task.checkCancellation()
        let credential = try await uploader.credential(for: connection)
        guard CloudSpeechUploader.credentialReady(credential, for: connection) else {
            throw Failure("No credential is ready for the speech service.")
        }
        return credential
    }

    func send(_ clip: Clip, credential: String?, using uploader: any CloudSpeechTranscribing) async throws -> String {
        try Task.checkCancellation()
        return try await uploader.transcribe(
            wav: clip.wav, connection: connection, model: model, credential: credential,
            deadline: CloudSpeechUploader.deadline(audioSeconds: clip.seconds), onBodySent: {})
    }

    static func failureSeconds(_ error: Error) -> Double? { (error as? Failure)?.seconds }

    static func failureMessage(_ error: Error) -> String {
        (error as? Failure)?.message ?? (error as? CloudSpeechFailure)?.description ?? "Cloud transcription failed."
    }
}

@MainActor
struct CloudSpeechConnectionTester {
    let uploader: any CloudSpeechTranscribing
    var clipURL: URL? = ModelSelfTestRunner.clipURL
    var permits: (Connection) -> Bool = AIServiceCatalog.permits

    func test(_ connection: Connection, model: String) async -> ConnectionTestState {
        do {
            let request = try CloudSpeechTestRequest(connection: connection, model: model, permits: permits)
            guard let clipURL else { return .failed("The bundled speech test clip could not be found.") }
            let speech = try request.clip(at: clipURL)
            let credential = try await request.credential(using: uploader)
            let text = try await request.send(speech, credential: credential, using: uploader)
            let speechResult = CloudSpeechTest.ClipResult.text(text)
            if let reason = CloudSpeechTest.failure(speech: speechResult, silence: .text("")) {
                return .failed(reason)
            }
            let silenceRate = 16_000
            let silence = CloudSpeechTestRequest.Clip(
                wav: WAVEncoding.pcm16(Array(repeating: 0, count: silenceRate * 2), sampleRate: silenceRate),
                seconds: 2)
            let silenceResult = CloudSpeechTest.ClipResult.text(try await request.send(silence, credential: credential, using: uploader))
            return CloudSpeechTest.failure(speech: speechResult, silence: silenceResult).map(ConnectionTestState.failed) ?? .passed
        } catch {
            return .failed(CloudSpeechTestRequest.failureMessage(error))
        }
    }
}
