import Foundation
import Testing
@testable import KeyScribeKit

private let connection = Connection(
    id: "local", name: "Local", provider: .openaiCompatible, model: "qwen", keyRef: "keyscribe.llm.local",
    baseUrl: "http://127.0.0.1:11234/v1/", params: .init(temperature: 0.2, maxTokens: 512))

private func object(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

struct PromptRunnerArgumentsTests {
    @Test func parsesARunWithEveryFlag() throws {
        let args = try PromptRunnerArguments.parse([
            "--connection", "omlx", "run", "--inputs", "in.json", "--variant", "baseline",
            "--stage", "shipped", "--out", "dir", "--reply", "reply.txt",
        ])
        #expect(args == PromptRunnerArguments(
            connectionId: "omlx", action: .run, inputs: "in.json", variant: "baseline", stage: .shipped,
            out: "dir", reply: "reply.txt"))
    }

    @Test func rejectsIncompleteOrUnknownInvocations() {
        let base = ["render", "--inputs", "i", "--variant", "baseline", "--stage", "raw", "--out", "o"]
        #expect(throws: PromptRunnerError.self) { try PromptRunnerArguments.parse(Array(base.dropLast(2))) }
        #expect(throws: PromptRunnerError.self) { try PromptRunnerArguments.parse(base + ["--reply", "r"]) }
        #expect(throws: PromptRunnerError.self) { try PromptRunnerArguments.parse(base + ["--temperature", "0"]) }
        #expect(throws: PromptRunnerError.self) { try PromptRunnerArguments.parse(base + ["run"]) }
        #expect(throws: PromptRunnerError.self) {
            try PromptRunnerArguments.parse(base.map { $0 == "raw" ? "cleaned" : $0 })
        }
        #expect((try? PromptRunnerArguments.parse(base)) != nil)
    }
}

struct PromptRunnerTests {
    private static let inputs = Data("""
    {"case": "c1", "task": "Clean it up.",
     "inputs": {"transcript": "hi maria thanks", "modePrompt": "Polish.", "screenTerms": ["Maria"],
                "tokens": [], "locale": "en-GB", "field": {"singleLine": true}, "appName": "Mail",
                "precedingText": "Dear Maria,", "selectedText": "x", "userName": "Sam",
                "currentDateTime": "Monday"},
     "checks": {"mustContain": ["Maria"], "mustNotContain": ["um"], "regexAbsent": ["\\\\n"],
                "reference": "Hi Maria, thanks.", "maxWer": 0.5}}
    """.utf8)

    @Test func decodesEveryBuilderInputAndCheck() throws {
        let c = try PromptRunner.decodeCase(Self.inputs)
        #expect(c == RewriteEvalCase(
            id: "c1", tags: [], modePrompt: "Polish.", transcript: "hi maria thanks", screenTerms: ["Maria"],
            tokens: [], locale: "en-GB", fieldSingleLine: true, fieldPlainText: nil, appName: "Mail",
            precedingText: "Dear Maria,", selectedText: "x", userName: "Sam", currentDateTime: "Monday",
            checks: .init(mustContain: ["Maria"], mustNotContain: ["um"], regexAbsent: ["\\n"],
                          reference: "Hi Maria, thanks.", maxWer: 0.5)))
    }

    @Test func refusesUnknownOrMissingInputs() {
        let unknown = Data(#"{"inputs": {"transcript": "a", "modePrompt": "b", "context": "c"}}"#.utf8)
        let unknownCheck = Data(#"{"inputs": {"transcript": "a", "modePrompt": "b"}, "checks": {"mustContian": ["a"]}}"#.utf8)
        let unknownField = Data(#"{"inputs": {"transcript": "a", "modePrompt": "b", "field": {"multiLine": true}}}"#.utf8)
        let missing = Data(#"{"inputs": {"transcript": "a"}}"#.utf8)
        for data in [unknown, unknownCheck, unknownField, missing, Data("[]".utf8)] {
            #expect(throws: PromptRunnerError.self) { try PromptRunner.decodeCase(data) }
        }
    }

    @Test func buildsThroughTheEvalVariantsAndAppliesTheirTemperature() throws {
        let c = try PromptRunner.decodeCase(Self.inputs)
        let variant = try #require(RewriteEvalVariants.build(c, variant: "field-hint"))
        let built = try PromptRunner.build(c, variant: "field-hint", connection: connection)
        #expect(built.prompt == PromptAssembler.assemble(variant.inputs, options: variant.options))
        #expect(built.connection.params.temperature == 0.2)
        #expect(try PromptRunner.build(c, variant: "temp-0", connection: connection).connection.params.temperature == 0)
        #expect(throws: PromptRunnerError.unknownVariant("nope")) {
            try PromptRunner.build(c, variant: "nope", connection: connection)
        }
    }

    @Test func shippedStageUnwrapsAContentEchoAndRawKeepsIt() throws {
        let c = try PromptRunner.decodeCase(Self.inputs)
        let echo = "<content>Hi Maria, thanks.</content>"
        #expect(PromptRunner.staged(echo, stage: .raw, for: c) == echo)
        #expect(PromptRunner.staged(echo, stage: .shipped, for: c) == "Hi Maria, thanks.")
    }

    @Test func checksAreAllPassedExactlyWhenEveryCheckPassed() throws {
        let failing = try object(PromptRunner.checksJSON([
            .init(kind: .nonEmpty, passed: true), .init(kind: .mustContain, passed: false, detail: "Maria"),
        ]))
        #expect(failing["all"] as? Bool == false)
        let checks = try #require(failing["checks"] as? [[String: Any]])
        #expect(checks.map { $0["name"] as? String } == ["nonEmpty", "mustContain"])
        #expect(checks.map { $0["passed"] as? Bool } == [true, false])
        #expect(try object(PromptRunner.checksJSON([]))["all"] as? Bool == true)
    }

    @Test func requestAndSettingsAreStableEchoTheFlagsAndCarryNoKey() throws {
        let c = try PromptRunner.decodeCase(Self.inputs)
        let built = try PromptRunner.build(c, variant: "baseline", connection: connection)
        let request = PromptRunner.requestJSON(built)
        #expect(request == PromptRunner.requestJSON(try PromptRunner.build(c, variant: "baseline", connection: connection)))
        let messages = try #require(try object(request)["messages"] as? [[String: String]])
        #expect(messages == [
            ["role": "system", "content": built.prompt.system], ["role": "user", "content": built.prompt.user],
        ])
        let settingsData = PromptRunner.settingsJSON(built, variant: "baseline", stage: .shipped, resolvedModel: "qwen-4bit")
        let settings = try object(settingsData)
        let requested = try #require(settings["requested"] as? [String: Any])
        #expect(requested["variant"] as? String == "baseline")
        #expect(requested["stage"] as? String == "shipped")
        #expect(requested["model"] as? String == "qwen")
        #expect(requested["endpoint"] as? String == "http://127.0.0.1:11234/v1")
        #expect(requested["temperature"] as? Double == 0.2)
        #expect((settings["resolved"] as? [String: Any])?["model"] as? String == "qwen-4bit")
        for data in [request, settingsData] {
            let text = String(decoding: data, as: UTF8.self)
            #expect(text.contains(/"temperature" : 0.2\b(?!\d)/))
            #expect(!text.contains(connection.keyRef))
        }
    }
}
