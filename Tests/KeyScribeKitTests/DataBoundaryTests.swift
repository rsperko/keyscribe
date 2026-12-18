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
            #expect(boundary.speechLabel == "On-device")
            entry.engine = "Example model"
            #expect(DataBoundary(history: entry).speechLabel == "On-device · Example model")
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
}
