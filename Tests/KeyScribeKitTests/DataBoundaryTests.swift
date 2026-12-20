import Foundation
import Testing
@testable import KeyScribeKit

struct DataBoundaryTests {
    @Test func historyBadgesPreserveTheOrderOfRedactionContextAndSummaries() {
        let date = Date(timeIntervalSince1970: 0)
        let context = ["preceding text", "unknown", "app"]
        for (cloud, outcome, redacted, summary, expected) in [
            (false, HistoryEntry.Outcome.inserted, false, false, ["On this Mac"]),
            (false, .inserted, true, true, ["Reply summary", "Best-effort redaction"]),
            (true, .inserted, false, false, ["Cloud rewrite", "Preceding text shared", "App shared"]),
            (true, .answered, true, false, ["Cloud answer", "Best-effort redaction", "Preceding text shared", "App shared"]),
            (true, .inserted, true, true, ["Cloud rewrite", "Best-effort redaction", "Preceding text shared", "App shared", "Reply summary"]),
            (true, .inserted, false, true, ["Cloud rewrite", "Preceding text shared", "App shared", "Reply summary", "Best-effort redaction"]),
        ] {
            var entry = HistoryEntry(timestamp: date, modeName: "Test", heard: "", result: "", outcome: outcome,
                cloudInvolved: cloud, redaction: redacted, contextCategories: context)
            entry.spokenReply = .init(at: date, conversation: "test", text: "test", connection: summary ? "Service" : nil)
            let boundary = DataBoundary(history: entry)
            #expect(boundary.badges == expected)
            #expect(boundary.contextLabels == ["Preceding text shared", "App shared"])
        }
    }

    @Test func historyDistinguishesAudioDeliveryFromTheModelThatWroteTheText() {
        var entry = HistoryEntry(timestamp: Date(timeIntervalSince1970: 0), modeName: "Test", engine: "Local model",
            heard: "Heard words", result: "Result words", outcome: .inserted, cloudInvolved: false, redaction: false, contextCategories: [])
        let service = "Gemini"
        let model = "gemini-transcribe-1"
        let host = "api.example.com"
        let cases: [(SpeechAudio?, [String], String, String, String)] = [
            (nil, ["On this Mac"], "On this Mac", "Local model (on this Mac)", "On this Mac"),
            (.init(fate: .notSent, reason: "password field", service: service, model: model, textSource: .backup),
                ["On this Mac"], "Not sent — password field", "Local model (on this Mac)", "On this Mac"),
            (.init(fate: .sent, host: host, seconds: 12.2, service: service, model: model, textSource: .cloud),
                ["Cloud transcription"], "Sent to api.example.com · 12 s", model, "Before rewrite"),
            (.init(fate: .sent, host: host, seconds: 0.8, reason: "Gemini returned no text", service: service, model: model,
                textSource: .backup),
                ["Cloud transcription"], "Sent to api.example.com · <1 s — Gemini returned no text", "Local model (on this Mac)", "Before rewrite"),
            (.init(fate: .mayHaveBeenReceived, host: host, seconds: 12, reason: "timed out", service: service, model: model,
                textSource: .backup),
                ["Cloud transcription"], "May have been received by api.example.com · 12 s — timed out", "Local model (on this Mac)", "Before rewrite"),
        ]
        for (audio, badges, audioLabel, textLabel, comparisonLabel) in cases {
            entry.speechAudio = audio
            entry.engine = audio?.textSource == .cloud ? model : "Local model"
            entry.cloudInvolved = false
            let boundary = DataBoundary(history: entry)
            #expect(boundary.badges == badges)
            #expect(boundary.audioLabel == audioLabel)
            #expect(boundary.textFromLabel == textLabel)
            #expect(boundary.historyComparisonLabel == comparisonLabel)

            entry.cloudInvolved = true
            #expect(DataBoundary(history: entry).badges == badges.filter { $0 != "On this Mac" } + ["Cloud rewrite"])
        }
        entry.speechAudio = nil
        entry.engine = nil
        #expect(DataBoundary(history: entry).textFromLabel == "On this Mac")
    }

    @Test(arguments: [SpeechAudio.TextSource.cloud, .backup, .none])
    func historyCreditsTheSourceEvenWhenNoWordsWereStored(source: SpeechAudio.TextSource) throws {
        var entry = HistoryEntry(timestamp: Date(timeIntervalSince1970: 0), modeName: "Test", engine: "Backup",
            heard: "", result: "", outcome: .cancelled, cloudInvolved: false, redaction: false, contextCategories: [])
        let audio = SpeechAudio(fate: .sent, service: "Speech", model: "Cloud model", textSource: source)
        let json = try JSONEncoder().encode(audio)
        #expect(String(decoding: json, as: UTF8.self).contains("\"text_source\":\"\(source.rawValue)\""))
        entry.speechAudio = try JSONDecoder().decode(SpeechAudio.self, from: json)
        #expect(entry.speechAudio == audio)
        let expected = switch source {
        case .cloud: "Cloud model"
        case .backup: "Backup (on this Mac)"
        case .none: "No text"
        }
        #expect(DataBoundary(history: entry).textFromLabel == expected)
        entry.result = "Kept words"
        #expect(DataBoundary(history: entry).textFromLabel == expected)
    }

    @Test func cloudSpeechHUDDisclosesTheDestinationAndDistinguishesFallbackFromCancellation() {
        let host = "api.example.com"
        let service = "Gemini"
        #expect(DataBoundary.speechRecordingLabel(host: host) == "Cloud transcription · api.example.com")
        #expect(DataBoundary.speechSendingLabel(host: host) == "Sending audio to api.example.com…")
        #expect(DataBoundary.speechTranscribingLabel(service: service) == "Transcribing with Gemini")
        #expect(DataBoundary.speechTooLongLabel == "On this Mac — too long to send")
        #expect(DataBoundary.speechPasswordFieldLabel == "Kept on this Mac — password field")
        #expect(DataBoundary.transcribeOnThisMacLabel == "Transcribe on this Mac")

        let cases: [(SpeechAudio.Fate, SpeechAudio.TextSource, String?, String?, String?)] = [
            (.notSent, .backup, "no network connection",
                "Not sent — no network connection; transcribed on this Mac. Gemini is still your speech model.", nil),
            (.mayHaveBeenReceived, .backup, "timed out",
                "Sent — may have been received; transcribed on this Mac. Gemini is still your speech model.",
                "Cancelled — audio may have been received by api.example.com"),
            (.sent, .backup, DataBoundary.speechEmptyReplyReason(service: service),
                "Sent — Gemini returned no text; transcribed on this Mac. Gemini is still your speech model.",
                "Cancelled — audio sent to api.example.com"),
            (.sent, .cloud, nil, nil, "Cancelled — audio sent to api.example.com"),
        ]
        for (fate, textSource, reason, fallback, receipt) in cases {
            let audio = SpeechAudio(fate: fate, host: fate == .notSent ? nil : host, reason: reason,
                service: service, model: "gemini-transcribe-1", textSource: textSource)
            #expect(DataBoundary.speechFallbackNote(audio) == fallback)
            #expect(DataBoundary.speechCancelReceipt(audio) == receipt)
        }
    }

    @Test func pendingRequestsUseTheSameBadgesAsHistory() {
        #expect(DataBoundary(answering: false, redacted: false, contextCategories: ["app", "preceding text"]).badges
            == ["Cloud rewrite", "App shared", "Preceding text shared"])
        #expect(DataBoundary(answering: true, redacted: true, contextCategories: []).badges
            == ["Cloud answer", "Best-effort redaction"])
    }

    @Test func modeLabelsDistinguishTextProcessingFromAgentDelivery() {
        var mode = Mode.direct
        #expect(DataBoundary(mode: mode).modeListLabel == "On this Mac")
        mode.output = .agent
        #expect(DataBoundary(mode: mode).modeListLabel == "Sends to agent")
        mode.aiRewrite = .init(connection: "service", prompt: "test")
        #expect(DataBoundary(mode: mode).modeListLabel == "Cloud rewrite, sends to agent")
        mode.output = .cursor
        #expect(DataBoundary(mode: mode).modeListLabel == "Cloud rewrite")
        mode.output = .speak
        mode.commands.privacy = true
        let answer = DataBoundary(mode: mode)
        #expect(answer.modeListLabel == "Cloud answer")
        #expect(answer.badges == ["Cloud answer", "Best-effort redaction"])
    }

    @Test func modesWithoutARewriteStopClaimingOnThisMacWhileSpeechGoesToTheCloud() {
        var mode = Mode.direct
        #expect(DataBoundary(mode: mode, cloudSpeech: false).modeListLabel == "On this Mac")
        #expect(DataBoundary(mode: mode, cloudSpeech: true).modeListLabel == "No cloud rewrite")
        #expect(DataBoundary(mode: mode, cloudSpeech: false).templateRunsLabel == "On this Mac")
        #expect(DataBoundary(mode: mode, cloudSpeech: true).templateRunsLabel == "No cloud rewrite")
        mode.output = .agent
        #expect(DataBoundary(mode: mode, cloudSpeech: true).modeListLabel == "Sends to agent")
        mode.aiRewrite = .init(connection: "service", prompt: "test")
        #expect(DataBoundary(mode: mode, cloudSpeech: true).modeListLabel == "Cloud rewrite, sends to agent")
        #expect(DataBoundary(mode: mode, cloudSpeech: true).templateRunsLabel == "Needs an AI service")
        mode.output = .cursor
        #expect(DataBoundary(mode: mode, cloudSpeech: true).modeListLabel == "Cloud rewrite")
    }
}
