import Foundation
import Testing
@testable import KeyScribeKit

struct RewriteRecordTests {
    enum Outcome: CaseIterable {
        case unfinished, used, fellBack, cutOff, skippedByUser, skippedAtLimit

        var ending: RewriteRecord.Ending {
            switch self {
            case .unfinished: .unfinished
            case .used: .used(received: "reply", reasoning: .init(kind: .off))
            case .fellBack: .fellBack(reason: "Unavailable", received: nil, cutOff: false)
            case .cutOff: .fellBack(reason: "Too long", received: "partial", cutOff: true)
            case .skippedByUser: .skippedByUser(afterMs: 1200)
            case .skippedAtLimit: .skippedAtLimit
            }
        }
    }

    private let connection = Connection(id: "c", name: "Service", provider: .gemini, model: "m", keyRef: "k")

    @Test(arguments: Outcome.allCases, Outcome.allCases)
    func onlyTheFirstTerminalEndingSettles(_ first: Outcome, _ second: Outcome) {
        var record = RewriteRecord(connection: connection, redaction: false, issuedTokenCount: 0)
        #expect(record.settle(first.ending) == (first != .unfinished))
        #expect(record.settle(second.ending) == (first == .unfinished && second != .unfinished))
        #expect(record.ending == (first == .unfinished ? second : first).ending)
    }

    @Test(arguments: Outcome.allCases, [true, false])
    func readersDeriveTheirValuesFromTheEndingAndRequest(_ outcome: Outcome, requested: Bool) {
        var record = RewriteRecord(connection: connection, redaction: true, issuedTokenCount: 2)
        if requested { record.request = .init(contextCategories: [], prompt: "prompt", startedAt: .now()) }
        _ = record.settle(outcome.ending)
        let expected: (UsageTake.Rewrite.Result, Bool, String?, String?, Double?) = switch outcome {
        case .unfinished: (.unfinished, false, nil, nil, nil)
        case .used: (.used, false, nil, nil, nil)
        case .fellBack: (.fellBack, true, "Unavailable", "Unavailable", nil)
        case .cutOff: (.fellBack, true, "Too long", "Too long", nil)
        case .skippedByUser: (.skipped, true, nil, "skipped by the user", 1200)
        case .skippedAtLimit:
            (.skipped, true, "The recording limit stopped this dictation, so the rewrite was skipped.", "recording limit", nil)
        }
        #expect(record.usageResult == expected.0)
        #expect(record.keptLocalText == expected.1)
        #expect(record.historyReason == expected.2)
        #expect(record.diagnosticsReason == expected.3)
        #expect(record.skippedAfterMs == expected.4)
        #expect(record.cloudInvolved == requested)
        #expect(record.skippedAtLimit == (outcome == .skippedAtLimit))
        #expect(record.cutOff == (outcome == .cutOff))
        #expect(record.reasoning == (outcome == .used ? .init(kind: .off) : nil))
        #expect(record.received == (outcome == .used ? "reply" : outcome == .cutOff ? "partial" : nil))
    }
}
