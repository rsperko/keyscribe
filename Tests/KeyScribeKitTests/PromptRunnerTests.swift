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
    @Test func anOutFolderHoldingAnyEarlierOutputOrNotAFolderIsRefusedAndLeftAlone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("prompt-runner-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(PromptRunner.outFolderProblem(root) == nil)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: root.appendingPathComponent("notes.txt"))
        #expect(PromptRunner.outFolderProblem(root) == nil)
        for name in PromptRunner.outputFiles {
            let folder = root.appendingPathComponent(name.replacingOccurrences(of: ".", with: "-"))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent(name).path, withDestinationPath: "/nonexistent")
            #expect(PromptRunner.outFolderProblem(folder)?.contains(name) == true)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: folder.appendingPathComponent(name).path) == "/nonexistent")
        }
        #expect(PromptRunner.outFolderProblem(root.appendingPathComponent("notes.txt"))?.contains("is not a folder") == true)
        let dangling = root.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(atPath: dangling.path, withDestinationPath: "/nonexistent")
        #expect(PromptRunner.outFolderProblem(dangling)?.contains("is not a folder") == true)
        let linked = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: root.appendingPathComponent("empty").path)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        #expect(PromptRunner.outFolderProblem(linked) == nil)
    }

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

    @Test func decodesAndBuildsAnswerCases() throws {
        let data = Data(#"{"inputs": {"transcript": "The date is Friday.", "modePrompt": "Answer aloud.", "request": "What day?"}, "checks": {"regexPresent": ["Friday"], "maxSentences": 1}}"#.utf8)
        let c = try PromptRunner.decodeCase(data)
        #expect(c.request == "What day?")
        #expect(c.checks.regexPresent == ["Friday"])
        #expect(c.checks.maxSentences == 1)
        for variant in RewriteEvalVariants.all {
            let built = try #require(RewriteEvalVariants.build(c, variant: variant.id))
            #expect(built.inputs.reply == .answer)
            #expect(built.inputs.dictatedInstructions == "What day?")
            #expect(built.inputs.content == "The date is Friday.")
            #expect(built.options.answerRules == (variant.id == "answer-rules"))
        }
        let invalid = Data(#"{"inputs": {"transcript": "a", "modePrompt": "b"}, "checks": {"regexPresent": ["["]}}"#.utf8)
        #expect(throws: PromptRunnerError.badInputs("checks.regexPresent[0] does not compile")) {
            try PromptRunner.decodeCase(invalid)
        }
    }

    @Test func refusesUnknownOrMissingInputs() {
        let unknown = Data(#"{"inputs": {"transcript": "a", "modePrompt": "b", "context": "c"}}"#.utf8)
        let unknownCheck = Data(#"{"inputs": {"transcript": "a", "modePrompt": "b"}, "checks": {"mustContian": ["a"]}}"#.utf8)
        let unknownField = Data(#"{"inputs": {"transcript": "a", "modePrompt": "b", "field": {"multiLine": true}}}"#.utf8)
        let missing = Data(#"{"inputs": {"transcript": "a"}}"#.utf8)
        let badRegex = Data(#"{"inputs": {"transcript": "a", "modePrompt": "b"}, "checks": {"regexAbsent": ["["]}}"#.utf8)
        let loneBound = Data(#"{"inputs": {"transcript": "a", "modePrompt": "b"}, "checks": {"maxWer": 0.3}}"#.utf8)
        for data in [unknown, unknownCheck, unknownField, missing, badRegex, loneBound, Data("[]".utf8)] {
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

    @Test func requestBodyIsWrittenWithStableKeyOrder() throws {
        let one = try PromptRunner.requestJSON(body: Data(#"{"model": "m", "temperature": 0.2, "messages": []}"#.utf8))
        let other = try PromptRunner.requestJSON(body: Data(#"{"messages": [], "model": "m", "temperature": 0.2}"#.utf8))
        #expect(one == other)
        #expect(throws: PromptRunnerError.self) { try PromptRunner.requestJSON(body: Data("[]".utf8)) }
    }

    @Test func refusesToWriteAnEndpointThatCouldCarryASecret() throws {
        for base in ["https://proxy.example/v1?api_key=SECRET", "https://user:SECRET@proxy.example/v1"] {
            var leaky = connection
            leaky.baseUrl = base
            #expect(throws: PromptRunnerError.self) { try PromptRunner.endpoint(for: leaky) }
        }
        #expect(try PromptRunner.endpoint(for: Connection(
            id: "g", name: "G", provider: .gemini, model: "flash", keyRef: "k")) == "https://generativelanguage.googleapis.com/v1beta")
    }

    @Test func settingsAreTheSentRequestWithoutThePromptAndEchoTheFlags() throws {
        let c = try PromptRunner.decodeCase(Self.inputs)
        let built = try PromptRunner.build(c, variant: "baseline", connection: connection)
        let body = Data(#"{"model": "qwen", "max_tokens": 4096, "temperature": 0.2, "reasoning_effort": "none", "messages": [{"role": "user", "content": "hi maria"}]}"#.utf8)
        let settingsData = try PromptRunner.settingsJSON(
            built, body: body, variant: "baseline", stage: .shipped, resolvedModel: "qwen-4bit")
        let settings = try object(settingsData)
        let requested = try #require(settings["requested"] as? [String: Any])
        #expect(requested["variant"] as? String == "baseline")
        #expect(requested["stage"] as? String == "shipped")
        #expect(requested["model"] as? String == "qwen")
        #expect(requested["endpoint"] as? String == "http://127.0.0.1:11234/v1")
        #expect(requested["max_tokens"] as? Int == 4096)
        #expect(requested["reasoning_effort"] as? String == "none")
        #expect(requested["messages"] == nil)
        #expect(requested["temperature"] as? Double == 0.2)
        #expect((settings["resolved"] as? [String: Any])?["model"] as? String == "qwen-4bit")
        let text = String(decoding: settingsData, as: UTF8.self)
        #expect(text.contains(/"temperature" : 0.2\b(?!\d)/))
        #expect(!text.contains(connection.keyRef))
        #expect(!text.contains("hi maria"))
    }

    @Test func geminiSettingsKeepItsGenerationConfigAndDropItsPrompt() throws {
        let c = try PromptRunner.decodeCase(Self.inputs)
        let gemini = Connection(id: "g", name: "G", provider: .gemini, model: "flash", keyRef: "k")
        let built = try PromptRunner.build(c, variant: "temp-0", connection: gemini)
        let body = Data(#"{"systemInstruction": {"parts": [{"text": "s"}]}, "contents": [{"role": "user", "parts": [{"text": "u"}]}], "generationConfig": {"maxOutputTokens": 8192, "temperature": 0, "thinkingConfig": {"thinkingLevel": "minimal"}}}"#.utf8)
        let requested = try #require(try object(PromptRunner.settingsJSON(
            built, body: body, variant: "temp-0", stage: .raw, resolvedModel: nil))["requested"] as? [String: Any])
        #expect(Set(requested.keys) == ["generationConfig", "service", "model", "endpoint", "wire_api", "variant", "stage"])
        let generation = try #require(requested["generationConfig"] as? [String: Any])
        #expect(generation["maxOutputTokens"] as? Int == 8192)
    }

    @Test func aRouterConstraintInTheBodySurvivesBesideTheService() throws {
        let c = try PromptRunner.decodeCase(Self.inputs)
        var router = connection
        router.baseUrl = "https://openrouter.ai/api/v1"
        let built = try PromptRunner.build(c, variant: "baseline", connection: router)
        for body in [
            #"{"model": "qwen", "messages": [], "reasoning": {"effort": "low"}, "provider": {"require_parameters": true}}"#,
            #"{"model": "qwen", "instructions": "s", "input": "u", "provider": {"require_parameters": true}}"#,
        ] {
            let requested = try #require(try object(PromptRunner.settingsJSON(
                built, body: Data(body.utf8), variant: "baseline", stage: .raw, resolvedModel: nil))["requested"] as? [String: Any])
            #expect((requested["provider"] as? [String: Any])?["require_parameters"] as? Bool == true)
            #expect(requested["service"] as? String == "openai_compatible")
        }
    }

    @Test func anUncompilablePatternIsNamedByPositionNotQuoted() {
        let data = Data(#"{"inputs": {"transcript": "a", "modePrompt": "b"}, "checks": {"regexAbsent": ["ok", "HTTP 503("]}}"#.utf8)
        #expect(throws: PromptRunnerError.badInputs("checks.regexAbsent[1] does not compile")) {
            try PromptRunner.decodeCase(data)
        }
    }
}
