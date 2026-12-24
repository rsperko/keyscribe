import Foundation
import Testing
@testable import KeyScribeKit

struct ModeConnectionTests {
    private let connections = ConnectionSet(connections: [
        Connection(id: "fast", name: "Fast", provider: .gemini, model: "m", keyRef: "keyscribe.llm.fast"),
        Connection(id: "speech", name: "Speech", provider: .openai, model: " ", keyRef: "keyscribe.llm.speech"),
    ])

    private func mode(connection: String?) -> Mode {
        var mode = Mode(id: "m", name: "M")
        mode.aiRewrite = connection.map { Mode.AIRewrite(connection: $0, prompt: "p") }
        return mode
    }

    @Test(arguments: [
        (nil, nil), ("fast", nil), ("", .notChosen), ("gone", .missing), ("speech", .noModel),
    ] as [(String?, Mode.RewriteServiceIssue?)])
    func aRewriteNeedsAServiceWithARewriteModel(connection: String?, issue: Mode.RewriteServiceIssue?) {
        #expect(mode(connection: connection).rewriteServiceIssue(in: connections.connections) == issue)
    }
}
