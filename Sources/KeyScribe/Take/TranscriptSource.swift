import Foundation
import KeyScribeKit

struct TakeAudio: Sendable {
    let url: URL
    let audioSeconds: Double?
    let samples: [Float]?
    let reading: SpeechPresenceReading?
}

enum TranscriptOutcome {
    case heard(String)
    case failed(TranscriptFailure)
    case abandoned
}

enum TranscriptFailure {
    case modelNotReady(String)
    case modelLoadFailed
    case modelLoadTimedOut
    case busy
    case timedOut
    case failed
    case heardButNoText(any SpeechEngine)

    var message: String {
        switch self {
        case .modelNotReady(let name): "\(name) isn’t ready yet"
        case .modelLoadFailed: "Could not load the speech model"
        case .modelLoadTimedOut: "Loading the speech model timed out"
        case .busy: "Still finishing the previous dictation"
        case .timedOut: "Transcription timed out"
        case .failed: "Transcription failed"
        case .heardButNoText(let engine): "Heard speech, but \(engine.displayName) returned no text"
        }
    }

    var action: HUDErrorAction? {
        if case .modelNotReady = self { .openSpeechModels } else { nil }
    }

    var usageFailure: UsageFailure? {
        switch self {
        case .modelNotReady, .modelLoadFailed, .modelLoadTimedOut: .speechModel
        case .busy: .busy
        case .timedOut, .failed: .transcription
        case .heardButNoText: nil
        }
    }
}

@MainActor
protocol TranscriptSource {
    func acquire(_ audio: TakeAudio, modeSettled: Bool) async -> TranscriptOutcome
}
