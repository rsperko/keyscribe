import Foundation
import KeyScribeKit
import Testing
import Synchronization
@testable import KeyScribeApp

private final class SpeechStubProtocol: URLProtocol, @unchecked Sendable {
    struct Seen: Sendable {
        let url: URL
        let method: String?
        let headers: [String: String]
        let body: Data
    }

    private struct State {
        var requests: [Seen] = []
        var stops = 0
        var status: Int?
        var reply = Data()
        var redirects = false
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()
    static var requests: [Seen] { lock.withLock { state.requests } }
    static var stops: Int { lock.withLock { state.stops } }

    static func reset(status: Int?, reply: String = "", redirects: Bool = false) {
        lock.withLock { state = State(status: status, reply: Data(reply.utf8), redirects: redirects) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                body.append(contentsOf: buffer[..<read])
            }
            stream.close()
        }
        let (status, reply, redirects) = Self.lock.withLock {
            Self.state.requests.append(Seen(url: url, method: request.httpMethod,
                                           headers: request.allHTTPHeaderFields ?? [:], body: body))
            return (Self.state.status, Self.state.reply, Self.state.redirects)
        }
        guard let status else { return }
        if redirects, url.lastPathComponent != "never" {
            let destination = url.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("never")
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                           headerFields: ["Location": destination.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        } else {
            let response = HTTPURLResponse(url: url, statusCode: redirects ? 200 : status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { Self.lock.withLock { Self.state.stops += 1 } }
}

@Suite(.serialized)
struct CloudSpeechUploaderTests {
    private let wav = WAVEncoding.pcm16([0, 1, -1], sampleRate: 16000)
    private let connection = Connection(id: "speech", name: "Speech", provider: .openaiCompatible,
                                        model: "", keyRef: "key", baseUrl: "https://speech.test/v1")

    private func uploader(onCredentialLookup: @escaping @Sendable () -> Void = {}) -> CloudSpeechUploader {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SpeechStubProtocol.self]
        return CloudSpeechUploader(
            session: URLSession(configuration: config), keyProvider: { _ in
                onCredentialLookup()
                return .found("test-auth")
            }, tokenCommandRunner: { _ in
                onCredentialLookup()
                return "test-token"
            }, tokenCache: TokenCommandCache(), isOnline: { true })
    }

    @Test func anUnknownOrUnsatisfiedPathIsOffline() {
        let path = CloudSpeechPathStatus()
        #expect(!path.isOnline)
        path.update(.unsatisfied)
        #expect(!path.isOnline)
        path.update(.requiresConnection)
        #expect(path.isOnline)
        path.update(.satisfied)
        #expect(path.isOnline)
    }

    @Test func preconnectUsesAnEmptyUnauthenticatedHEADToTheOriginAndRefusesRedirects() async throws {
        SpeechStubProtocol.reset(status: 302, redirects: true)
        let lookups = Mutex(0)
        let client = uploader(onCredentialLookup: { lookups.withLock { $0 += 1 } })
        var connection = connection
        connection.baseUrl = "https://speech.test:8443/proxy/v1"
        connection.authMethod = .tokenCommand
        connection.tokenCommand = "test-command"
        await client.preconnect(connection: connection)
        #expect(lookups.withLock { $0 } == 0)
        let seen = try #require(SpeechStubProtocol.requests.first)
        #expect(SpeechStubProtocol.requests.count == 1)
        #expect(seen.url.host == "speech.test")
        #expect(seen.url.port == 8443)
        #expect(seen.url.path.isEmpty || seen.url.path == "/")
        #expect(seen.method == "HEAD")
        #expect(seen.body.isEmpty)
        #expect(!seen.headers.keys.contains { $0.lowercased() == "authorization" })
        #expect(!seen.headers.keys.contains { $0.lowercased() == "x-goog-api-key" })
    }

    @Test func openAIPostsMultipartWithPCM16AndBearerAuth() async throws {
        SpeechStubProtocol.reset(status: 200, reply: #"{"text":"heard"}"#)
        let client = uploader()
        let key = try await client.credential(for: connection)
        #expect(try await client.transcribe(wav: wav, connection: connection, model: "speech-model",
                                            credential: key, deadline: .seconds(20)) == "heard")
        let seen = try #require(SpeechStubProtocol.requests.first)
        #expect(SpeechStubProtocol.requests.count == 1)
        #expect(seen.method == "POST")
        #expect(seen.url.absoluteString == "https://speech.test/v1/audio/transcriptions")
        #expect(seen.headers["Authorization"] == "Bearer test-auth")
        #expect(seen.headers["Content-Type"]?.hasPrefix("multipart/form-data; boundary=") == true)
        let multipart = String(decoding: seen.body, as: UTF8.self)
        #expect(multipart.contains("name=\"model\"\r\n\r\nspeech-model\r\n"))
        #expect(multipart.contains("name=\"response_format\"\r\n\r\njson\r\n"))
        #expect(multipart.contains("name=\"file\"; filename=\"clip.wav\""))
        #expect(seen.body.range(of: wav) != nil)
        #expect(wav[20..<24].elementsEqual([1, 0, 1, 0]))
        #expect(wav[34..<36].elementsEqual([16, 0]))
    }

    @Test func geminiPostsInlineAudioWithStorageOffAndKeyHeader() async throws {
        SpeechStubProtocol.reset(status: 200, reply: #"{"status":"completed","output_text":"heard"}"#)
        let client = uploader()
        var gemini = connection
        gemini.provider = .gemini
        #expect(try await client.transcribe(wav: wav, connection: gemini, model: "gemini-transcribe-1",
                                            credential: "test-auth", deadline: .seconds(20)) == "heard")
        let seen = try #require(SpeechStubProtocol.requests.first)
        #expect(SpeechStubProtocol.requests.count == 1)
        #expect(seen.method == "POST")
        #expect(seen.url.absoluteString == "https://generativelanguage.googleapis.com/v1beta/interactions")
        #expect(seen.headers.first { $0.key.lowercased() == "x-goog-api-key" }?.value == "test-auth")
        let json = try #require(JSONSerialization.jsonObject(with: seen.body) as? [String: Any])
        #expect(json["store"] as? Bool == false)
        #expect(json["model"] as? String == "gemini-transcribe-1")
        let audio = try #require((json["input"] as? [[String: String]])?.first)
        #expect(audio["type"] == "audio")
        #expect(audio["mime_type"] == "audio/wav")
        #expect(audio["data"].flatMap { Data(base64Encoded: $0) } == wav)
    }

    @Test(arguments: [302, 429, 500])
    func failuresAreNeverRetriedRedirectedOrAllowedToCarryTheResponseBody(status: Int) async throws {
        let sentinel = "RESPONSE_BODY_SENTINEL"
        SpeechStubProtocol.reset(status: status, reply: sentinel, redirects: status == 302)
        let client = uploader()
        await #expect {
            _ = try await client.transcribe(wav: wav, connection: connection, model: "speech-model",
                                            credential: nil, deadline: .seconds(20))
        } throws: { error in
            guard let failure = error as? CloudSpeechFailure else { return false }
            #expect(failure.kind == .http(status))
            #expect(!failure.description.contains(sentinel))
            let fields = Mirror(reflecting: failure).children
            #expect(Set(fields.compactMap(\.label)) == ["kind"])
            #expect(fields.allSatisfy { !String(reflecting: $0.value).contains(sentinel) })
            return true
        }
        #expect(SpeechStubProtocol.requests.count == 1)
    }

    @Test func connectWatchdogCancelsAnUnstartedBody() async throws {
        SpeechStubProtocol.reset(status: nil)
        let client = uploader()
        await #expect(throws: CloudSpeechFailure(kind: .unreachable)) {
            try await client.transcribe(wav: wav, connection: connection, model: "speech-model", credential: nil,
                                        deadline: .seconds(30))
        }
        #expect(SpeechStubProtocol.requests.count == 1)
        #expect(await waitFor { SpeechStubProtocol.stops == 1 })
    }

    @Test func aStartedBodyOutlivesTheConnectWatchdogButNotTheDeadline() throws {
        let sent = Mutex(0)
        let attempt = CloudSpeechAttempt(onBodySent: { sent.withLock { $0 += 1 } })
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: try #require(URL(string: "https://speech.test/v1")))
        attempt.urlSession(session, didCreateTask: task)
        attempt.urlSession(session, task: task, didSendBodyData: 10, totalBytesSent: 10, totalBytesExpectedToSend: 100)
        attempt.stop(.unreachable, onlyBeforeBody: true)
        #expect(attempt.deadlineFailure == nil)
        #expect(task.state == .suspended)
        #expect(sent.withLock { $0 } == 0)
        attempt.urlSession(session, task: task, didSendBodyData: 90, totalBytesSent: 100, totalBytesExpectedToSend: 100)
        #expect(sent.withLock { $0 } == 1)
        attempt.stop(.timedOut)
        #expect(attempt.deadlineFailure == CloudSpeechFailure(kind: .timedOut))
        #expect(task.state == .canceling || task.state == .completed)
    }

    @Test func cancellingTheCallerStopsTheURLSessionRequest() async throws {
        SpeechStubProtocol.reset(status: nil)
        let client = uploader()
        let pending = Task {
            try await client.transcribe(wav: wav, connection: connection, model: "speech-model", credential: nil,
                                        deadline: .seconds(90))
        }
        defer { pending.cancel() }
        try #require(await waitFor { SpeechStubProtocol.requests.count == 1 })
        pending.cancel()
        await #expect(throws: CloudSpeechFailure(kind: .cancelled)) { try await pending.value }
        #expect(await waitFor { SpeechStubProtocol.stops == 1 })
    }
}
