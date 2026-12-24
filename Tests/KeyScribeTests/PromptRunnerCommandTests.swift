import Foundation
import Testing
@testable import KeyScribeApp

struct PromptRunnerCommandTests {
    @Test func providerFailuresRetainTheirTransportPrefix() {
        let url = URL(string: "https://proxy.example.com/v1/chat/completions")!
        #expect(PromptRunnerCommand.client.connectionFailureAdvice(url) == nil)
        #expect(PromptRunnerCommand.providerFailure(URLError(.cannotConnectToHost)).hasPrefix("ECONNREFUSED"))
    }
}
