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
        guard connection.speechConfigIssue(permits: AIServiceCatalog.permits) == nil,
              CloudSpeechModels.isOffered(model, for: connection.provider),
              let shape = CloudSpeechModels.shape(for: connection.provider),
              CloudSpeechRequest.endpoint(for: connection) != nil else {
            return report(Result(failure: "The connection and model cannot be used for cloud speech."))
        }
        let url = URL(fileURLWithPath: path)
        guard let file = try? AVAudioFile(forReading: url),
              let sampleRate = Int(exactly: file.fileFormat.sampleRate), sampleRate > 0,
              sampleRate <= Int(UInt32.max / 2) else {
            return report(Result(failure: "Could not read the WAV."))
        }
        let seconds = Double(file.length) / Double(sampleRate)
        guard seconds >= 0, seconds <= CloudSpeechRequest.maxAudioSeconds(shape: shape, sampleRate: sampleRate) else {
            return report(Result(audioSeconds: seconds, failure: "The recording is too long for this service."))
        }
        guard let samples = try? AudioDecoder.pcmMono(url, sampleRate: sampleRate),
              Double(samples.count) / Double(sampleRate) <= CloudSpeechRequest.maxAudioSeconds(shape: shape, sampleRate: sampleRate) else {
            return report(Result(audioSeconds: seconds, failure: "Could not encode the WAV within the service limit."))
        }
        do {
            let credential = try await uploader.credential(for: connection)
            guard CloudSpeechUploader.credentialReady(credential, for: connection) else {
                return report(Result(audioSeconds: seconds, failure: "No credential is ready for the speech service."))
            }
            let text = try await uploader.transcribe(
                wav: WAVEncoding.pcm16(samples, sampleRate: sampleRate), connection: connection, model: model,
                credential: credential, deadline: CloudSpeechUploader.deadline(audioSeconds: seconds))
            return report(Result(audioSeconds: seconds, transcript: text))
        } catch let failure as CloudSpeechFailure {
            return report(Result(audioSeconds: seconds, failure: failure.description))
        } catch {
            return report(Result(audioSeconds: seconds, failure: "Cloud transcription failed."))
        }
    }
}
