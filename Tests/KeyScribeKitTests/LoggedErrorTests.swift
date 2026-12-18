import Foundation
import KeyScribeKit
import Testing

struct LoggedErrorTests {
    private enum EngineFailure: Error {
        case rejected
        case answered(String)
    }

    @Test func aSwiftErrorNamesItsTypeAndCaseWithoutItsPayload() {
        let kind = LoggedError.kind(EngineFailure.answered("meet me at the bank at noon"))
        #expect(kind.contains("EngineFailure"))
        #expect(!kind.contains("bank"))
        #expect(kind != LoggedError.kind(EngineFailure.rejected))
    }

    @Test func aFoundationErrorNamesItsDomainAndCodeWithoutItsDescription() {
        let error = NSError(domain: "com.example.speech", code: 7, userInfo: [NSLocalizedDescriptionKey: "heard: open the door"])
        #expect(LoggedError.kind(error) == "com.example.speech 7")
        #expect(LoggedError.kind(URLError(.timedOut)) == "\(NSURLErrorDomain) \(URLError.Code.timedOut.rawValue)")
    }
}
