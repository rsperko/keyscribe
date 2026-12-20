import Foundation
import KeyScribeKit

struct TakeAudio: Sendable {
    let url: URL
    let audioSeconds: Double?
    let samples: [Float]?
    let reading: SpeechPresenceReading?
    let sampleRate: Int
    private let removeCapture: @Sendable (URL) -> Void

    init(url: URL, audioSeconds: Double?, samples: [Float]?, reading: SpeechPresenceReading?, sampleRate: Int = 0,
         removeCapture: @escaping @Sendable (URL) -> Void = TakeAudio.unlink) {
        self.url = url
        self.audioSeconds = audioSeconds
        self.samples = samples
        self.reading = reading
        self.sampleRate = sampleRate
        self.removeCapture = removeCapture
    }

    func removeWAV() { removeCapture(url) }

    static func unlink(_ url: URL) { try? FileManager.default.removeItem(at: url) }
}

@MainActor
struct TakeRelease {
    let passwordFieldAtRelease: Task<Bool, Never>
    let lease: TakeLease
    let isCurrent: @MainActor () -> Bool
}

enum TranscriptOutcome {
    case heard(String)
    case heardButNoText(model: String)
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

    var message: String {
        switch self {
        case .modelNotReady(let name): "\(name) isn’t ready yet"
        case .modelLoadFailed: "Could not load the speech model"
        case .modelLoadTimedOut: "Loading the speech model timed out"
        case .busy: "Still finishing the previous dictation"
        case .timedOut: "Transcription timed out"
        case .failed: "Transcription failed"
        }
    }

    var action: HUDErrorAction? {
        if case .modelNotReady = self { .openSpeechModels } else { nil }
    }

    var usageFailure: UsageFailure {
        switch self {
        case .modelNotReady, .modelLoadFailed, .modelLoadTimedOut: .speechModel
        case .busy: .busy
        case .timedOut, .failed: .transcription
        }
    }
}

@MainActor
protocol TranscriptSource {
    func acquire(_ audio: TakeAudio, modeSettled: Bool, release: TakeRelease) async -> TranscriptOutcome
}
