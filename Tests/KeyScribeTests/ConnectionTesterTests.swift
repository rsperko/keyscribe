import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

private struct FakeClient: LLMClient {
    let result: Result<String, Error>
    func complete(system: String, user: String, connection: Connection) async throws -> String {
        try result.get()
    }
}

private struct ReportingClient: LLMClient {
    let outcome: ReasoningOutcome?
    func complete(system: String, user: String, connection: Connection) async throws -> String { "OK" }
    func reasoningOutcome(for connection: Connection) async -> ReasoningOutcome? { outcome }
}

private struct BlockingClient: LLMClient {
    let result: Result<String, Error>
    let gate: Signal
    func complete(system: String, user: String, connection: Connection) async throws -> String {
        await gate.wait()
        return try result.get()
    }
}

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [Connection] = []
    var connections: [Connection] { lock.withLock { seen } }
    func record(_ connection: Connection) { lock.withLock { seen.append(connection) } }
}

private final class CallCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

private final class KeyRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String?] = []
    var keys: [String?] { lock.withLock { seen } }
    func record(_ key: String?) { lock.withLock { seen.append(key) } }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@MainActor
@Suite(.serialized)
struct ConnectionTesterTests {
    private let connection = Connection(
        id: "c", name: "C", provider: .openai, model: "m", keyRef: "k")

    @Test func aRefusedConnectionReportsAdviceUnchanged() async {
        StubURLProtocol.handler = { _ in throw URLError(.cannotConnectToHost) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let advice = "Start the proxy, then try again."
        let client = HTTPLLMClient(session: URLSession(configuration: config), keyProvider: { _ in .absent },
                                   connectionFailureAdvice: { _ in advice })
        let connection = Connection(
            id: "proxy", name: "Proxy", provider: .openaiCompatible, model: "route", keyRef: "k",
            baseUrl: "https://proxy.example.com/v1", authMethod: Connection.AuthMethod.none)
        let tester = ConnectionTester(client: client, listModels: { _, _ in
            Issue.record("A refused connection is not a refused model")
            return nil
        })
        #expect(await tester.test(connection) == .failed(advice))
    }

    @Test func passesWhenClientReplies() async {
        let tester = ConnectionTester(client: FakeClient(result: .success("OK")))
        #expect(await tester.test(connection) == .passed)
    }

    @Test func aPassedTestReportsWhereReasoningLanded() async {
        let tester = ConnectionTester(client: ReportingClient(outcome: ReasoningOutcome(kind: .lowestAccepted, level: "low")))
        #expect(await tester.test(connection) == .passed)
        #expect(await tester.reasoningSummary(for: connection) == "Reasoning: Low — the lowest this model accepts")
        #expect(await ConnectionTester(client: ReportingClient(outcome: nil)).reasoningSummary(for: connection) == nil)
    }

    @Test func failureCarriesTheProviderMessage() async {
        let tester = ConnectionTester(client: FakeClient(result: .failure(ProviderTransportError.http(401, body: nil))))
        #expect(await tester.test(connection) == .failed("The model service returned an error (401)."))
    }

    @Test func endpoint404ExplainsTheNextActionWithoutProtocolDetails() async {
        let compat = Connection(
            id: "c", name: "C", provider: .openaiCompatible, model: "m", keyRef: "k",
            baseUrl: "http://127.0.0.1:11234/v1")
        let tester = ConnectionTester(client: FakeClient(result: .failure(ProviderTransportError.http(404, body: nil))))
        guard case .failed(let message) = await tester.test(compat) else {
            Issue.record("expected a 404 to be a failure")
            return
        }
        #expect(message.contains("Check the Base URL"))
        #expect(!message.contains("API"))
        #expect(!message.contains("/chat/completions"))
    }

    @Test func modelNotFound404PointsAtTheModelID() async {
        let compat = Connection(
            id: "c", name: "C", provider: .openaiCompatible, model: "bogus-model", keyRef: "k",
            baseUrl: "http://127.0.0.1:11234/v1")
        let body = #"{"error":{"message":"The model `bogus-model` does not exist","type":"invalid_request_error","param":null,"code":"model_not_found"}}"#
        let tester = ConnectionTester(
            client: FakeClient(result: .failure(ProviderTransportError.http(404, body: body))), listModels: { _, _ in ["other-model"] })
        guard case .failed(let message) = await tester.test(compat) else {
            Issue.record("expected a 404 to be a failure")
            return
        }
        #expect(message.contains("Model ID"))
        #expect(message.contains("bogus-model"))
        #expect(!message.contains("Base URL"))
    }

    @Test func aFailureTheModelCannotCauseLeavesTheModelOut() async {
        let failures: [Error] = [
            ProviderTransportError.http(401, body: nil), ProviderTransportError.http(403, body: nil),
            ProviderTransportError.http(500, body: nil), ProviderTransportError.missingKey("k"), URLError(.cannotConnectToHost),
        ]
        for error in failures {
            guard case .failed(let message) = await ConnectionTester(client: FakeClient(result: .failure(error)), listModels: { _, _ in nil }).test(connection) else {
                Issue.record("expected \(error) to fail")
                continue
            }
            #expect(!message.contains("“m”"), "\(message)")
        }
    }

    @Test func theModelSentenceFollowsAProviderMessageWithoutClosingPunctuation() async {
        let body = "Invalid request"
        let tester = ConnectionTester(client: FakeClient(result: .failure(ProviderTransportError.http(400, body: body))), listModels: { _, _ in nil })
        guard case .failed(let message) = await tester.test(connection) else {
            Issue.record("expected a 400 to fail")
            return
        }
        #expect(message.hasSuffix("Invalid request. The test used the model “m”."), "\(message)")
    }

    @Test func aModelTheServerListsButRefusesSaysTheListOfferedIt() async {
        let compat = Connection(
            id: "c", name: "C", provider: .openaiCompatible, model: "model-x", keyRef: "k", baseUrl: "http://127.0.0.1:11234/v1")
        let body = #"{"error":{"message":"no such model","code":"model_not_found"}}"#
        let asked = Asked()
        let tester = ConnectionTester(
            client: FakeClient(result: .failure(ProviderTransportError.http(404, body: body))),
            listModels: { connection, _ in asked.record(connection); return ["model-x", "vendor/model-x"] })
        #expect(await tester.test(compat) == .failed(
            "The service lists “model-x” among its models but refused to run it. Some services expect another form of the ID, such as one with a provider name in front. Check the service's documentation for the ID to use."))
        #expect(asked.connections == [compat])
    }

    @Test func whenTheListCannotBeReadARefusedModelKeepsTheMissingModelMessage() async {
        let compat = Connection(
            id: "c", name: "C", provider: .openaiCompatible, model: "model-x", keyRef: "k", baseUrl: "http://127.0.0.1:11234/v1")
        let body = #"{"error":{"message":"no such model","code":"model_not_found"}}"#
        let tester = ConnectionTester(
            client: FakeClient(result: .failure(ProviderTransportError.http(404, body: body))), listModels: { _, _ in nil })
        guard case .failed(let message) = await tester.test(compat) else {
            Issue.record("expected a 404 to be a failure")
            return
        }
        #expect(message.hasPrefix("The service could not find the model “model-x”."))
    }

    @Test func otherFailuresNeverAskForTheModelList() async {
        let compat = Connection(
            id: "c", name: "C", provider: .openaiCompatible, model: "model-x", keyRef: "k", baseUrl: "http://127.0.0.1:11234/v1")
        let asked = Asked()
        for error in [ProviderTransportError.http(401, body: nil), .http(404, body: nil), .http(500, body: nil)] {
            _ = await ConnectionTester(client: FakeClient(result: .failure(error)), listModels: { connection, _ in asked.record(connection); return [] }).test(compat)
        }
        #expect(asked.connections.isEmpty)
    }

    @Test func nonChatCompletionsStatusKeepsTheGenericMessage() async {
        let compat = Connection(
            id: "c", name: "C", provider: .openaiCompatible, model: "m", keyRef: "k",
            baseUrl: "http://127.0.0.1:11234/v1")
        let tester = ConnectionTester(client: FakeClient(result: .failure(ProviderTransportError.http(500, body: nil))))
        #expect(await tester.test(compat) == .failed("The model service returned an error (500)."))
    }

    @Test func emptyReplyIsFailure() async {
        let tester = ConnectionTester(client: FakeClient(result: .success("   \n")))
        #expect(await tester.test(connection) == .failed("The model service returned an empty response. The test used the model “m”."))
    }

    @Test func aFailureTheModelCouldCauseNamesTheModelOnce() async {
        let compat = Connection(
            id: "c", name: "C", provider: .openaiCompatible, model: "vendor/model-x", keyRef: "k",
            baseUrl: "http://127.0.0.1:11234/v1")
        let missing = #"{"error":{"message":"no such model","code":"model_not_found"}}"#
        for error in [ProviderTransportError.http(400, body: nil), .http(404, body: nil), .http(404, body: missing), .http(422, body: nil)] {
            guard case .failed(let message) = await ConnectionTester(client: FakeClient(result: .failure(error)), listModels: { _, _ in nil }).test(compat) else {
                Issue.record("expected \(error) to fail")
                continue
            }
            #expect(message.components(separatedBy: "“vendor/model-x”").count == 2, "\(message)")
        }
    }

    @Test func openAICompatibleConnectionCanTestWithoutAnAPIKey() async {
        StubURLProtocol.handler = { request in
            #expect(request.url?.absoluteString == "http://127.0.0.1:11234/v1/chat/completions")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let body = #"{"choices":[{"message":{"content":"OK"}}]}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let client = HTTPLLMClient(session: URLSession(configuration: config), keyProvider: { _ in .absent })
        let tester = ConnectionTester(client: client)
        let connection = Connection(
            id: "local", name: "Local", provider: .openaiCompatible,
            model: "qwen", keyRef: "k", baseUrl: "http://127.0.0.1:11234/v1")

        #expect(await tester.test(connection) == .passed)
    }

    @Test func aTestWithAKeyInHandSendsThatKeyAndNeverReadsTheKeychain() async {
        StubURLProtocol.handler = { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer typed-key")
            let body = #"{"choices":[{"message":{"content":"OK"}}]}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let client = HTTPLLMClient(session: URLSession(configuration: config), keyProvider: { _ in .denied(status: -128) })
        let tester = ConnectionTester(client: client)
        let connection = Connection(
            id: "local", name: "Local", provider: .openaiCompatible,
            model: "qwen", keyRef: "k", baseUrl: "http://127.0.0.1:11234/v1")

        #expect(await tester.test(connection, apiKey: "typed-key") == .passed)
    }

    @Test func aMissingModelIsCheckedAgainstTheListWithTheKeyInHand() async {
        StubURLProtocol.handler = { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer typed-key")
            let body = #"{"error":{"message":"The model `qwen` does not exist","type":"invalid_request_error","param":null,"code":"model_not_found"}}"#
            return (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let keychainRead = CallCount()
        let client = HTTPLLMClient(
            session: URLSession(configuration: config), keyProvider: { _ in keychainRead.add(); return .absent })
        let listedWith = KeyRecorder()
        let tester = ConnectionTester(client: client, listModels: { _, key in listedWith.record(key); return ["qwen"] })
        let connection = Connection(
            id: "local", name: "Local", provider: .openaiCompatible,
            model: "qwen", keyRef: "k", baseUrl: "http://127.0.0.1:11234/v1")

        #expect(await tester.test(connection, apiKey: "typed-key") == .failed(ConnectionTester.listedButRefused("qwen")))
        #expect(listedWith.keys == ["typed-key"])
        #expect(keychainRead.value == 0)
    }

    @Test func aKeyInHandThatTheClientCannotUseFailsInsteadOfTestingWithoutIt() async {
        let tester = ConnectionTester(client: FakeClient(result: .success("OK")), listModels: { _, _ in nil })
        let connection = Connection(
            id: "local", name: "Local", provider: .openaiCompatible,
            model: "qwen", keyRef: "k", baseUrl: "http://127.0.0.1:11234/v1")

        guard case .failed = await tester.test(connection, apiKey: "typed-key") else {
            Issue.record("expected a failure"); return
        }
    }

    @Test func openAICompatibleNoAuthDoesNotSendStoredKey() async {
        StubURLProtocol.handler = { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let body = #"{"choices":[{"message":{"content":"OK"}}]}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let client = HTTPLLMClient(session: URLSession(configuration: config), keyProvider: { _ in .found("stored-key") })
        let tester = ConnectionTester(client: client)
        let connection = Connection(
            id: "local", name: "Local", provider: .openaiCompatible,
            model: "qwen", keyRef: "k", baseUrl: "http://127.0.0.1:11234/v1",
            authMethod: Connection.AuthMethod.none)

        #expect(await tester.test(connection) == .passed)
    }

    @Test func openAICompatibleUsesTokenCommandAsBearerToken() async {
        StubURLProtocol.handler = { request in
            #expect(request.url?.absoluteString == "http://127.0.0.1:11234/v1/chat/completions")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fresh-token")
            let body = #"{"choices":[{"message":{"content":"OK"}}]}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let client = HTTPLLMClient(
            session: URLSession(configuration: config),
            keyProvider: { _ in .found("stale-token") },
            tokenCommandRunner: { command in
                #expect(command == "print-token")
                return "fresh-token\n"
            },
            tokenCache: TokenCommandCache())
        let tester = ConnectionTester(client: client)
        let connection = Connection(
            id: "local", name: "Local", provider: .openaiCompatible,
            model: "qwen", keyRef: "k", baseUrl: "http://127.0.0.1:11234/v1",
            tokenCommand: "print-token")

        #expect(await tester.test(connection) == .passed)
    }

    @Test func hostedProviderWithoutAKeyThrowsMissingKeyAndNeverHitsTheNetwork() async {
        StubURLProtocol.handler = { _ in
            Issue.record("hosted provider must not reach the network without a key")
            throw URLError(.badServerResponse)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let client = HTTPLLMClient(session: URLSession(configuration: config), keyProvider: { _ in .absent })
        let connection = Connection(
            id: "openai", name: "OpenAI", provider: .openai, model: "gpt-4o-mini", keyRef: "k")

        await #expect(throws: ProviderTransportError.self) {
            _ = try await client.complete(system: "s", user: "u", connection: connection)
        }
    }
}

@MainActor
struct AIServiceTestStateTests {
    private func tempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-ai-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private func seedConnection(_ model: AIServiceSettingsModel, in dir: URL, id: String = "new-ai-service") -> Connection {
        let conn = Connection(
            id: id, name: "New AI Service", provider: .openai,
            model: "gpt-5.6-luna", keyRef: "keyscribe.llm.\(id)")
        let repo = ConfigRepository(supportDir: dir, config: ConfigCache(supportDir: dir))
        try! repo.upsertConnection(conn)
        model.reload()
        model.selectedID = id
        return conn
    }

    @Test func recordsPassThenClearsItOnEdit() async {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AIServiceSettingsModel(
            repository: ConfigRepository(supportDir: dir, config: ConfigCache(supportDir: dir)), permits: { _ in true },
            tester: ConnectionTester(client: FakeClient(result: .success("OK"))))
        seedConnection(model, in: dir)
        let connection = model.selected!

        model.test(connection)
        await model.testTask?.value
        #expect(model.testState(for: connection.id) == .passed)

        model.update(connection, apiKey: nil)
        #expect(model.testState(for: connection.id) == nil)
    }

    @Test func aPassingTestKeepsProtocolDiscoveryInternal() async {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AIServiceSettingsModel(
            repository: ConfigRepository(supportDir: dir, config: ConfigCache(supportDir: dir)), permits: { _ in true },
            tester: ConnectionTester(client: FakeClient(result: .success("OK"))))
        let connection = seedConnection(model, in: dir)
        #expect(connection.wireAPI == .auto)

        model.test(connection)
        await model.testTask?.value

        #expect(model.testState(for: connection.id) == .passed)
        #expect(ConnectionStore.loadOrDefault(supportDir: dir).connection(id: connection.id)?.wireAPI == .auto)
    }

    @Test func aStaleVerdictLandingAfterAPostTestEditIsDiscarded() async {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let gate = Signal()
        let model = AIServiceSettingsModel(
            repository: ConfigRepository(supportDir: dir, config: ConfigCache(supportDir: dir)), permits: { _ in true },
            tester: ConnectionTester(client: BlockingClient(
                result: .failure(ProviderTransportError.http(500, body: nil)), gate: gate)))
        seedConnection(model, in: dir)
        let connection = model.selected!

        model.test(connection)
        #expect(model.testState(for: connection.id) == .testing)
        model.update(connection, apiKey: nil)
        #expect(model.testState(for: connection.id) == nil)

        gate.fire()
        await model.testTask?.value

        #expect(model.testState(for: connection.id) == nil)
        #expect(model.failedTestIds.isEmpty)
    }

    @Test func aStaleVerdictDoesNotAttachToANewConnectionReusingADeletedId() async {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let gate = Signal()
        let model = AIServiceSettingsModel(
            repository: ConfigRepository(supportDir: dir, config: ConfigCache(supportDir: dir)), permits: { _ in true },
            tester: ConnectionTester(client: BlockingClient(
                result: .failure(ProviderTransportError.http(500, body: nil)), gate: gate)))
        seedConnection(model, in: dir)
        let deleted = model.selected!

        model.test(deleted)
        model.delete(deleted)
        seedConnection(model, in: dir)
        let recreated = model.selected!
        #expect(recreated.id == deleted.id)

        gate.fire()
        await model.testTask?.value

        #expect(model.testState(for: recreated.id) == nil)
        #expect(model.failedTestIds.isEmpty)
    }

    @Test func dependentModeNamesListsOnlyModesWiredToTheConnection() async {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repository = ConfigRepository(supportDir: dir, config: ConfigCache(supportDir: dir))
        let model = AIServiceSettingsModel(
            repository: repository, permits: { _ in true },
            tester: ConnectionTester(client: FakeClient(result: .success("OK"))))
        seedConnection(model, in: dir)
        let connection = model.selected!

        var email = Mode(id: "email", name: "Email")
        email.aiRewrite = .init(connection: connection.id, prompt: "rewrite")
        var polish = Mode(id: "polish", name: "Polish")
        polish.aiRewrite = .init(connection: connection.id, prompt: "rewrite")
        var plain = Mode(id: "plain", name: "Plain")
        plain.aiRewrite = .init(connection: "other", prompt: "rewrite")
        for mode in [email, polish, plain] { try? repository.writeMode(mode) }
        model.reload()

        let names = Set(model.dependentModeNames(of: connection))
        #expect(names == ["Email", "Polish"])
    }

    @Test func fetchingModelsStoresSuggestionsAndUpdatesBlankModel() async {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AIServiceSettingsModel(
            repository: ConfigRepository(supportDir: dir, config: ConfigCache(supportDir: dir)), permits: { _ in true },
            tester: ConnectionTester(client: FakeClient(result: .success("OK"))),
            listModels: { connection, apiKey in
                #expect(connection.provider == .openaiCompatible)
                #expect(connection.baseUrl == "http://127.0.0.1:11234/v1")
                #expect(apiKey == "secret")
                return ["qwen3", "llama"]
            })
        seedConnection(model, in: dir)
        var connection = model.selected!
        connection.provider = .openaiCompatible
        connection.model = ""
        connection.baseUrl = "http://127.0.0.1:11234/v1"
        model.update(connection, apiKey: nil)

        await model.fetchModels(for: connection, apiKey: "secret")
        let updated = model.selected!

        #expect(model.modelSuggestions(for: connection.id) == ["qwen3", "llama"])
        #expect(updated.model == "qwen3")
        #expect(model.modelDiscoveryState(for: connection.id) == .loaded)
    }
}
