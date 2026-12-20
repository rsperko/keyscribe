import Foundation
import KeyScribeKit
import Network
import Synchronization

protocol CloudSpeechTranscribing: Sendable {
    var isOnline: Bool { get }
    func startNetworkMonitor()
    func credential(for connection: Connection) async throws -> String?
    func preconnect(connection: Connection) async
    func transcribe(
        wav: Data, connection: Connection, model: String, credential: String?, deadline: Duration,
        onBodySent: @escaping @Sendable () -> Void
    ) async throws -> String
}

struct CloudSpeechFailure: Error, CustomStringConvertible, Equatable {
    enum Kind: Equatable {
        case http(Int), unreachable, connectionLost, timedOut, badResponse, cancelled
    }

    let kind: Kind

    var description: String {
        switch kind {
        case .http(let status): "Speech service returned HTTP \(status)."
        case .unreachable: "Speech service could not be reached."
        case .connectionLost: DataBoundary.speechConnectionLostReason
        case .timedOut: "Speech request timed out."
        case .badResponse: "Speech service returned an unexpected response."
        case .cancelled: "Speech request cancelled."
        }
    }
}

public struct CloudSpeechUploader: CloudSpeechTranscribing, Sendable {
    private let makeTransport: @Sendable () -> ProviderTransport
    private let startMonitor: @Sendable () -> Void
    private let online: @Sendable () -> Bool
    private var transport: ProviderTransport { makeTransport() }

    private static let pathStatus = CloudSpeechPathStatus()
    private static let networkMonitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        let status = pathStatus
        monitor.pathUpdateHandler = { status.update($0.status) }
        monitor.start(queue: DispatchQueue(label: "CloudSpeechNetworkPath"))
        return monitor
    }()

    private static let liveTransport: ProviderTransport = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 900
        config.waitsForConnectivity = false
        return ProviderTransport(session: URLSession(configuration: config), keyProvider: { KeychainStore.lookup($0) },
                                 tokenCommandRunner: { try await TokenCommandRunner.run($0) }, tokenCache: .shared,
                                 now: { Date() })
    }()

    public init() {
        makeTransport = { Self.liveTransport }
        online = { Self.pathStatus.isOnline }
        startMonitor = { _ = Self.networkMonitor }
    }

    init(
        session: URLSession, keyProvider: @escaping @Sendable (String) -> SecretLookup,
        tokenCommandRunner: @escaping @Sendable (String) async throws -> String, tokenCache: TokenCommandCache,
        isOnline: @escaping @Sendable () -> Bool
    ) {
        let transport = ProviderTransport(session: session, keyProvider: keyProvider, tokenCommandRunner: tokenCommandRunner,
                                          tokenCache: tokenCache, now: { Date() })
        makeTransport = { transport }
        online = isOnline
        startMonitor = {}
    }

    func startNetworkMonitor() { startMonitor() }

    var isOnline: Bool { online() }

    func credential(for connection: Connection) async throws -> String? {
        do {
            try Task.checkCancellation()
            return try await transport.credential(for: connection)
        } catch {
            throw CloudSpeechFailure(kind: Task.isCancelled ? .cancelled : .unreachable)
        }
    }

    static func credentialReady(_ credential: String?, for connection: Connection) -> Bool {
        if connection.authMethod == .none { return true }
        if let credential, !credential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return connection.provider == .openaiCompatible && connection.authMethod == .apiKey
    }

    static func deadline(audioSeconds: Double) -> Duration { .seconds(20 + audioSeconds / 2) }

    func preconnect(connection: Connection) async {
        guard !Task.isCancelled, let endpoint = CloudSpeechRequest.endpoint(for: connection),
              var origin = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return }
        origin.path = ""
        origin.query = nil
        origin.fragment = nil
        origin.user = nil
        origin.password = nil
        guard let url = origin.url else { return }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "HEAD"
        _ = try? await transport.session.data(for: request, delegate: CloudSpeechAttempt())
    }

    func transcribe(
        wav: Data, connection: Connection, model: String, credential: String?, deadline: Duration,
        onBodySent: @escaping @Sendable () -> Void = {}
    ) async throws -> String {
        guard !Task.isCancelled else { throw CloudSpeechFailure(kind: .cancelled) }
        guard let shape = CloudSpeechModels.shape(for: connection.provider),
              let endpoint = CloudSpeechRequest.endpoint(for: connection) else {
            throw CloudSpeechFailure(kind: .badResponse)
        }
        let payload = CloudSpeechRequest.body(shape: shape, model: model, wav: wav, boundary: UUID().uuidString)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBodyStream = InputStream(data: payload.body)
        request.setValue(String(payload.body.count), forHTTPHeaderField: "Content-Length")
        request.setValue(payload.contentType, forHTTPHeaderField: "Content-Type")
        let transport = transport
        transport.applyAuth(credential, for: connection.provider, to: &request)

        let watch = CloudSpeechAttempt(onBodySent: onBodySent)
        let started = ContinuousClock.now
        let connect = Task {
            try await Task.sleep(until: started + .seconds(3))
            watch.stop(.unreachable, onlyBeforeBody: true)
        }
        let overall = Task {
            try await Task.sleep(until: started + deadline)
            watch.stop(.timedOut)
        }
        defer { connect.cancel(); overall.cancel() }
        let (data, response): (Data, URLResponse)
        do {
            try Task.checkCancellation()
            (data, response) = try await transport.session.data(for: request, delegate: watch)
        } catch {
            let code = (error as? URLError)?.code
            if Task.isCancelled { throw CloudSpeechFailure(kind: .cancelled) }
            let kind: CloudSpeechFailure.Kind = switch code {
            case .timedOut: .timedOut
            case .networkConnectionLost: .connectionLost
            case .cancelled: .cancelled
            default: .unreachable
            }
            throw watch.deadlineFailure ?? CloudSpeechFailure(kind: kind)
        }
        if Task.isCancelled { throw CloudSpeechFailure(kind: .cancelled) }
        if let failure = watch.deadlineFailure { throw failure }
        guard let http = response as? HTTPURLResponse else { throw CloudSpeechFailure(kind: .badResponse) }
        guard (200..<300).contains(http.statusCode) else { throw CloudSpeechFailure(kind: .http(http.statusCode)) }
        guard let text = try? CloudSpeechRequest.transcript(shape: shape, from: data) else { throw CloudSpeechFailure(kind: .badResponse) }
        return text
    }
}

final class CloudSpeechPathStatus: Sendable {
    private let status = Mutex<NWPath.Status?>(nil)

    var isOnline: Bool { status.withLock { $0 == .satisfied || $0 == .requiresConnection } }

    func update(_ value: NWPath.Status) { status.withLock { $0 = value } }
}

final class CloudSpeechAttempt: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private weak var task: URLSessionTask?
    private var bodyStarted = false
    private var stopped: CloudSpeechFailure.Kind?

    private let onBodySent: @Sendable () -> Void

    init(onBodySent: @escaping @Sendable () -> Void = {}) { self.onBodySent = onBodySent }

    var deadlineFailure: CloudSpeechFailure? {
        lock.withLock { stopped.map { CloudSpeechFailure(kind: $0) } }
    }

    func stop(_ kind: CloudSpeechFailure.Kind, onlyBeforeBody: Bool = false) {
        let task = lock.withLock {
            guard stopped == nil, !(onlyBeforeBody && bodyStarted) else { return nil as URLSessionTask? }
            stopped = kind
            return self.task
        }
        task?.cancel()
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let cancelled = lock.withLock {
            self.task = task
            return stopped != nil
        }
        if cancelled { task.cancel() }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        if totalBytesSent > 0 {
            lock.withLock { bodyStarted = true }
            if totalBytesSent == totalBytesExpectedToSend { onBodySent() }
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, needNewBodyStream completionHandler: @escaping (InputStream?) -> Void
    ) {
        completionHandler(nil)
    }
}
