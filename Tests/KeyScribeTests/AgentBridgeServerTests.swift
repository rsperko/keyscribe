import Darwin
import Foundation
import KeyScribeKit
import Testing
@testable import KeyScribeApp

@Suite(.serialized)
struct AgentBridgeServerTests {
    @Test func anEventTheBridgeCannotReadIsTurnedAwayWithWhyItCouldNot() throws {
        let cases: [(Data, String)] = [
            (Data(repeating: 0x20, count: AgentBridgeCodec.maxFrameBytes + 1), "the event is over the size limit"),
            (Data(#"{"op":"dance"}"#.utf8), "the event names an op this app does not know"),
            (Data(#"{"op":"hello","agent":"pi"}"#.utf8), "the event lacks a field its op needs"),
            (Data("not json".utf8), "the event is not the JSON the bridge expects"),
        ]
        for (body, reason) in cases {
            let error = #expect(throws: (any Error).self) { try AgentBridgeCodec.decodeFrame(body) }
            #expect(error.map(AgentBridgeServer.unreadable) == reason)
        }
    }

    final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [AgentEvent] = []
        func append(_ event: AgentEvent) { lock.withLock { items.append(event) } }
        var all: [AgentEvent] { lock.withLock { items } }
    }

    final class Cuts: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [AgentBridgeServer.ReplyCut] = []
        func append(_ cut: AgentBridgeServer.ReplyCut) { lock.withLock { items.append(cut) } }
        var all: [AgentBridgeServer.ReplyCut] { lock.withLock { items } }
    }

    final class Installation: @unchecked Sendable {
        private let lock = NSLock()
        private var id: String? = "inst-1"
        var current: String? {
            get { lock.withLock { id } }
            set { lock.withLock { id = newValue } }
        }
    }

    private func makeServer(
        pollHold: TimeInterval = 2, activeWindow: TimeInterval = 0.5, ackTimeout: TimeInterval = AgentCommandQueue.ackTimeout,
        replyDeadline: TimeInterval = AgentBridgeServer.defaultReplyDeadline, installation: Installation = Installation(),
        installationFor: (@Sendable (String) -> String?)? = nil, excludes: @escaping @Sendable (String) -> Bool = { _ in false },
        clock: ManualAgentScheduler? = nil,
        onHello: @escaping @Sendable (AgentEvent.Hello, @escaping @Sendable (String?) -> Void) -> Void = { $1(nil) },
        onNotify: @escaping @Sendable (AgentEvent, @escaping @Sendable (Bool) -> Void) -> Void = { $1(false) }
    ) throws -> (AgentBridgeServer, Events, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ks-bridge-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let events = Events()
        let schedule: AgentBridgeServer.Schedule?
        if let clock {
            schedule = { queue, delay, work in
                switch delay {
                case .until(let date): clock.schedule(queue, at: date, work)
                case .after(let seconds): clock.schedule(queue, after: seconds, work)
                }
            }
        } else {
            schedule = nil
        }
        let server = AgentBridgeServer(
            directory: dir, token: "secret",
            admits: { agent, offered in offered != nil && offered == (installationFor.map { $0(agent) } ?? installation.current) },
            excludes: excludes, pollHold: pollHold,
            activeWindow: activeWindow, ackTimeout: ackTimeout, replyDeadline: replyDeadline,
            now: { clock?.now ?? Date() }, schedule: schedule, onHello: onHello, onNotify: onNotify
        ) {
            events.append($0)
        }
        try server.start()
        return (server, events, dir)
    }

    private func blocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            Thread { continuation.resume(with: Result { try work() }) }.start()
        }
    }

    private func request(
        _ dir: URL, path: String, body: String, token: String = "secret", readAfter: TimeInterval = 0, hangUpAfter: Int? = nil,
        gate: DispatchSemaphore? = nil, readTimeout: Int = 90
    ) throws -> (Int, String) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let socketPath = dir.appendingPathComponent("bridge.sock").path
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            socketPath.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }
        var timeout = timeval(tv_sec: readTimeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let raw = "POST \(path) HTTP/1.1\r\nHost: ks\r\nAuthorization: Bearer \(token)\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        _ = raw.withCString { write(fd, $0, strlen($0)) }
        if readAfter > 0 { Thread.sleep(forTimeInterval: readAfter) }
        gate?.wait()
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while hangUpAfter.map({ response.count < $0 }) ?? true {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            response.append(contentsOf: buffer[0..<n])
        }
        let text = String(decoding: response, as: UTF8.self)
        let status = Int(text.split(separator: " ").dropFirst().first ?? "") ?? 0
        let payload = text.components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n")
        return (status, payload)
    }

    @discardableResult
    private func hello(
        _ dir: URL, session: String = "s1", instance: String = "i1", connection: String? = nil, installation: String = "inst-1", agent: String = "claude"
    ) throws -> Int {
        let body = #"{"op":"hello","protocol":3,"agent":"\#(agent)","agentVersion":"2.1.314","instance":"\#(instance)","session":"\#(session)","pid":1,"connection":"\#(connection ?? instance)","installation":"\#(installation)"}"#
        return try request(dir, path: "/event", body: body).0
    }

    private func readyHello(_ dir: URL, session: String = "s1", instance: String = "i1", connection: String? = nil, gap: Bool) throws -> Int {
        let body = #"{"op":"hello","protocol":3,"agent":"claude","instance":"\#(instance)","session":"\#(session)","pid":1,"features":["readiness"],"gap":\#(gap),"connection":"\#(connection ?? instance)","installation":"inst-1"}"#
        return try request(dir, path: "/event", body: body).0
    }

    private func poll(
        _ dir: URL, session: String = "s1", instance: String = "i1", connection: String? = nil, readAfter: TimeInterval = 0,
        hangUpAfter: Int? = nil, gate: DispatchSemaphore? = nil, readTimeout: Int = 90
    ) throws -> (Int, String) {
        try request(
            dir, path: "/poll", body: #"{"session":"\#(session)","instance":"\#(instance)","connection":"\#(connection ?? instance)"}"#,
            readAfter: readAfter, hangUpAfter: hangUpAfter, gate: gate, readTimeout: readTimeout)
    }

    @Test func aForgottenSessionMustSayHelloBeforeItsNextPollWhileOthersKeepPolling() async throws {
        let (server, _, dir) = try makeServer(pollHold: 5)
        defer { server.stop() }
        try hello(dir)
        try hello(dir, session: "s2", instance: "i2")
        server.forget(session: "claude:s1")
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s1", text: "x", expiresAt: .distantFuture), for: "claude:s1")
        server.enqueue(.submit(id: "r2", expectedSession: "claude:s2", text: "y", expiresAt: .distantFuture), for: "claude:s2")
        #expect(try poll(dir).0 == 409)
        #expect(try poll(dir, session: "s2", instance: "i2").1.contains("r2"))
        #expect(try hello(dir) == 200)
        server.enqueue(.submit(id: "r3", expectedSession: "claude:s1", text: "z", expiresAt: .distantFuture), for: "claude:s1")
        let (status, body) = try poll(dir)
        #expect(status == 200)
        #expect(body.contains("r3"))
        #expect(!body.contains("r1"))
    }

    @Test func anExcludedConversationIsAnsweredQuietlyAndOnlyItsIdentityReachesTheApp() async throws {
        let (server, events, dir) = try makeServer(excludes: { $0 == "claude:s1" })
        defer { server.stop() }
        let body = #"{"op":"hello","protocol":3,"agent":"claude","instance":"i1","session":"s1","pid":1,"connection":"i1","installation":"inst-1","title":"secret plan","prompts":4,"environment":{"TMUX":"/t"},"waiting":{"title":"Allow?"}}"#
        let (status, answer) = try request(dir, path: "/event", body: body)
        #expect(status == 200)
        #expect(answer.contains(#""quiet":true"#))
        guard case .hello(let quietHello) = events.all.first else { Issue.record("no hello"); return }
        #expect(quietHello.session == "claude:s1")
        #expect(quietHello.quiet)
        #expect(quietHello.title == nil && quietHello.prompts == nil && quietHello.waiting == nil && quietHello.environment.isEmpty)
        let turn = #"{"op":"turnComplete","session":"s1","reason":"complete","answer":"private","instance":"i1","connection":"i1"}"#
        let (eventStatus, eventAnswer) = try request(dir, path: "/event", body: turn)
        #expect(eventStatus == 200)
        #expect(eventAnswer.contains(#""quiet":true"#))
        #expect(events.all.count == 1)
        try hello(dir, session: "s2", instance: "i2")
        #expect(events.all.contains { if case .hello(let other) = $0 { other.session == "claude:s2" && !other.quiet } else { false } })
    }

    @Test func aConnectorTheAppFilesUnderAHostedConversationReportsAndPollsAsItWhileItsOwnSessionStaysOnTheWire() async throws {
        let filed = "bb:thr_1@/Users/a/.bb"
        let (server, events, dir) = try makeServer(pollHold: 5, onHello: { _, done in done(filed) })
        defer { server.stop() }
        #expect(try hello(dir) == 200)
        guard case .hello(let greeted) = events.all.first else { Issue.record("no hello"); return }
        #expect(greeted.session == filed)
        let turn = #"{"op":"turnStarted","session":"s1","turn":"t1","prompt":"abc","instance":"i1","connection":"i1"}"#
        #expect(try request(dir, path: "/event", body: turn).0 == 200)
        #expect(events.all.last == .turnStarted(session: filed, turn: "t1", prompt: "abc"))
        server.enqueue(.status(id: "q1", expectedSession: filed, text: "label"), for: filed)
        let (status, body) = try poll(dir)
        #expect(status == 200)
        let frame = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [[String: Any]]
        #expect(frame?.first?["expectedSession"] as? String == "s1")
        #expect(server.isLive(session: filed))
        #expect(!server.isLive(session: "claude:s1"))
    }

    @Test func aConnectorFiledInPlaceOfAnEarlierOneTakesItsCommandsUnderItsOwnSessionAndTheEarlierOneMustSayHelloAgain() async throws {
        let (server, _, dir) = try makeServer(pollHold: 1, onHello: { _, done in done("bb:thr_1@/i") })
        defer { server.stop() }
        try hello(dir, session: "s1", instance: "i1")
        try hello(dir, session: "s2", instance: "i2")
        #expect(try poll(dir, session: "s1", instance: "i1").0 == 409)
        server.enqueue(.status(id: "q1", expectedSession: "bb:thr_1@/i", text: "label"), for: "bb:thr_1@/i")
        let (status, body) = try poll(dir, session: "s2", instance: "i2")
        #expect(status == 200)
        let frame = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [[String: Any]]
        #expect(frame?.first?["expectedSession"] as? String == "s2")
    }

    @Test func aFiledConnectorPollingAsAnotherSessionOfItsOwnMustSayHelloAgain() async throws {
        let (server, _, dir) = try makeServer(pollHold: 1, onHello: { _, done in done("bb:thr_1@/i") })
        defer { server.stop() }
        try hello(dir)
        #expect(try poll(dir, session: "s2").0 == 409)
    }

    @Test func askingAConnectorToSayHelloAgainAnswersItsNextPollAndEventWithAConflict() async throws {
        let (server, events, dir) = try makeServer(pollHold: 5)
        defer { server.stop() }
        try hello(dir)
        try hello(dir, session: "s2", instance: "i2")
        server.rehello(session: "claude:s1")
        #expect(try poll(dir).0 == 409)
        let turn = #"{"op":"turnStarted","session":"s1","turn":"t1","instance":"i1","connection":"i1"}"#
        #expect(try request(dir, path: "/event", body: turn).0 == 409)
        server.enqueue(.status(id: "q2", expectedSession: "claude:s2", text: "x"), for: "claude:s2")
        #expect(try poll(dir, session: "s2", instance: "i2").1.contains("q2"))
        #expect(try hello(dir) == 200)
        #expect(events.all.filter { if case .hello = $0 { true } else { false } }.count == 3)
    }

    @Test func quietAndAdmitTravelAsCommandsToTheConversation() async throws {
        let (server, _, dir) = try makeServer(pollHold: 5)
        defer { server.stop() }
        try hello(dir)
        server.enqueue(.quiet(id: "q1", expectedSession: "claude:s1"), for: "claude:s1")
        let (status, body) = try poll(dir)
        #expect(status == 200)
        let frame = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [[String: Any]]
        #expect(frame?.first?["op"] as? String == "quiet")
        #expect(frame?.first?["expectedSession"] as? String == "s1")
    }

    @Test func retiringOneInstallationLeavesTheOthersConnected() async throws {
        let (server, events, dir) = try makeServer(pollHold: 200, activeWindow: 200, ackTimeout: 200, installationFor: { $0 == "pi" ? "inst-pi" : "inst-1" })
        defer { server.stop() }
        try hello(dir)
        try hello(dir, session: "s2", instance: "i2", installation: "inst-pi", agent: "pi")
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s1", text: "x", expiresAt: .distantFuture), for: "claude:s1")
        server.enqueue(.submit(id: "r2", expectedSession: "pi:s2", text: "y", expiresAt: .distantFuture), for: "pi:s2")
        #expect(try poll(dir, session: "s2", instance: "i2").1.contains("r2"))
        async let polled = blocking { try self.poll(dir, session: "s2", instance: "i2") }
        #expect(await waitFor { server.parkedPolls == 1 })
        server.retire(installation: "inst-pi")
        let (status, body) = try await polled
        #expect(status == 200)
        let frame = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [[String: Any]]
        #expect(frame?.map { $0["op"] as? String } == ["retire"])
        #expect(events.all.contains(.undelivered(request: "r2", reason: "retired", handedOff: true)))
        #expect(try poll(dir, session: "s2", instance: "i2").0 == 409)
        let (first, body1) = try poll(dir)
        #expect(first == 200)
        #expect(body1.contains("r1"))
        #expect(server.isLive(session: "claude:s1"))
        #expect(!events.all.contains { if case .undelivered("r1", _, _, _) = $0 { true } else { false } })
    }

    @Test func aSessionIdSharedByTwoAgentsIsTwoSessions() throws {
        let (server, events, dir) = try makeServer()
        defer { server.stop() }
        #expect(try hello(dir) == 200)
        #expect(try hello(dir, instance: "i2", agent: "pi") == 200)
        #expect(server.isLive(session: "claude:s1"))
        #expect(server.isLive(session: "pi:s1"))
        #expect(events.all.compactMap { if case .hello(let hello) = $0 { hello.session } else { nil } } == ["claude:s1", "pi:s1"])
        server.enqueue(.submit(id: "r1", expectedSession: "pi:s1", text: "x", expiresAt: .distantFuture), for: "pi:s1")
        #expect(try poll(dir, session: "s1", instance: "i2").1.contains("r1"))
        #expect(try request(dir, path: "/event", body: #"{"op":"typed","session":"s1","instance":"i2","connection":"i2","prompts":1}"#).0 == 200)
        #expect(events.all.contains(.typed(session: "pi:s1", prompts: 1)))
    }

    @Test func aHelloTheBridgeRefusesNeverReachesTheHub() throws {
        let greeted = Events()
        let (server, _, dir) = try makeServer(onHello: { hello, done in greeted.append(.hello(hello)); done(nil) })
        defer { server.stop() }
        #expect(try hello(dir, installation: "stale") == 403)
        #expect(greeted.all.isEmpty)
        #expect(try hello(dir) == 200)
        #expect(greeted.all.count == 1)
    }

    @Test func eachAgentIsCheckedAgainstItsOwnInstallation() throws {
        let (server, _, dir) = try makeServer(installationFor: { $0 == "claude" ? "inst-1" : nil })
        defer { server.stop() }
        #expect(try hello(dir) == 200)
        #expect(try hello(dir, session: "s2", instance: "i2", agent: "pi") == 403)
    }

    @Test func aWrongTokenIsRefused() throws {
        let (server, _, dir) = try makeServer()
        defer { server.stop() }
        let (status, _) = try request(dir, path: "/poll", body: #"{"session":"s1","instance":"i1","connection":"i1"}"#, token: "nope")
        #expect(status == 401)
    }

    @Test func theSocketAndItsFolderAreOwnerOnly() throws {
        let (server, _, dir) = try makeServer()
        defer { server.stop() }
        let dirMode = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
        let sockMode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("bridge.sock").path)[.posixPermissions] as? Int
        #expect(dirMode == 0o700)
        #expect(sockMode == 0o600)
    }

    private func readiness(_ dir: URL) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: dir.appendingPathComponent("ready.json").path) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    @Test func aListeningBridgePublishesAnOwnerOnlyReadinessWithItsLaunch() throws {
        let (server, _, dir) = try makeServer()
        defer { server.stop() }
        let ready = try #require(readiness(dir))
        #expect(ready["protocol"] as? Int == AgentBridgeCodec.protocolVersion)
        #expect((ready["launch"] as? String)?.count ?? 0 >= 16)
        #expect(ready["launch"] as? String == server.launch)
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("ready.json").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(try readyHello(dir, gap: false) == 200)
    }

    @Test func eachStartIsANewLaunch() throws {
        let (server, _, dir) = try makeServer()
        let first = try #require(readiness(dir)?["launch"] as? String)
        server.stop()
        try server.start()
        defer { server.stop() }
        let second = try #require(readiness(dir)?["launch"] as? String)
        #expect(first != second)
    }

    @Test func stoppingRemovesTheReadinessAndTheSocket() throws {
        let (server, _, dir) = try makeServer()
        server.stop()
        #expect(readiness(dir) == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("bridge.sock").path))
    }

    @Test func anEarlierLaunchStoppingAfterALaterOneStartedLeavesTheLaterOneReachable() throws {
        let (earlier, _, dir) = try makeServer()
        let later = AgentBridgeServer(directory: dir, token: "secret", admits: { $1 == "inst-1" }) { _ in }
        try later.start()
        defer { later.stop() }
        earlier.stop()
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("bridge.sock").path))
        #expect(readiness(dir)?["launch"] as? String == later.launch)
        #expect(try readyHello(dir, gap: false) == 200)
    }

    @Test func stoppingLeavesAReadinessItDoesNotOwn() throws {
        let (server, _, dir) = try makeServer()
        let other = Data(#"{"launch":"someone-else","protocol":1}"#.utf8)
        try other.write(to: dir.appendingPathComponent("ready.json"))
        server.stop()
        #expect(readiness(dir)?["launch"] as? String == "someone-else")
    }

    @Test func aFailedStartClearsAStaleReadiness() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ks-bridge-\(UUID().uuidString)-\(String(repeating: "x", count: 90))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"launch":"crashed","protocol":1}"#.utf8).write(to: dir.appendingPathComponent("ready.json"))
        let server = AgentBridgeServer(directory: dir, token: "secret", admits: { $1 == "inst-1" }) { _ in }
        #expect(throws: AgentBridgeServer.StartError.self) { try server.start() }
        #expect(readiness(dir) == nil)
        #expect(server.launch == nil)
    }

    @Test func eventsReachTheAppAndHelloRegistersTheInstance() throws {
        let (server, events, dir) = try makeServer()
        defer { server.stop() }
        try hello(dir)
        #expect(events.all.first.map { if case .hello = $0 { true } else { false } } == true)
        #expect(server.isLive(session: "claude:s1"))
    }

    @Test func aRequestToReadTheReplyAloudIsAnsweredWithWhetherSpokenRepliesAreOn() throws {
        let asked = Events()
        let (server, events, dir) = try makeServer(onNotify: { event, answer in
            asked.append(event)
            answer(true)
        })
        defer { server.stop() }
        try hello(dir)
        let (status, body) = try request(dir, path: "/event", body: #"{"op":"notify","session":"s1","turn":"t1","on":true,"instance":"i1","connection":"i1"}"#)
        #expect(status == 200)
        #expect(body.contains(#""spoken":true"#))
        #expect(asked.all == [.notify(session: "claude:s1", turn: "t1", on: true)])
        #expect(!events.all.contains { if case .notify = $0 { true } else { false } })
    }

    @Test func aRequestFromADisconnectedConversationIsAnsweredQuietly() throws {
        let asked = Events()
        let (server, _, dir) = try makeServer(excludes: { $0 == "claude:s1" }, onNotify: { event, answer in
            asked.append(event)
            answer(true)
        })
        defer { server.stop() }
        try hello(dir)
        let (status, body) = try request(dir, path: "/event", body: #"{"op":"notify","session":"s1","turn":"t1","on":true,"instance":"i1","connection":"i1"}"#)
        #expect(status == 200)
        #expect(body.contains(#""quiet":true"#))
        #expect(asked.all.isEmpty)
    }

    private func pollAll(
        _ dir: URL, _ members: [(session: String, instance: String)], connection: String = "c1", gate: DispatchSemaphore? = nil
    ) throws -> (Int, String) {
        let list = members.map { #"{"session":"\#($0.session)","instance":"\#($0.instance)"}"# }.joined(separator: ",")
        return try request(dir, path: "/poll", body: #"{"members":[\#(list)],"connection":"\#(connection)"}"#, gate: gate)
    }

    private func answer(_ body: String) throws -> (commands: [AgentCommand], unknown: [String]) {
        let json = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        let commands = try AgentBridgeCodec.decodeCommands(JSONSerialization.data(withJSONObject: json["commands"] ?? []))
        return (commands, json["unknown"] as? [String] ?? [])
    }

    @Test func aCommandDueSoonerThanTheArmedWakeIsRefusedOnTime() async throws {
        let (server, events, dir) = try makeServer(activeWindow: 600)
        defer { server.stop() }
        _ = try hello(dir, session: "s1", instance: "i1")
        _ = try hello(dir, session: "s2", instance: "i2")
        server.enqueue(.status(id: "r0", expectedSession: "claude:s1", text: "label"), for: "claude:s1", instance: "i1")
        let armed = try #require(server.nextWake)
        #expect(armed.timeIntervalSinceNow > 60)
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s2", text: "x", expiresAt: Date().addingTimeInterval(0.3)), for: "claude:s2")
        let refused = await waitFor {
            events.all.contains { if case .undelivered("r1", "expired", false, _) = $0 { true } else { false } }
        }
        #expect(refused)
    }

    @Test func aBurstOfCommandsSchedulesEachOneWithoutReassessingTheQueue() throws {
        let (server, _, dir) = try makeServer(activeWindow: 600)
        defer { server.stop() }
        for n in 0..<50 { _ = try hello(dir, session: "s\(n)", instance: "i\(n)") }
        let before = server.reschedules
        for n in 0..<50 { server.enqueue(.status(id: "r\(n)", expectedSession: "claude:s\(n)", text: "label"), for: "claude:s\(n)", instance: "i\(n)") }
        #expect(server.nextWake != nil)
        #expect(server.reschedules == before)
    }

    @Test func aHelloIsToldThatAcknowledgmentsMayRideOnTheNextPoll() throws {
        let (server, _, dir) = try makeServer()
        defer { server.stop() }
        let body = #"{"op":"hello","protocol":3,"agent":"bb","agentVersion":"1","instance":"c1/t1","session":"t1","pid":1,"connection":"c1","installation":"inst-1"}"#
        let (status, answer) = try request(dir, path: "/event", body: body)
        #expect(status == 200)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any])
        #expect(json["acks"] as? Bool == true)
    }

    @Test func acknowledgmentsCarriedOnTheNextPollSettleTheCommandsTheyName() async throws {
        let (server, _, dir) = try makeServer(pollHold: 200, ackTimeout: 120)
        defer { server.stop() }
        for t in ["t1", "t2"] { try hello(dir, session: t, instance: "c1/\(t)", connection: "c1", agent: "bb") }
        server.enqueue(.status(id: "r1", expectedSession: "bb:t1", text: "one"), for: "bb:t1")
        server.enqueue(.status(id: "r2", expectedSession: "bb:t2", text: "two"), for: "bb:t2")
        let (_, first) = try pollAll(dir, [("t1", "c1/t1"), ("t2", "c1/t2")])
        #expect(Set(try answer(first).commands.map(\.id)) == ["r1", "r2"])
        #expect(server.nextWake != nil)
        let list = #"[{"session":"t1","instance":"c1/t1"},{"session":"t2","instance":"c1/t2"}]"#
        let acks = #"[{"request":"r1","instance":"c1/t1"},{"request":"r2","instance":"c1/t2"}]"#
        let started = Date()
        async let parked = blocking { try self.request(dir, path: "/poll", body: #"{"members":\#(list),"connection":"c1","acks":\#(acks)}"#) }
        #expect(await waitFor { server.parkedPolls == 1 })
        let parkedBy = Date()
        let wake = try #require(server.nextWake)
        #expect(wake.timeIntervalSince(started) >= 200)
        #expect(wake.timeIntervalSince(parkedBy) <= 200)
        server.enqueue(.status(id: "r3", expectedSession: "bb:t1", text: "three"), for: "bb:t1")
        _ = try await parked
    }

    @Test(arguments: [(nil as Double?, 0.3...1.5), (0, 0.9...1.1), (2, 1.5...1.99), (900, 290...310)])
    func aPollIsHeldJustUnderTheWaitItStatesAndForTheOldHoldWhenItStatesNone(wait: Double?, held: ClosedRange<Double>) {
        #expect(held.contains(AgentBridgeServer.hold(stating: wait, otherwise: 0.3)))
    }

    @Test(arguments: [(nil as Double?, 200.0), (900, 300)])
    func aParkedPollWakesWhenItsHoldEnds(wait: Double?, held: Double) async throws {
        let (server, _, dir) = try makeServer(pollHold: 200)
        defer { server.stop() }
        try hello(dir)
        let stated = wait.map { #","wait":\#($0)"# } ?? ""
        let started = Date()
        async let polled = blocking {
            try self.request(dir, path: "/poll", body: #"{"session":"s1","instance":"i1","connection":"i1"\#(stated)}"#)
        }
        #expect(await waitFor { server.parkedPolls == 1 })
        let parkedBy = Date()
        let wake = try #require(server.nextWake)
        #expect(wake.timeIntervalSince(started) >= held)
        #expect(wake.timeIntervalSince(parkedBy) <= held)
        server.enqueue(.status(id: "r1", expectedSession: "claude:s1", text: "x"), for: "claude:s1")
        _ = try await polled
    }

    @Test(arguments: [false, true])
    func aConnectorFromBeforeOrAfterTheLongerHoldStaysLiveAcrossTwoPollsAndGetsOneCommandOnce(stating: Bool) async throws {
        let (server, _, dir) = try makeServer(pollHold: 200, activeWindow: 0.2, ackTimeout: 120)
        defer { server.stop() }
        try hello(dir, session: "t1", instance: "c1/t1", connection: "c1", agent: "bb")
        let wait = stating ? #","wait":235"# : ""
        let members = #"[{"session":"t1","instance":"c1/t1"}]"#
        async let first = blocking { try self.request(dir, path: "/poll", body: #"{"members":\#(members),"connection":"c1"\#(wait)}"#) }
        #expect(await waitFor { server.parkedPolls == 1 })
        server.enqueue(.status(id: "r1", expectedSession: "bb:t1", text: "one"), for: "bb:t1")
        #expect(try answer(try await first.1).commands.map(\.id) == ["r1"])
        let acks = stating ? #","acks":[{"request":"r1","instance":"c1/t1"}]"# : ""
        if !stating {
            #expect(try request(dir, path: "/event", body: #"{"op":"ack","request":"r1","instance":"c1/t1","connection":"c1"}"#).0 == 200)
        }
        async let second = blocking {
            try self.request(dir, path: "/poll", body: #"{"members":\#(members),"connection":"c1"\#(wait)\#(acks)}"#)
        }
        #expect(await waitFor { server.parkedPolls == 1 })
        #expect(server.isLive(session: "bb:t1"))
        #expect(server.liveSessions(["bb:t1"], at: Date().addingTimeInterval(1)) == ["bb:t1"])
        #expect(try hello(dir, session: "t1", instance: "c1/t1", connection: "c1", agent: "bb") == 200)
        #expect(try answer(try await second.1).commands.isEmpty)
    }

    @Test func theDefaultHoldIsTheOneConnectorsBefore0Point11WaitFor() {
        #expect(AgentBridgeServer.defaultPollHold == 25)
        #expect(AgentBridgeServer.longestPollHold == 300)
    }

    @Test func aCommandForOneConversationLooksOnlyAtItsOwnMemberOfASharedPoll() async throws {
        let (server, _, dir) = try makeServer(pollHold: 200)
        defer { server.stop() }
        let members = (0..<300).map { (session: "t\($0)", instance: "c1/t\($0)") }
        for member in members { try hello(dir, session: member.session, instance: member.instance, connection: "c1", agent: "bb") }
        async let polled = blocking { try self.pollAll(dir, members) }
        #expect(await waitFor { server.parkedPolls == 1 })
        let before = server.flushedMembers
        server.enqueue(.status(id: "r1", expectedSession: "bb:t150", text: "one"), for: "bb:t150")
        let (status, body) = try await polled
        #expect(status == 200)
        #expect(try answer(body).commands.map(\.id) == ["r1"])
        #expect(server.flushedMembers - before == 1)
    }

    @Test func onePollServesEveryConversationOfAConnectionEachUnderItsOwnSession() throws {
        let (server, _, dir) = try makeServer()
        defer { server.stop() }
        try hello(dir, session: "t1", instance: "c1/t1", connection: "c1", agent: "bb")
        try hello(dir, session: "t2", instance: "c1/t2", connection: "c1", agent: "bb")
        server.enqueue(.status(id: "r1", expectedSession: "bb:t1", text: "one"), for: "bb:t1")
        server.enqueue(.status(id: "r2", expectedSession: "bb:t2", text: "two"), for: "bb:t2")
        let (status, body) = try pollAll(dir, [("t1", "c1/t1"), ("t2", "c1/t2")])
        #expect(status == 200)
        let answered = try answer(body)
        #expect(Set(answered.commands.map(\.id)) == ["r1", "r2"])
        #expect(answered.commands.contains(.status(id: "r1", expectedSession: "t1", text: "one")))
        #expect(answered.commands.contains(.status(id: "r2", expectedSession: "t2", text: "two")))
        #expect(answered.unknown.isEmpty)
    }

    @Test func aParkedPollForSeveralConversationsKeepsEachLiveAndWakesForAnyOfThem() async throws {
        let (server, _, dir) = try makeServer(pollHold: 200, activeWindow: 0.5)
        defer { server.stop() }
        try hello(dir, session: "t1", instance: "c1/t1", connection: "c1", agent: "bb")
        try hello(dir, session: "t2", instance: "c1/t2", connection: "c1", agent: "bb")
        async let polled = blocking { try self.pollAll(dir, [("t1", "c1/t1"), ("t2", "c1/t2")]) }
        #expect(await waitFor { server.parkedPolls == 1 })
        #expect(server.isLive(session: "bb:t1"))
        #expect(server.isLive(session: "bb:t2"))
        #expect(server.liveSessions(["bb:t1", "bb:t2"], at: Date().addingTimeInterval(1)) == ["bb:t1", "bb:t2"])
        server.enqueue(.status(id: "r2", expectedSession: "bb:t2", text: "two"), for: "bb:t2")
        let (status, body) = try await polled
        #expect(status == 200)
        #expect(try answer(body).commands == [.status(id: "r2", expectedSession: "t2", text: "two")])
    }

    @Test func aConversationTheBridgeDoesNotKnowIsNamedWhileTheOthersAreServed() throws {
        let (server, _, dir) = try makeServer()
        defer { server.stop() }
        try hello(dir, session: "t1", instance: "c1/t1", connection: "c1", agent: "bb")
        server.enqueue(.status(id: "r1", expectedSession: "bb:t1", text: "one"), for: "bb:t1")
        let (status, body) = try pollAll(dir, [("t1", "c1/t1"), ("t2", "c1/t2")])
        #expect(status == 200)
        let answered = try answer(body)
        #expect(answered.commands.map(\.id) == ["r1"])
        #expect(answered.unknown == ["c1/t2"])
        #expect(try pollAll(dir, [("t3", "c1/t3")]).0 == 409)
    }

    @Test func aConnectorThatSaysHelloForANewSessionHasItsPollForTheOldOneAnsweredAtOnce() async throws {
        let (server, _, dir) = try makeServer(pollHold: 120)
        defer { server.stop() }
        try hello(dir, session: "s1", instance: "i1", connection: "c1")
        async let polled = blocking { try self.poll(dir, session: "s1", instance: "i1", connection: "c1", readTimeout: 150) }
        #expect(await waitFor { server.nextWake != nil })
        #expect(try hello(dir, session: "s2", instance: "i1", connection: "c2") == 200)
        #expect(server.nextWake == nil)
        let (status, body) = try await polled
        #expect(status == 200)
        #expect(try AgentBridgeCodec.decodeCommands(Data(body.utf8)).isEmpty)
    }

    @Test func aHelloLeavesAnotherConnectorsParkedPollAlone() async throws {
        let (server, _, dir) = try makeServer(pollHold: 120)
        defer { server.stop() }
        try hello(dir, session: "s1", instance: "i1", connection: "c1")
        async let polled = blocking { try self.poll(dir, session: "s1", instance: "i1", connection: "c1", readTimeout: 150) }
        #expect(await waitFor { server.nextWake != nil })
        let parked = try #require(server.nextWake)
        #expect(try hello(dir, session: "s2", instance: "i2", connection: "c2") == 200)
        #expect(server.nextWake == parked)
        server.enqueue(.status(id: "r1", expectedSession: "claude:s1", text: "one"), for: "claude:s1")
        let (status, body) = try await polled
        #expect(status == 200)
        #expect(try AgentBridgeCodec.decodeCommands(Data(body.utf8)).map(\.id) == ["r1"])
    }

    @Test func askingOneConversationOfAParkedPollToSayHelloAgainAnswersThePollNamingIt() async throws {
        let (server, _, dir) = try makeServer(pollHold: 200)
        defer { server.stop() }
        try hello(dir, session: "t1", instance: "c1/t1", connection: "c1", agent: "bb")
        try hello(dir, session: "t2", instance: "c1/t2", connection: "c1", agent: "bb")
        async let polled = blocking { try self.pollAll(dir, [("t1", "c1/t1"), ("t2", "c1/t2")]) }
        #expect(await waitFor { server.parkedPolls == 1 })
        server.rehello(session: "bb:t2")
        let (status, body) = try await polled
        #expect(status == 200)
        #expect(try answer(body).unknown == ["c1/t2"])
        #expect(try answer(body).commands.isEmpty)
    }

    @Test func retiringAnswersAParkedPollForSeveralConversationsWithRetire() async throws {
        let (server, _, dir) = try makeServer(pollHold: 200)
        defer { server.stop() }
        try hello(dir, session: "t1", instance: "c1/t1", connection: "c1", agent: "bb")
        async let polled = blocking { try self.pollAll(dir, [("t1", "c1/t1")]) }
        #expect(await waitFor { server.parkedPolls == 1 })
        server.retire(installation: "inst-1")
        let (status, body) = try await polled
        #expect(status == 200)
        #expect(body.contains(#""op":"retire""#))
    }

    @Test func aSilencedAgentIsAnsweredQuietlyAndSentBackWheneverItsSilenceChanges() async throws {
        let (server, events, dir) = try makeServer(pollHold: 200)
        defer { server.stop() }
        try hello(dir, session: "t1", instance: "c1/t1", connection: "c1", agent: "bb")
        try hello(dir, session: "s1", instance: "i1")
        async let polled = blocking { try self.pollAll(dir, [("t1", "c1/t1")]) }
        #expect(await waitFor { server.parkedPolls == 1 })
        server.silence(agents: ["bb"])
        #expect(try answer(await polled.1).unknown == ["c1/t1"])
        let quiet = #"{"op":"hello","protocol":3,"agent":"bb","instance":"c1/t1","session":"t1","pid":0,"connection":"c1","installation":"inst-1","title":"secret"}"#
        let (status, body) = try request(dir, path: "/event", body: quiet)
        #expect(status == 200)
        #expect(body.contains(#""quiet":true"#))
        guard case .hello(let heard)? = events.all.last else {
            Issue.record("no hello reached the app")
            return
        }
        #expect(heard.title == nil)
        let turn = #"{"op":"turnComplete","session":"t1","reason":"complete","answer":"secret","instance":"c1/t1","connection":"c1"}"#
        #expect(try request(dir, path: "/event", body: turn).1.contains(#""quiet":true"#))
        #expect(!events.all.contains { if case .turnComplete = $0 { true } else { false } })
        server.enqueue(.status(id: "r1", expectedSession: "claude:s1", text: "x"), for: "claude:s1")
        #expect(try poll(dir).1.contains("r1"))
        server.silence(agents: [])
        #expect(try pollAll(dir, [("t1", "c1/t1")]).0 == 409)
    }

    @Test func aQueuedCommandIsReturnedByThePoll() throws {
        let (server, _, dir) = try makeServer()
        defer { server.stop() }
        try hello(dir)
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s1", text: "run the tests", expiresAt: .distantFuture), for: "claude:s1")
        let (status, body) = try poll(dir)
        #expect(status == 200)
        #expect(try AgentBridgeCodec.decodeCommands(Data(body.utf8)) == [.submit(id: "r1", expectedSession: "s1", text: "run the tests", expiresAt: .distantFuture)])
    }

    @Test func anAnswerLargerThanTheSocketBufferReachesASlowReaderWhole() throws {
        let (server, _, dir) = try makeServer()
        defer { server.stop() }
        try hello(dir)
        let text = String(repeating: "dictated words that run long; ", count: 3400)
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s1", text: text, expiresAt: .distantFuture), for: "claude:s1")
        let (status, body) = try poll(dir, readAfter: 0.3)
        #expect(status == 200)
        #expect(try AgentBridgeCodec.decodeCommands(Data(body.utf8)) == [.submit(id: "r1", expectedSession: "s1", text: text, expiresAt: .distantFuture)])
    }

    @Test func aReplyCutByTheReaderHangingUpIsNotHandedOffLeavesOneCutAndIsNotHandedOutAgain() async throws {
        let (server, events, dir) = try makeServer()
        defer { server.stop() }
        let cuts = Cuts()
        server.onReplyCut { cuts.append($0) }
        try hello(dir)
        let text = String(repeating: "dictated words that run long; ", count: 3400)
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s1", text: text, expiresAt: .distantFuture), for: "claude:s1")
        _ = try poll(dir, hangUpAfter: 4096)
        await waitFor { events.all.contains(.undelivered(request: "r1", reason: "cut", handedOff: false, instance: "i1")) }
        #expect(cuts.all.count == 1)
        #expect(cuts.all.first.map { $0.written < $0.total } == true)
        #expect(cuts.all.first?.cause == .hangUp)
        server.enqueue(.status(id: "r2", expectedSession: "claude:s1", text: "Dictating"), for: "claude:s1")
        let (_, body) = try poll(dir)
        #expect(try AgentBridgeCodec.decodeCommands(Data(body.utf8)) == [.status(id: "r2", expectedSession: "s1", text: "Dictating")])
    }

    @Test func aReaderSlowerThanTheAcknowledgmentWindowGetsTheCommandOnceAndNoCut() throws {
        let (server, events, dir) = try makeServer(pollHold: 0.2, activeWindow: 0.3, ackTimeout: 0.3, replyDeadline: 60)
        defer { server.stop() }
        let cuts = Cuts()
        server.onReplyCut { cuts.append($0) }
        try hello(dir)
        let text = String(repeating: "dictated words that run long; ", count: 3400)
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s1", text: text, expiresAt: .distantFuture), for: "claude:s1")
        let (_, body) = try poll(dir, readAfter: 1)
        #expect(try AgentBridgeCodec.decodeCommands(Data(body.utf8)).map(\.id) == ["r1"])
        let (_, again) = try request(dir, path: "/poll", body: #"{"session":"s1","instance":"i1","connection":"i1","acks":[{"request":"r1","instance":"i1"}]}"#)
        #expect(again == "[]")
        #expect(cuts.all.isEmpty)
        #expect(!events.all.contains { if case .undelivered = $0 { true } else { false } })
    }

    @Test func aReplyStillUnreadAtItsDeadlineIsCutOnceAndItsTakeWasNotSent() async throws {
        let (server, events, dir) = try makeServer(replyDeadline: 0.3)
        defer { server.stop() }
        let cuts = Cuts()
        server.onReplyCut { cuts.append($0) }
        try hello(dir)
        let text = String(repeating: "dictated words that run long; ", count: 3400)
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s1", text: text, expiresAt: .distantFuture), for: "claude:s1")
        _ = try poll(dir, readAfter: 1)
        await waitFor { events.all.contains(.undelivered(request: "r1", reason: "cut", handedOff: false, instance: "i1")) }
        #expect(cuts.all.count == 1)
        #expect(cuts.all.first?.cause == .deadline)
        #expect(cuts.all.first.map { $0.written < $0.total } == true)
    }

    @Test func aWholeReplyLeavesNoCut() throws {
        let (server, _, dir) = try makeServer()
        defer { server.stop() }
        let cuts = Cuts()
        server.onReplyCut { cuts.append($0) }
        try hello(dir)
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s1", text: "short", expiresAt: .distantFuture), for: "claude:s1")
        _ = try poll(dir)
        #expect(cuts.all.isEmpty)
    }

    private static let longText = String(repeating: "dictated words that run long; ", count: 3400)

    @Test func everyConversationOfASharedPollStaysLiveWhileItsReplyIsWritten() async throws {
        let (server, _, dir) = try makeServer(activeWindow: 0.2, replyDeadline: 60)
        defer { server.stop() }
        try hello(dir, session: "t1", instance: "c1/t1", connection: "c1", agent: "bb")
        try hello(dir, session: "t2", instance: "c1/t2", connection: "c1", agent: "bb")
        server.enqueue(.submit(id: "r1", expectedSession: "bb:t1", text: Self.longText, expiresAt: .distantFuture), for: "bb:t1")
        let gate = DispatchSemaphore(value: 0)
        async let polled = blocking { try self.pollAll(dir, [("t1", "c1/t1"), ("t2", "c1/t2")], gate: gate) }
        await waitFor { server.repliesBeingWritten == 1 }
        await waitFor(within: .milliseconds(600)) { false }
        #expect(server.isLive(session: "bb:t2"))
        gate.signal()
        #expect(try answer(await polled.1).commands.map(\.id) == ["r1"])
    }

    @Test func aReaderCutAtTheDeadlineIsNoLongerLive() async throws {
        let (server, events, dir) = try makeServer(activeWindow: 0.2, replyDeadline: 0.5)
        defer { server.stop() }
        try hello(dir)
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s1", text: Self.longText, expiresAt: .distantFuture), for: "claude:s1")
        let gate = DispatchSemaphore(value: 0)
        async let polled = blocking { try self.poll(dir, gate: gate) }
        await waitFor { events.all.contains(.undelivered(request: "r1", reason: "cut", handedOff: false, instance: "i1")) }
        #expect(!server.isLive(session: "claude:s1"))
        gate.signal()
        _ = try? await polled
    }

    @Test func aCutReplyReleasesAWaitingCommandToTheOtherConnectorsParkedPollAtOnce() async throws {
        let (server, _, dir) = try makeServer(pollHold: 30, activeWindow: 0.5, replyDeadline: 0.7)
        defer { server.stop() }
        try hello(dir, session: "s1", instance: "i1")
        try hello(dir, session: "s1", instance: "i2")
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s1", text: Self.longText, expiresAt: .distantFuture), for: "claude:s1", instance: "i1")
        let gate = DispatchSemaphore(value: 0)
        async let blocked = blocking { try self.poll(dir, session: "s1", instance: "i1", gate: gate) }
        await waitFor { server.repliesBeingWritten == 1 }
        async let waiting = blocking { try self.poll(dir, session: "s1", instance: "i2") }
        server.enqueue(.submit(id: "r2", expectedSession: "claude:s1", text: "run the tests", expiresAt: .distantFuture), for: "claude:s1")
        let (_, body) = try await waiting
        #expect(try AgentBridgeCodec.decodeCommands(Data(body.utf8)).map(\.id) == ["r2"])
        gate.signal()
        _ = try? await blocked
    }

    enum Closing: CaseIterable, Sendable { case helloOnANewConnection, helloResuming, retireAll, retireInstallation, silence, stop }

    @Test(arguments: Closing.allCases)
    func aReplyClosedByTheBridgeIsLoggedOnceAndReportedByWhatClosedIt(_ closing: Closing) async throws {
        let (server, events, dir) = try makeServer(replyDeadline: 60)
        defer { server.stop() }
        let cuts = Cuts()
        server.onReplyCut { cuts.append($0) }
        try hello(dir)
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s1", text: Self.longText, expiresAt: .distantFuture), for: "claude:s1")
        let gate = DispatchSemaphore(value: 0)
        async let polled = blocking { try self.poll(dir, gate: gate) }
        let reported: AgentEvent? = closing == .stop ? nil : .undelivered(request: "r1", reason: "cut", handedOff: false, instance: "i1")
        await waitFor { server.repliesBeingWritten == 1 }
        switch closing {
        case .helloOnANewConnection: try hello(dir, connection: "c2")
        case .helloResuming: _ = try readyHello(dir, gap: true)
        case .retireAll: server.retire()
        case .retireInstallation: server.retire(installation: "inst-1")
        case .silence: server.silence(agents: ["claude"])
        case .stop: server.stop()
        }
        await waitFor { cuts.all.count == 1 }
        #expect(cuts.all.map(\.cause) == [.closed])
        if let reported { await waitFor { events.all.contains(reported) } }
        #expect(events.all.filter { if case .undelivered = $0 { true } else { false } } == (reported.map { [$0] } ?? []))
        gate.signal()
        _ = try? await polled
    }

    @Test func aParkedPollIsAnsweredWhenACommandArrives() async throws {
        let (server, _, dir) = try makeServer(pollHold: 200)
        defer { server.stop() }
        try hello(dir)
        async let polled = blocking { try self.poll(dir) }
        #expect(await waitFor { server.parkedPolls == 1 })
        server.enqueue(.status(id: "r2", expectedSession: "claude:s1", text: "Dictating"), for: "claude:s1")
        let (status, body) = try await polled
        #expect(status == 200)
        #expect(try AgentBridgeCodec.decodeCommands(Data(body.utf8)) == [.status(id: "r2", expectedSession: "s1", text: "Dictating")])
    }

    @Test func aParkedPollWithNothingToDoReturnsEmptyAfterTheHold() throws {
        let (server, _, dir) = try makeServer(pollHold: 0.4)
        defer { server.stop() }
        try hello(dir)
        let started = Date()
        let (status, body) = try poll(dir)
        #expect(status == 200)
        #expect(body == "[]")
        #expect(Date().timeIntervalSince(started) >= 0.35)
    }

    private func settles(_ server: AgentBridgeServer) -> Bool {
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline, server.nextWake != nil { usleep(20_000) }
        return server.nextWake == nil
    }

    @Test func anIdleBridgeSchedulesNoWake() throws {
        let (server, _, dir) = try makeServer(pollHold: 0.3)
        defer { server.stop() }
        try hello(dir)
        #expect(server.nextWake == nil)
        _ = try poll(dir)
        #expect(settles(server))
    }

    @Test func aParkedPollWakesTheBridgeOnlyAtItsDeadline() async throws {
        let (server, _, dir) = try makeServer(pollHold: 200)
        defer { server.stop() }
        try hello(dir)
        let started = Date()
        async let polled = blocking { try self.poll(dir) }
        #expect(await waitFor { server.parkedPolls == 1 })
        let parkedBy = Date()
        let wake = try #require(server.nextWake)
        #expect(wake.timeIntervalSince(started) >= 200)
        #expect(wake.timeIntervalSince(parkedBy) <= 200)
        server.enqueue(.status(id: "r1", expectedSession: "claude:s1", text: "Dictating"), for: "claude:s1")
        _ = try await polled
    }

    @Test func aStateWaitingForAConnectorThatIsNotPollingWakesNothing() async throws {
        let (server, _, dir) = try makeServer()
        defer { server.stop() }
        try hello(dir)
        server.enqueue(.status(id: "r1", expectedSession: "claude:s1", text: "Dictating"), for: "claude:s1")
        server.enqueue(.quiet(id: "r2", expectedSession: "claude:s9"), for: "claude:s9")
        await waitFor(within: .milliseconds(600)) { false }
        #expect(server.nextWake == nil)
        #expect(server.ticks == 0)
        let (_, body) = try poll(dir)
        #expect(body.contains("Dictating"))
    }

    @Test func aCommandForAConnectorWhoseSessionIsForgottenIsRefusedAtOnce() async throws {
        let (server, events, dir) = try makeServer(activeWindow: 2)
        defer { server.stop() }
        try hello(dir)
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s1", text: "x", expiresAt: .distantFuture), for: "claude:s1", instance: "i1")
        server.forget(session: "claude:s1")
        await waitFor { events.all.contains(where: { if case .undelivered("r1", _, _, _) = $0 { true } else { false } }) }
        #expect(events.all.contains(.undelivered(request: "r1", reason: "instanceGone", handedOff: false, instance: "i1")))
    }

    @Test func aCollectedCommandWakesTheBridgeAtItsAcknowledgmentDeadlineUntilItIsAcknowledged() throws {
        let ackTimeout: TimeInterval = 200
        let (server, _, dir) = try makeServer(ackTimeout: ackTimeout)
        defer { server.stop() }
        try hello(dir)
        server.enqueue(.status(id: "r1", expectedSession: "claude:s1", text: "Dictating"), for: "claude:s1")
        let started = Date()
        _ = try poll(dir)
        let wake = try #require(server.nextWake)
        let answeredBy = Date()
        #expect(wake.timeIntervalSince(started) >= ackTimeout)
        #expect(wake.timeIntervalSince(answeredBy) <= ackTimeout)
        let ack = #"{"op":"ack","request":"r1","instance":"i1","connection":"i1"}"#
        #expect(try request(dir, path: "/event", body: ack).0 == 200)
        #expect(settles(server))
    }

    @Test func aParkedPollKeepsItsConversationLiveBeyondTheActiveWindow() async throws {
        let (server, _, dir) = try makeServer(pollHold: 200, activeWindow: 0.5)
        defer { server.stop() }
        try hello(dir)
        async let polled = blocking { try self.poll(dir) }
        #expect(await waitFor { server.parkedPolls == 1 })
        #expect(server.isLive(session: "claude:s1"))
        #expect(server.liveSessions(["claude:s1"], at: Date().addingTimeInterval(1)) == ["claude:s1"])
        server.enqueue(.status(id: "r1", expectedSession: "claude:s1", text: "Dictating"), for: "claude:s1")
        _ = try await polled
    }

    @Test func aParkedPollWhoseConnectorHungUpNoLongerKeepsItsConversationLive() async throws {
        let (server, _, dir) = try makeServer(pollHold: 200, activeWindow: 0.5)
        defer { server.stop() }
        try hello(dir)
        let fd = try sendPoll(dir)
        #expect(await waitFor { server.parkedPolls == 1 })
        #expect(server.isLive(instance: "i1"))
        close(fd)
        #expect(await waitFor { server.parkedPolls == 0 })
        #expect(await waitFor { !server.isLive(instance: "i1") && !server.isLive(session: "claude:s1") })
    }

    @Test func aConnectorThatHangsUpIsReportedOnceItsConversationNoLongerReadsLive() async throws {
        final class Seen: @unchecked Sendable {
            let lock = NSLock()
            var live: [Bool] = []
        }
        let (server, _, dir) = try makeServer(pollHold: 200, activeWindow: 0.5)
        defer { server.stop() }
        let seen = Seen()
        server.onHangUp { _ in seen.lock.withLock { seen.live.append(server.isLive(instance: "i1")) } }
        try hello(dir)
        let fd = try sendPoll(dir)
        #expect(await waitFor { server.parkedPolls == 1 })
        #expect(seen.lock.withLock { seen.live }.isEmpty)
        close(fd)
        #expect(await waitFor { !seen.lock.withLock { seen.live }.isEmpty })
        #expect(!(await waitFor(within: .milliseconds(1200)) { seen.lock.withLock { seen.live.count > 1 } }))
        #expect(seen.lock.withLock { seen.live } == [false])
    }

    private func sendPoll(_ dir: URL, instance: String = "i1", session: String = "s1") throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let socketPath = dir.appendingPathComponent("bridge.sock").path
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in socketPath.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) } }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else {
            close(fd)
            throw POSIXError(.ECONNREFUSED)
        }
        let body = #"{"session":"\#(session)","instance":"\#(instance)","connection":"\#(instance)"}"#
        let raw = "POST /poll HTTP/1.1\r\nHost: ks\r\nAuthorization: Bearer secret\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        _ = raw.withCString { write(fd, $0, strlen($0)) }
        return fd
    }

    private func parkThenHangUp(_ server: AgentBridgeServer, _ dir: URL, instance: String = "i1", session: String = "s1") async throws {
        let fd = try sendPoll(dir, instance: instance, session: session)
        defer { close(fd) }
        try #require(await waitFor { server.parkedPolls == 1 })
    }

    @Test func aConnectorThatReplacesItsPollAtOnceIsNeverReportedAsHungUp() async throws {
        let clock = ManualAgentScheduler()
        let callbacks = DispatchQueue(label: "hang-up callbacks")
        let (server, _, dir) = try makeServer(pollHold: 200, activeWindow: 15, clock: clock)
        defer { server.stop() }
        let seen = HangUps()
        server.onHangUp(on: callbacks) { seen.record($0) }
        try hello(dir)
        try await parkThenHangUp(server, dir)
        try #require(await waitFor { server.parkedPolls == 0 && server.pendingHangUps == 1 })
        let replacement = try sendPoll(dir)
        defer { close(replacement) }
        try #require(await waitFor { server.parkedPolls == 1 })
        let checkAt = clock.now.addingTimeInterval(16)
        clock.advance(by: 14)
        #expect(server.pendingHangUps == 1)
        clock.advance(by: 2)
        #expect(server.liveSessions(["claude:s1"], at: checkAt) == ["claude:s1"])
        #expect(server.pendingHangUps == 0)
        #expect(callbacks.sync { seen.calls }.isEmpty)
        server.enqueue(.status(id: "r1", expectedSession: "claude:s1", text: "x"), for: "claude:s1")
        #expect(await waitFor { server.parkedPolls == 0 })
    }

    private final class HangUps: @unchecked Sendable {
        private(set) var calls: [Set<String>] = []
        func record(_ agents: Set<String>) { calls.append(agents) }
    }

    @Test func hangUpsCloseTogetherAreReportedForTheConnectorsThatStayedGone() async throws {
        let clock = ManualAgentScheduler()
        let callbacks = DispatchQueue(label: "hang-up callbacks")
        let (server, _, dir) = try makeServer(pollHold: 200, activeWindow: 0.5, clock: clock)
        defer { server.stop() }
        let seen = HangUps()
        server.onHangUp(on: callbacks) { seen.record($0) }
        try hello(dir)
        try hello(dir, session: "s2", instance: "i2")
        try await parkThenHangUp(server, dir)
        try #require(await waitFor { server.parkedPolls == 0 && server.pendingHangUps == 1 })
        clock.advance(by: 0.0625)
        try await parkThenHangUp(server, dir, instance: "i2", session: "s2")
        try #require(await waitFor { server.parkedPolls == 0 && server.pendingHangUps == 2 })
        clock.advance(by: 0.5625)
        #expect(server.pendingHangUps == 1)
        #expect(callbacks.sync { seen.calls } == [["claude"]])
        clock.advance(by: 0.0625)
        #expect(server.pendingHangUps == 0)
        #expect(callbacks.sync { seen.calls } == [["claude"], ["claude"]])
    }

    @Test func aHangUpJustBeforeAnEarlierOnesCheckIsStillReportedWhenItsOwnWindowEnds() async throws {
        let clock = ManualAgentScheduler()
        let callbacks = DispatchQueue(label: "hang-up callbacks")
        let (server, _, dir) = try makeServer(pollHold: 200, activeWindow: 0.5, clock: clock)
        defer { server.stop() }
        let seen = HangUps()
        server.onHangUp(on: callbacks) { seen.record($0) }
        try hello(dir)
        try hello(dir, session: "s2", instance: "i2", agent: "pi")
        try await parkThenHangUp(server, dir)
        try #require(await waitFor { server.parkedPolls == 0 && server.pendingHangUps == 1 })
        clock.advance(by: 0.25)
        try await parkThenHangUp(server, dir, instance: "i2", session: "s2")
        try #require(await waitFor { server.parkedPolls == 0 && server.pendingHangUps == 2 })
        clock.advance(by: 0.375)
        #expect(server.pendingHangUps == 1)
        #expect(callbacks.sync { seen.calls } == [["claude"]])
        clock.advance(by: 0.25)
        #expect(server.pendingHangUps == 0)
        #expect(callbacks.sync { seen.calls } == [["claude"], ["pi"]])
    }

    @Test func anUnacknowledgedCommandNeverReachesAnInstanceThatResumesAfterAGap() throws {
        let (server, events, dir) = try makeServer(pollHold: 0.3)
        defer { server.stop() }
        try hello(dir)
        server.enqueue(.submit(id: "r3", expectedSession: "claude:s1", text: "x", expiresAt: .distantFuture), for: "claude:s1")
        _ = try poll(dir)
        try hello(dir, instance: "i2")
        let (_, body) = try poll(dir, instance: "i2")
        #expect(body == "[]")
        #expect(events.all.contains(.undelivered(request: "r3", reason: "connectionGap", handedOff: true, instance: "i1")))
    }

    @Test func aQueuedCommandIsWithdrawnForReviewWhenTheConnectorResumesAfterAGap() throws {
        let (server, events, dir) = try makeServer(pollHold: 0.3)
        defer { server.stop() }
        _ = try readyHello(dir, gap: false)
        server.enqueue(.submit(id: "r7", expectedSession: "claude:s1", text: "x", expiresAt: .distantFuture), for: "claude:s1")
        _ = try readyHello(dir, connection: "c2", gap: true)
        let (_, body) = try poll(dir, connection: "c2")
        #expect(body == "[]")
        let gap = AgentEvent.undelivered(request: "r7", reason: "connectionGap", handedOff: false)
        let all = events.all
        #expect(all.contains(gap))
        let helloIndex = all.lastIndex { if case .hello = $0 { true } else { false } }
        #expect(all.firstIndex(of: gap).map { $0 < (helloIndex ?? -1) } == true)
    }

    @Test func aFreshHelloKeepsWhatWasQueuedForTheSession() throws {
        let (server, _, dir) = try makeServer(pollHold: 0.3)
        defer { server.stop() }
        server.enqueue(.submit(id: "r8", expectedSession: "claude:s1", text: "x", expiresAt: .distantFuture), for: "claude:s1")
        _ = try readyHello(dir, gap: false)
        let (_, body) = try poll(dir)
        #expect(try AgentBridgeCodec.decodeCommands(Data(body.utf8)).map(\.id) == ["r8"])
    }

    @Test func theAppReconcilesBeforeAHelloIsRegisteredOrAnswered() async throws {
        final class Gate: @unchecked Sendable {
            let lock = NSLock()
            var release: (@Sendable (String?) -> Void)?
        }
        let gate = Gate()
        let (server, _, dir) = try makeServer(onHello: { _, done in gate.lock.withLock { gate.release = done } })
        defer { server.stop() }
        async let answered = blocking { try self.readyHello(dir, gap: true) }
        await waitFor { gate.lock.withLock { gate.release != nil } }
        await waitFor(within: .milliseconds(200)) { false }
        #expect(!server.isLive(session: "claude:s1"))
        gate.lock.withLock { gate.release }?(nil)
        #expect(try await answered == 200)
        #expect(server.isLive(session: "claude:s1"))
    }

    @Test func aHelloStillBeingPreparedWhenTheInstallationIsRemovedIsRefused() async throws {
        final class Gate: @unchecked Sendable {
            let lock = NSLock()
            var release: (@Sendable (String?) -> Void)?
        }
        let gate = Gate()
        let installation = Installation()
        let (server, events, dir) = try makeServer(installation: installation, onHello: { _, done in gate.lock.withLock { gate.release = done } })
        defer { server.stop() }
        async let answered = blocking { try self.readyHello(dir, gap: false) }
        await waitFor { gate.lock.withLock { gate.release != nil } }
        installation.current = nil
        server.retire()
        gate.lock.withLock { gate.release }?(nil)
        #expect(try await answered == 403)
        #expect(!server.isLive(session: "claude:s1"))
        #expect(!events.all.contains { if case .hello = $0 { true } else { false } })
    }

    @Test func aHelloReleasesThatInstancesOwnParkedPoll() async throws {
        let (server, _, dir) = try makeServer(pollHold: 200)
        defer { server.stop() }
        _ = try readyHello(dir, gap: false)
        async let polled = blocking { try self.poll(dir) }
        #expect(await waitFor { server.parkedPolls == 1 })
        #expect(try readyHello(dir, connection: "c2", gap: true) == 200)
        #expect(server.parkedPolls == 0)
        #expect(server.nextWake == nil)
        let (status, body) = try await polled
        #expect(status == 200)
        #expect(body == "[]")
    }

    @MainActor
    @Test func aGapHelloDuringAnActiveTurnNeverReleasesTheQueuedTake() async throws {
        final class HubBox: @unchecked Sendable { weak var hub: AgentHub? }
        final class Registry: @unchecked Sendable { var status = "busy" }
        let box = HubBox()
        let registry = Registry()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ks-bridge-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let server = AgentBridgeServer(
            directory: dir, token: "secret", admits: { $1 == "inst-1" }, pollHold: 0.3, activeWindow: 5,
            onHello: { hello, done in Task { @MainActor in box.hub?.prepare(for: hello); done(nil) } }
        ) { event in Task { @MainActor in box.hub?.handle(event) } }
        try server.start()
        defer { server.stop() }
        let hub = AgentHub(transport: server, scan: {
            [ClaudeRegistryEntry(pid: 10, sessionId: "s1", cwd: "/src/keyscribe", name: nil, status: registry.status, waitingFor: nil)]
        }, scanDeadline: .seconds(30))
        box.hub = hub
        var notices: [AgentReceipt] = []
        hub.onNotice = { receipt, _, _ in notices.append(receipt) }
        let send = { (body: String) in try await blocking { try self.request(dir, path: "/event", body: body) } }
        let ready = #"{"op":"hello","protocol":3,"agent":"claude","instance":"i1","session":"s1","pid":1,"installation":"inst-1","features":["readiness"]"#

        _ = try await send(ready + #","idle":true,"gap":false,"connection":"c1"}"#)
        _ = try await blocking { try self.poll(dir, connection: "c1") }
        await hub.rescan()
        #expect(await hub.deliver("run the tests", to: "claude:s1") == .queued("keyscribe"))

        _ = try await send(ready + #","idle":false,"gap":true,"connection":"c2"}"#)
        registry.status = "idle"
        _ = try await send(#"{"op":"turnComplete","session":"s1","reason":"answer","instance":"i1","connection":"c2"}"#)
        await waitFor(within: .milliseconds(200)) { false }
        await hub.rescan()

        let (_, body) = try await blocking { try self.poll(dir, connection: "c2") }
        #expect(body == "[]")
        #expect(notices == [.kept("keyscribe", reason: .connectionGap)])
    }

    @Test func aGapInOneTerminalKeepsWhatWasAddressedToTheOther() throws {
        let (server, events, dir) = try makeServer(pollHold: 0.3)
        defer { server.stop() }
        _ = try readyHello(dir, instance: "left", gap: false)
        _ = try readyHello(dir, instance: "right", gap: false)
        server.enqueue(.submit(id: "r9", expectedSession: "claude:s1", text: "x", expiresAt: .distantFuture), for: "claude:s1", instance: "left")
        _ = try readyHello(dir, instance: "right", connection: "right-2", gap: true)
        let (_, left) = try poll(dir, instance: "left")
        #expect(try AgentBridgeCodec.decodeCommands(Data(left.utf8)).map(\.id) == ["r9"])
        #expect(!events.all.contains { if case .undelivered("r9", _, _, _) = $0 { true } else { false } })
    }

    @Test func anAcknowledgedCommandIsNotRedelivered() throws {
        let (server, _, dir) = try makeServer(pollHold: 0.3)
        defer { server.stop() }
        try hello(dir)
        server.enqueue(.submit(id: "r4", expectedSession: "claude:s1", text: "x", expiresAt: .distantFuture), for: "claude:s1")
        _ = try poll(dir)
        _ = try request(dir, path: "/event", body: #"{"op":"ack","request":"r4","instance":"i1","connection":"i1"}"#)
        try hello(dir, instance: "i2")
        let (_, body) = try poll(dir, instance: "i2")
        #expect(body == "[]")
    }

    @Test func aPollFromAnInstanceTheBridgeDoesNotKnowIsToldToRegister() throws {
        let (server, _, dir) = try makeServer(pollHold: 0.3)
        defer { server.stop() }
        let (status, _) = try poll(dir)
        #expect(status == 409)
        try hello(dir)
        let (after, _) = try poll(dir)
        #expect(after == 200)
    }

    @Test func aCommandForAnInstanceThatWentAwayIsRefusedToTheApp() throws {
        let (server, events, dir) = try makeServer(pollHold: 0.3)
        defer { server.stop() }
        try hello(dir, instance: "old")
        server.enqueue(.submit(id: "r6", expectedSession: "claude:s1", text: "x", expiresAt: .distantFuture), for: "claude:s1", instance: "old")
        let deadline = Date().addingTimeInterval(60)
        let notSent = AgentEvent.undelivered(request: "r6", reason: "instanceGone", handedOff: false, instance: "old")
        while Date() < deadline, !events.all.contains(notSent) { usleep(50_000) }
        #expect(events.all.contains(notSent))
    }

    @Test func aCommandCanTargetOneOfTwoTerminalsSharingASession() async throws {
        let clock = ManualAgentScheduler()
        let (server, _, dir) = try makeServer(pollHold: 0.3, clock: clock)
        defer { server.stop() }
        try hello(dir, instance: "left")
        try hello(dir, instance: "right")
        server.enqueue(.submit(id: "r5", expectedSession: "claude:s1", text: "x", expiresAt: .distantFuture), for: "claude:s1", instance: "left")
        let rightPoll = Task { try await blocking { try self.poll(dir, instance: "right") } }
        try #require(await waitFor { server.parkedPolls == 1 })
        clock.advance(by: 0.375)
        let (_, right) = try await rightPoll.value
        #expect(right == "[]")
        let (_, left) = try poll(dir, instance: "left")
        #expect(try AgentBridgeCodec.decodeCommands(Data(left.utf8)).map(\.id) == ["r5"])
    }

    @Test func aHelloOnAnotherProtocolIsRejectedWithoutRegistering() throws {
        let (server, events, dir) = try makeServer()
        defer { server.stop() }
        let old = #"{"op":"hello","protocol":1,"agent":"claude","instance":"i1","session":"s1","pid":1,"connection":"c1"}"#
        #expect(try request(dir, path: "/event", body: old).0 == 426)
        let unbound = #"{"op":"hello","protocol":3,"agent":"claude","instance":"i1","session":"s1","pid":1,"installation":"inst-1"}"#
        #expect(try request(dir, path: "/event", body: unbound).0 == 400)
        #expect(events.all.isEmpty)
        #expect(!server.isLive(session: "claude:s1"))
        #expect(try poll(dir).0 == 409)
    }

    @Test func messagesFromASupersededConnectionNeverReachTheApp() throws {
        let (server, events, dir) = try makeServer(pollHold: 0.3)
        defer { server.stop() }
        try hello(dir, connection: "c1")
        try hello(dir, connection: "c2")
        let stale = #"{"op":"typed","session":"s1","prompts":1,"instance":"i1","connection":"c1"}"#
        #expect(try request(dir, path: "/event", body: stale).0 == 409)
        let anonymous = #"{"op":"typed","session":"s1","prompts":1}"#
        #expect(try request(dir, path: "/event", body: anonymous).0 == 409)
        #expect(try poll(dir, connection: "c1").0 == 409)
        #expect(!events.all.contains(.typed(session: "claude:s1", prompts: 1)))

        let current = #"{"op":"typed","session":"s1","prompts":2,"instance":"i1","connection":"c2"}"#
        #expect(try request(dir, path: "/event", body: current).0 == 200)
        #expect(events.all.contains(.typed(session: "claude:s1", prompts: 2)))
    }

    @Test func aCommandTheOldConnectionCollectedStaysUncertainEvenIfItsAckArrivesLate() throws {
        let (server, events, dir) = try makeServer(pollHold: 0.3)
        defer { server.stop() }
        try hello(dir, connection: "c1")
        server.enqueue(.submit(id: "r1", expectedSession: "claude:s1", text: "x", expiresAt: .distantFuture), for: "claude:s1")
        _ = try poll(dir, connection: "c1")
        _ = try readyHello(dir, connection: "c2", gap: false)
        #expect(events.all.contains(.undelivered(request: "r1", reason: "connectionGap", handedOff: true, instance: "i1")))
        let late = #"{"op":"ack","request":"r1","instance":"i1","connection":"c1"}"#
        #expect(try request(dir, path: "/event", body: late).0 == 409)
        #expect(!events.all.contains(.ack(request: "r1")))
        #expect(try poll(dir, connection: "c2").1 == "[]")
    }

    @Test func aHelloFromAnotherOrARemovedInstallationIsRefusedWithoutRegistering() throws {
        let installation = Installation()
        let (server, events, dir) = try makeServer(installation: installation)
        defer { server.stop() }
        #expect(try hello(dir, installation: "inst-0") == 403)
        let unmarked = #"{"op":"hello","protocol":3,"agent":"claude","instance":"i1","session":"s1","pid":1,"connection":"c1"}"#
        #expect(try request(dir, path: "/event", body: unmarked).0 == 403)
        installation.current = nil
        #expect(try hello(dir) == 403)
        #expect(try poll(dir).0 == 409)
        #expect(events.all.isEmpty)
        installation.current = "inst-1"
        #expect(try hello(dir) == 200)
    }

    @Test func retiringAnswersWaitingPollsWithRetireAndWithdrawsEveryCommand() async throws {
        let (server, events, dir) = try makeServer(pollHold: 200)
        defer { server.stop() }
        try hello(dir)
        try hello(dir, session: "s2", instance: "i2")
        server.enqueue(.submit(id: "r2", expectedSession: "claude:s2", text: "x", expiresAt: .distantFuture), for: "claude:s2")
        async let polled = blocking { try self.poll(dir) }
        #expect(await waitFor { server.parkedPolls == 1 })
        server.retire()
        let (status, body) = try await polled
        #expect(status == 200)
        let frame = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [[String: Any]]
        #expect(frame?.map { $0["op"] as? String } == ["retire"])
        #expect(events.all.contains(.undelivered(request: "r2", reason: "retired", handedOff: false)))
        #expect(try poll(dir, session: "s2", instance: "i2").0 == 409)
        #expect(!server.isLive(session: "claude:s1"))
    }

    @Test func aClientThatHangsUpBeforeTheBridgeAcceptsItDoesNotTakeTheAppDown() throws {
        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let answered = DispatchSemaphore(value: 0)
        let (server, _, dir) = try makeServer(onHello: { _, done in
            entered.signal()
            gate.wait()
            done(nil)
        })
        defer { server.stop() }
        nonisolated(unsafe) var greeted = 0
        DispatchQueue.global().async {
            greeted = (try? self.hello(dir)) ?? -1
            answered.signal()
        }
        #expect(entered.wait(timeout: .now() + 5) == .success)
        try hangUpAfterSending(dir, path: "/event", body: #"{"op":"explode"}"#)
        gate.signal()
        #expect(answered.wait(timeout: .now() + 10) == .success)
        #expect(greeted == 200)
        #expect(try request(dir, path: "/event", body: #"{"op":"explode"}"#).0 == 400)
    }

    private func hangUpAfterSending(_ dir: URL, path: String, body: String) throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let socketPath = dir.appendingPathComponent("bridge.sock").path
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            socketPath.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }
        let raw = "POST \(path) HTTP/1.1\r\nHost: ks\r\nAuthorization: Bearer secret\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        _ = raw.withCString { write(fd, $0, strlen($0)) }
    }

    @Test func malformedEventsAreRejectedWithoutReachingTheApp() throws {
        let (server, events, dir) = try makeServer()
        defer { server.stop() }
        let (status, _) = try request(dir, path: "/event", body: #"{"op":"explode"}"#)
        #expect(status == 400)
        #expect(events.all.isEmpty)
    }
}
