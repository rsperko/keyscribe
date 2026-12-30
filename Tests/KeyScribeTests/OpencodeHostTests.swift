import Foundation
import Network
import KeyScribeKit
import Testing
@testable import KeyScribeApp

@MainActor
@Suite(.serialized)
struct OpencodeHostTests {
    nonisolated static let service = OpencodeService(url: URL(string: "http://127.0.0.1:49374")!, password: "pw", pid: 4242, version: "2.3.2")
    nonisolated static let instance = "/Users/me/.local/state/opencode"

    final class FakeStream: OpencodeStream, @unchecked Sendable {
        let onEvent: @Sendable (OpencodeEvent) -> Void
        let onClose: @Sendable () -> Void
        var cancelled = false

        init(onEvent: @escaping @Sendable (OpencodeEvent) -> Void, onClose: @escaping @Sendable () -> Void) {
            self.onEvent = onEvent
            self.onClose = onClose
        }

        func cancel() { cancelled = true }

        func emit(_ type: String, id: String = "evt_x", location: Bool = true, _ data: String) {
            let place = location ? #","location":{"directory":"/w"}"# : ""
            if let event = OpencodeEvent(Data(#"{"id":"\#(id)","created":100,"type":"\#(type)"\#(place),"data":\#(data)}"#.utf8)) { onEvent(event) }
        }

        func inbox(_ action: String, message: String, session: String = "ses_shown", id: String = "evt_inbox") {
            emit("session.inbox.\(action)", id: id, #"{"sessionID":"\#(session)","inboxID":"\#(message)","item":{"type":"user","payload":{"text":"same words"}}}"#)
        }

        func step(_ event: String, id: String = "evt_x", session: String = "ses_shown", text: String = "") {
            emit("session.\(event)", id: id, #"{"sessionID":"\#(session)","text":"\#(text)"}"#)
        }
    }

    final class FakeOpencode: OpencodeTransport, @unchecked Sendable {
        let lock = NSLock()
        var sessions = [session("ses_shown", "Fix the login bug"), session("ses_old", "Old idea"), session("ses_busy", "Busy work")]
        var active: [String] = ["ses_busy"]
        var permissions: [String: String] = [:]
        var forms: [String: String] = [:]
        var parents: [String: String] = [:]
        var messages: [String: String] = [:]
        var inbox: [String: [String]] = [:]
        var promptStatus = 200
        var promptReply: String?
        var beforePrompt: (@MainActor () async -> Void)?
        var duringPrompt: (@MainActor () async -> Void)?
        var duringSeed: (@MainActor () async -> Void)?
        var down = false
        var calls: [(method: String, path: String, body: [String: Any]?)] = []
        var streams: [FakeStream] = []

        static func session(_ id: String, _ title: String, extra: String = "") -> String {
            #"{"id":"\#(id)","projectID":"p","title":"\#(title)","time":{"created":1795104277032,"updated":1}\#(extra),"location":{"directory":"/work/app"}}"#
        }

        func call(
            _ method: String, _ path: String, body: Data?, to service: OpencodeService, timeout: TimeInterval, authority: AgentSendAuthority?
        ) async -> OpencodeCall {
            let prompt = path.hasSuffix("/prompt")
            if prompt { await lock.withLock { beforePrompt }?() }
            guard !Task.isCancelled, authority?.isLive != false else { return .withdrawn }
            let decoded = body.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
            lock.withLock { calls.append((method, path, decoded)) }
            if prompt { await lock.withLock { duringPrompt }?() }
            if path.hasSuffix("/form") { await lock.withLock { duringSeed }?() }
            return lock.withLock {
                if down { return .unanswered }
                let route = path.split(separator: "?").first.map(String.init) ?? path
                func ok(_ json: String) -> OpencodeCall { .answered(OpencodeReply(status: 200, body: Data(json.utf8))) }
                switch (method, route) {
                case ("GET", "/api/session"): return ok(#"{"data":[\#(sessions.joined(separator: ","))],"cursor":{}}"#)
                case ("GET", "/api/session/active"):
                    return ok(#"{"data":{\#(active.map { #""\#($0)":{"type":"running"}"# }.joined(separator: ","))}}"#)
                default: break
                }
                let parts = route.split(separator: "/").map(String.init)
                if method == "POST", parts.count == 4, parts[3] == "prompt" {
                    let id = (decoded?["id"] as? String) ?? ""
                    return .answered(OpencodeReply(status: promptStatus, body: Data((promptReply ?? #"{"data":{"id":"\#(id)","type":"user"}}"#).utf8)))
                }
                if method == "GET", parts.count >= 3 {
                    let session = parts[2]
                    if parts.count == 3 {
                        let parent = parents[session].map { #","parentID":"\#($0)""# } ?? ""
                        return ok(#"{"data":{"id":"\#(session)"\#(parent)}}"#)
                    }
                    if parts.count == 4, parts[3] == "permission" { return ok(#"{"data":\#(permissions[session] ?? "[]")}"#) }
                    if parts.count == 4, parts[3] == "form" { return ok(#"{"data":\#(forms[session] ?? "[]")}"#) }
                }
                if method == "PATCH", parts.count == 3 { return ok(#"{"data":{}}"#) }
                if method == "GET", parts.count == 5, parts[3] == "message" {
                    guard let found = messages[parts[4]] else { return .answered(OpencodeReply(status: 404, body: Data(#"{"_tag":"MessageNotFoundError"}"#.utf8))) }
                    return ok(#"{"data":\#(found)}"#)
                }
                if method == "GET", parts.count == 4, parts[3] == "message" { return ok(messages["list:" + parts[2]] ?? #"{"data":[]}"#) }
                if method == "GET", parts.count == 4, parts[3] == "inbox" {
                    return ok(#"{"data":[\#((inbox[parts[2]] ?? []).map { #"{"id":"\#($0)"}"# }.joined(separator: ","))]}"#)
                }
                return .answered(OpencodeReply(status: 404, body: Data(#"{"_tag":"NotFound"}"#.utf8)))
            }
        }

        func stream(
            from service: OpencodeService, onEvent: @escaping @Sendable (OpencodeEvent) -> Void, onClose: @escaping @Sendable () -> Void
        ) -> any OpencodeStream {
            let stream = FakeStream(onEvent: onEvent, onClose: onClose)
            lock.withLock { streams.append(stream) }
            return stream
        }

        var lastPrompt: [String: Any]? { lock.withLock { calls.last { $0.path.hasSuffix("/prompt") }?.body } }
    }

    final class Changes {
        var all: [AgentHostChange] = []
        var listings: Int { all.filter { $0 == .listing }.count }
        var events: [AgentEvent] { all.compactMap { if case .event(let event) = $0 { event } else { nil } } }
    }

    func host(
        _ fake: FakeOpencode, running: Bool = true, panes: [Int: String] = [4001: "OC | Fix the login bug"], showsTitle: Bool = true,
        front: (app: AgentHostApp, title: String)? = nil, version: String? = "2.3.2", now: @escaping () -> Date = Date.init
    ) -> OpencodeHost {
        OpencodeHost(
            instance: Self.instance, service: { running ? Self.service : nil }, transport: fake, installed: { true }, version: { version },
            panes: { _ in HostPanes(panes: panes.map { HostPane(pid: $0.key, title: $0.value) }) }, showsWindowTitle: { showsTitle }, frontmost: { front }, now: now)
    }

    func location(_ id: String) -> AgentHostLocation { AgentHostLocation(host: "opencode", instance: Self.instance, native: id) }

    func sessions(_ scan: AgentHostScan) -> [AgentSession] {
        guard case .found(let sessions, _, _, _, _, _) = scan else { return [] }
        return sessions
    }

    @Test func withoutARunningServiceTheListIsUnreadable() async {
        let opencode = host(FakeOpencode(), running: false)
        guard case .unreadable(let why) = await opencode.scan() else { Issue.record("expected unreadable"); return }
        #expect(why == OpencodeHost.notRunning)
        #expect(opencode.isClosed)
    }

    @Test func anInstallOlderThanTheFirstSupportedOneSaysSoRatherThanNotRunning() async {
        for (version, expected) in [("1.4.3", OpencodeHost.tooOld), ("2.0.0", OpencodeHost.notRunning)] {
            let opencode = host(FakeOpencode(), running: false, version: version)
            guard case .unreadable(let why) = await opencode.scan() else { Issue.record("expected unreadable"); continue }
            #expect(why == expected)
        }
        let unknown = host(FakeOpencode(), running: false, version: nil)
        guard case .unreadable(let why) = await unknown.scan() else { Issue.record("expected unreadable"); return }
        #expect(why == OpencodeHost.notRunning)
    }

    @Test func aServiceThatDoesNotAnswerIsUnreadableNotEmpty() async {
        let fake = FakeOpencode()
        fake.down = true
        guard case .unreadable = await host(fake).scan() else { Issue.record("expected unreadable"); return }
    }

    @Test func listsTheSessionsATerminalShowsOrThatWorkOrAskButNotOldIdleOnes() async {
        let fake = FakeOpencode()
        fake.forms["ses_child"] = #"[{"id":"frm_1","sessionID":"ses_child","title":"Pick","fields":[],"state":{"status":"pending"}}]"#
        fake.parents = ["ses_child": "ses_middle", "ses_middle": "ses_asks"]
        fake.active.append("ses_child")
        fake.sessions.append(FakeOpencode.session("ses_asks", "Asking"))
        let opencode = host(fake)
        let changes = Changes()
        opencode.watch { changes.all.append($0) }
        _ = await opencode.scan()
        #expect(await waitFor { changes.listings == 1 })
        let listed = sessions(await opencode.scan())
        #expect(Set(listed.map(\.id)) == ["ses_shown", "ses_busy", "ses_asks"])
        #expect(listed.first { $0.id == "ses_shown" }?.pid == 4001)
        #expect(listed.first { $0.id == "ses_shown" }?.state == .idle)
        #expect(listed.first { $0.id == "ses_busy" }?.state == .working)
        #expect(listed.first { $0.id == "ses_asks" }?.state == .waitingQuestion)
        #expect(await opencode.deliver("go", images: [], request: "child-is-asking", to: location("ses_asks")) == .accepted)
        #expect(fake.calls.contains { $0.path == "/api/session/ses_child/form" })
        #expect(listed.allSatisfy { $0.host?.instance == Self.instance && $0.cwd == "/work/app" })
    }

    @Test func subagentAndArchivedSessionsAreNeverListed() async {
        let fake = FakeOpencode()
        fake.sessions = [FakeOpencode.session("ses_child", "Child", extra: #","parentID":"ses_busy""#), FakeOpencode.session("ses_busy", "Busy")]
        fake.active = ["ses_child", "ses_busy"]
        #expect(sessions(await host(fake, panes: [:]).scan()).map(\.id) == ["ses_busy"])
    }

    @Test func aStaleWindowTitleNamesNothingWhileTheTUITitleIsOff() async {
        let listed = sessions(await host(FakeOpencode(), showsTitle: false).scan())
        #expect(listed.map(\.id) == ["ses_busy"])
        #expect(listed.allSatisfy { $0.pid == nil })
    }

    @Test func titlesOpencodeGeneratedReachAConversationOnlyAfterAVerb() async {
        let fake = FakeOpencode()
        let opencode = host(fake)
        let changes = Changes()
        opencode.watch { changes.all.append($0) }
        _ = await opencode.scan()
        #expect(await waitFor { changes.listings == 1 })
        fake.streams.last?.emit("session.renamed", location: false, #"{"sessionID":"ses_busy","title":"Busy work"}"#)
        #expect(await waitFor { changes.listings == 2 })
        guard case .found(_, let titles, let shownInstead, _, _, _) = await opencode.scan() else { Issue.record("no list"); return }
        #expect(titles == [location("ses_busy").conversationKey: "Busy work"])
        #expect(shownInstead == [location("ses_shown").conversationKey: "Fix the login bug"])
    }

    @Test func aDictationGoesAsASteerWithOurMessageIdAndImages() async {
        let fake = FakeOpencode()
        let opencode = host(fake)
        _ = await opencode.scan()
        let answer = await opencode.deliver("add tests", images: ["/tmp/shot.png"], request: "R1", to: location("ses_busy"))
        #expect(answer == .accepted)
        let body = fake.lastPrompt
        #expect(body?["id"] as? String == "msg_keyscribe_R1")
        #expect(body?["text"] as? String == "add tests")
        #expect(body?["delivery"] as? String == "steer")
        #expect((body?["files"] as? [[String: Any]])?.first?["uri"] as? String == "file:///tmp/shot.png")
        #expect(fake.calls.contains { $0.method == "POST" && $0.path == "/api/session/ses_busy/prompt" })
    }

    @Test func aDictationForASessionWaitingOnTheUserIsQueuedBehindThatPrompt() async {
        let fake = FakeOpencode()
        fake.permissions["ses_busy"] = #"[{"id":"per_1","sessionID":"ses_busy","action":"shell","resources":["rm -rf build"]}]"#
        let opencode = host(fake)
        let changes = Changes()
        opencode.watch { changes.all.append($0) }
        _ = await opencode.scan()
        #expect(await waitFor { changes.listings == 1 })
        #expect(await opencode.deliver("go", images: [], request: "R2", to: location("ses_busy")) == .queued)
    }

    @Test func aMissingSessionIsRefusedAndAnUnansweredSendIsUncertain() async {
        let fake = FakeOpencode()
        let opencode = host(fake)
        _ = await opencode.scan()
        fake.promptStatus = 404
        fake.promptReply = #"{"_tag":"SessionNotFoundError","message":"gone"}"#
        guard case .refused = await opencode.deliver("x", images: [], request: "R3", to: location("ses_gone")) else { Issue.record("not refused"); return }
        fake.down = true
        #expect(await opencode.deliver("x", images: [], request: "R4", to: location("ses_busy")) == .uncertain)
        fake.down = false
        fake.promptStatus = 500
        fake.promptReply = "{}"
        #expect(await opencode.deliver("x", images: [], request: "R5", to: location("ses_busy")) == .uncertain)
    }

    @Test func aLocationOfAnotherHostOrInstanceIsNeverSentTo() async {
        let fake = FakeOpencode()
        let opencode = host(fake)
        _ = await opencode.scan()
        let other = AgentHostLocation(host: "opencode", instance: "/elsewhere", native: "ses_busy")
        guard case .refused = await opencode.deliver("x", images: [], request: "R6", to: other) else { Issue.record("not refused"); return }
        #expect(!fake.calls.contains { $0.path.hasSuffix("/prompt") })
    }

    @Test func noServiceRefusesTheSendWithoutCallingAnything() async {
        let fake = FakeOpencode()
        let opencode = host(fake, running: false)
        _ = await opencode.scan()
        guard case .refused(let why) = await opencode.deliver("x", images: [], request: "R7", to: location("ses_busy"))
        else { Issue.record("not refused"); return }
        #expect(why == OpencodeHost.notRunning)
        #expect(fake.calls.isEmpty)
    }

    @Test func confirmFindsOurMessageInTheConversationOrStillInItsInbox() async {
        let fake = FakeOpencode()
        let opencode = host(fake)
        _ = await opencode.scan()
        fake.messages["msg_keyscribe_R8"] = #"{"id":"msg_keyscribe_R8","type":"user","text":"x"}"#
        #expect(await opencode.confirm(request: "R8", at: location("ses_busy")) == true)
        fake.inbox["ses_busy"] = ["msg_keyscribe_R9"]
        #expect(await opencode.confirm(request: "R9", at: location("ses_busy")) == true)
        #expect(await opencode.confirm(request: "R10", at: location("ses_busy")) == false)
        fake.down = true
        #expect(await opencode.confirm(request: "R10", at: location("ses_busy")) == nil)
    }

    @Test func watchingReportsTurnsRepliesPromptsAndStatesAsTheyHappen() async {
        let fake = FakeOpencode()
        let opencode = host(fake)
        let changes = Changes()
        opencode.watch { changes.all.append($0) }
        _ = await opencode.scan()
        #expect(await waitFor { changes.listings == 1 })
        #expect(opencode.reportsTurns(at: location("ses_busy")))
        let stream = try! #require(fake.streams.last)
        stream.emit("session.execution.started", id: "evt_t", #"{"sessionID":"ses_shown"}"#)
        stream.emit("permission.asked", #"{"id":"per_1","sessionID":"ses_shown","action":"shell","resources":["make"]}"#)
        stream.emit("permission.replied", #"{"sessionID":"ses_shown","requestID":"per_1","reply":"once"}"#)
        stream.emit("session.text.ended", #"{"sessionID":"ses_shown","text":"done"}"#)
        stream.emit("session.execution.succeeded", #"{"sessionID":"ses_shown"}"#)
        let key = location("ses_shown").conversationKey
        #expect(await waitFor { changes.all.contains(.state(location("ses_shown"), .idle)) })
        #expect(changes.events == [
            .turnStarted(session: key, turn: "evt_t"),
            .waiting(session: key, prompt: AgentPrompt(kind: "confirm", tool: "shell", detail: "make")),
            .waiting(session: key, prompt: nil),
            .turnComplete(session: key, reason: "complete", answer: "done", turn: "evt_t"),
        ])
        let states = changes.all.compactMap { if case .state(let at, let state) = $0, at == location("ses_shown") { state } else { nil } }
        #expect(states == [.working, .waitingApproval, .working, .idle])
        #expect(!changes.all.dropFirst().contains(.listing))
    }

    enum StreamCase: String, CaseIterable, Sendable {
        case live, firstSeed, attachedMidTurn, reconnectStillRunning, endedInGap, endedWhileSeeding, unreadIdle, replacedInGap
    }

    @Test(arguments: [0, 1, 2, 3, 4], StreamCase.allCases)
    func aReplyFollowsTheExactMessageAcrossThePOSTAndSeedBoundaries(eventsBeforeAnswer: Int, streamCase: StreamCase) async throws {
        let fake = FakeOpencode()
        let clock = AgentHubTests.Clock()
        let opencode = host(fake, now: { clock.now })
        let firstSeed = streamCase == .firstSeed
        let seed = AgentHostTests.Gate()
        seed.closed = firstSeed
        fake.duringSeed = { await seed.pass() }
        let post = AgentHostTests.Gate()
        post.closed = true
        fake.duringPrompt = { await post.pass() }
        let hub = AgentHub(
            transport: AgentHubTests.FakeTransport(), discovery: [], receiptTimeout: waitForLimit * 10,
            scanDeadline: waitForLimit * 10, hosts: [AgentHostIntegration(kind: OpencodeHost.kind, make: { opencode })], hostAllowed: { _ in true })
        defer { post.open(); seed.open(); hub.stop() }
        var replies: [(origin: String?, answer: String)] = []
        hub.onResult = { _, _, answer, _, origin, _ in replies.append((origin, answer)) }
        var endings: [(origin: String?, body: String)] = []
        hub.onEnded = { _, _, body, _, origin in endings.append((origin, body)) }
        var scans = 0
        hub.onScanned = { scans += 1 }
        if streamCase == .attachedMidTurn { fake.active.append("ses_shown") }
        await hub.rescan()
        if firstSeed {
            try #require(await waitFor { seed.waiting == 1 })
        } else {
            try #require(await waitFor { scans >= 2 })
        }
        let initial = try #require(fake.streams.last)
        let session = AgentSessionID.make(agent: OpencodeHost.kind.id, native: location("ses_shown").conversationKey)
        let delivery = Task { await hub.deliver("same words", to: session, request: "wanted") }
        try #require(await waitFor { post.waiting == 1 })
        var typed = 0
        if streamCase != .attachedMidTurn {
            initial.inbox("enqueued", message: "msg_typed")
            initial.step("execution.started", id: "evt_typed")
            initial.inbox("delivered", message: "msg_typed")
            initial.step("text.ended", text: "typed reply")
            initial.step("execution.succeeded")
            typed += 1
        }
        let message = OpencodeMessages.messageId(request: "wanted")
        let answer = "dictated reply"
        func barrier(on stream: FakeStream) async throws {
            typed += 1
            stream.inbox("enqueued", message: "msg_barrier_\(typed)")
            try #require(await waitFor { hub.typedCount(session) == typed })
        }
        func finishTurn() async throws {
            switch streamCase {
            case .live, .firstSeed, .attachedMidTurn:
                initial.step("text.ended", text: answer)
                initial.step("execution.succeeded")
            case .reconnectStillRunning, .endedInGap, .endedWhileSeeding, .unreadIdle, .replacedInGap:
                initial.step("text.ended", text: "stale step")
                try await barrier(on: initial)
                if streamCase != .endedInGap { fake.active.append("ses_shown") }
                if streamCase == .replacedInGap || streamCase == .endedWhileSeeding {
                    fake.messages["list:ses_shown"] = #"{"data":[{"type":"idle","time":{"created":101}}]}"#
                } else if streamCase == .unreadIdle {
                    fake.messages["list:ses_shown"] = #"{"data":[{"type":"idle"}]}"#
                }
                seed.closed = true
                clock.now += HostDiscovery.fallbackInterval
                initial.onClose()
                try #require(await waitFor { initial.cancelled && fake.streams.count == 2 && seed.waiting == 1 })
                let resumed = try #require(fake.streams.last)
                if streamCase == .endedWhileSeeding {
                    fake.duringPrompt = nil
                    guard case .sent = await hub.deliver("same words", to: session, request: "steered") else {
                        Issue.record("send during reseed did not succeed")
                        return
                    }
                    let steered = OpencodeMessages.messageId(request: "steered")
                    resumed.inbox("enqueued", message: steered)
                    resumed.inbox("delivered", message: steered, id: "evt_steered")
                    resumed.step("text.ended", text: answer)
                    resumed.step("execution.succeeded")
                }
                seed.open()
                try await barrier(on: resumed)
                if streamCase == .reconnectStillRunning || streamCase == .replacedInGap {
                    resumed.step("text.ended", text: streamCase == .replacedInGap ? "unrelated later answer" : answer)
                    resumed.step("execution.succeeded")
                    try await barrier(on: resumed)
                }
            }
        }
        let events: [() async throws -> Void] = [
            { if streamCase != .attachedMidTurn { initial.inbox("enqueued", message: message) } },
            { if streamCase != .attachedMidTurn { initial.step("execution.started", id: "evt_wanted") } },
            { initial.inbox("delivered", message: message, id: "evt_took_it") },
            { try await finishTurn() },
        ]
        for emit in events.prefix(eventsBeforeAnswer) { try await emit() }
        if !firstSeed { try await barrier(on: try #require(fake.streams.last)) }
        post.open()
        guard case .sent = await delivery.value else { Issue.record("send did not succeed"); return }
        for emit in events.dropFirst(eventsBeforeAnswer) { try await emit() }
        seed.open()
        try await barrier(on: try #require(fake.streams.last))
        let lost = [.endedInGap, .endedWhileSeeding, .unreadIdle, .replacedInGap].contains(streamCase)
        if lost {
            try #require(await waitFor { !endings.isEmpty })
            #expect(endings.map(\.origin) == ["wanted"])
            #expect(endings.map(\.body) == ["Disconnected before it finished."])
        } else {
            #expect(endings.isEmpty)
        }
        let expected = streamCase == .endedWhileSeeding ? "steered" : lost ? nil : "wanted"
        if let expected {
            try #require(await waitFor { !replies.isEmpty })
            #expect(replies.map(\.origin) == [expected])
            #expect(replies.map(\.answer) == [answer])
        } else {
            #expect(replies.isEmpty)
        }
        if [.reconnectStillRunning, .unreadIdle, .replacedInGap].contains(streamCase) {
            let paths = fake.calls.map(\.path)
            let idle = try #require(paths.lastIndex(of: "/api/session/ses_shown/message?type=idle&limit=1&order=desc"))
            let prompts = try #require(paths.lastIndex(of: "/api/session/ses_shown/form"))
            #expect(idle < prompts)
        }
    }

    final class Enrollment {
        var allowed = false
    }

    @Test func discoveryNeverContactsOpenCodeUntilOnAndClosesAndClearsItWhenOff() async throws {
        let fake = FakeOpencode()
        let opencode = host(fake)
        let changes = Changes()
        let enrollment = Enrollment()
        let discovery = HostDiscovery(AgentHostIntegration(kind: OpencodeHost.kind, make: { opencode }), allowed: { enrollment.allowed })
        func scan() async -> AgentScan { await discovery.scan(rereadingTitles: false, reusingProcesses: false) }
        opencode.watch { changes.all.append($0) }
        #expect(await scan() == .found([]))
        #expect(fake.calls.isEmpty && fake.streams.isEmpty)
        enrollment.allowed = true
        _ = await scan()
        try #require(await waitFor { changes.listings == 1 })
        let first = try #require(fake.streams.last)
        first.emit("session.renamed", location: false, #"{"sessionID":"ses_busy","title":"Busy work"}"#)
        try #require(await waitFor { changes.listings == 2 })
        enrollment.allowed = false
        #expect(await scan() == .found([]))
        #expect(first.cancelled)
        let calls = fake.calls.count
        #expect(await opencode.deliver("go", images: [], request: "off", to: location("ses_busy")) == .withdrawn)
        #expect(await opencode.confirm(request: "off", at: location("ses_busy")) == nil)
        #expect(fake.calls.count == calls)
        enrollment.allowed = true
        guard case .found(_, let extras) = await scan() else { Issue.record("no list"); return }
        #expect(extras.places.values.flatMap(\.labels).first { $0.text == "Busy work" }?.onlyAfterVerb == true)
        try #require(await waitFor { changes.listings == 3 })
        #expect(fake.streams.count == 2)
        #expect(fake.streams.last?.cancelled == false)
    }

    @Test func anEarlyStreamCloseWaitsForAnOrdinaryScanAfterTheFallbackInterval() async throws {
        let fake = FakeOpencode()
        let clock = AgentHubTests.Clock()
        let opencode = host(fake, now: { clock.now })
        let changes = Changes()
        let discovery = HostDiscovery(
            AgentHostIntegration(kind: OpencodeHost.kind, make: { opencode }), allowed: { true }, now: { clock.now })
        opencode.watch {
            changes.all.append($0)
            if $0 == .listing { discovery.expect() }
        }
        _ = await discovery.scan(rereadingTitles: false, reusingProcesses: false)
        try #require(await waitFor { changes.listings == 1 })
        let first = try #require(fake.streams.last)
        first.onClose()
        try #require(await waitFor { first.cancelled })
        #expect(changes.listings == 1)
        _ = await discovery.scan(rereadingTitles: false, reusingProcesses: false)
        #expect(fake.streams.count == 1)
        clock.now += HostDiscovery.fallbackInterval
        discovery.want()
        _ = await discovery.scan(rereadingTitles: false, reusingProcesses: false)
        #expect(fake.streams.count == 2)
        opencode.unwatch()
    }

    @Test func installedAndNotInstalledResultsAreCachedUntilTheRecheck() {
        let clock = AgentHubTests.Clock()
        var searches = 0
        var installed = false
        let opencode = OpencodeHost(installed: { searches += 1; return installed }, now: { clock.now })
        #expect(!opencode.isEnabled)
        installed = true
        #expect(!opencode.isEnabled)
        #expect(searches == 1)
        clock.now += OpencodeHost.installedRecheck
        #expect(opencode.isEnabled)
        installed = false
        #expect(opencode.isEnabled)
        #expect(searches == 2)
        clock.now += OpencodeHost.installedRecheck
        #expect(!opencode.isEnabled)
        #expect(searches == 3)
    }

    @Test(arguments: ["not wanted", "revoked at transport", "refused", "cancelled after POST", "acknowledged after cancellation"])
    func unsentRequestsCannotClaimATurnButAnInterruptedPOSTRemainsUncertain(outcome: String) async throws {
        let fake = FakeOpencode()
        let opencode = host(fake)
        let changes = Changes()
        opencode.watch { changes.all.append($0) }
        defer { opencode.unwatch() }
        _ = await opencode.scan()
        try #require(await waitFor { changes.listings == 1 })
        let stream = try #require(fake.streams.last)
        let at = location("ses_shown")
        let authority = AgentSendAuthority(deadline: .now + waitForLimit * 10)
        let gate = AgentHostTests.Gate()
        gate.closed = true
        defer { gate.open() }
        if outcome == "revoked at transport" { fake.beforePrompt = { await gate.pass() } }
        let cancelled = ["cancelled after POST", "acknowledged after cancellation"].contains(outcome)
        if cancelled { fake.duringPrompt = { await gate.pass() } }
        if outcome == "refused" { fake.promptStatus = 404 }
        let delivery = Task {
            await AgentSendAuthority.$current.withValue(authority) {
                await opencode.deliver("go", images: [], request: "check", to: at, stillWanted: { outcome != "not wanted" })
            }
        }
        if outcome == "revoked at transport" || cancelled {
            try #require(await waitFor { gate.waiting == 1 })
            if outcome == "revoked at transport" { authority.revoke() } else { delivery.cancel() }
            if outcome == "cancelled after POST" { fake.down = true }
            gate.open()
        }
        let answer = await delivery.value
        switch outcome {
        case "cancelled after POST": #expect(answer == .uncertain)
        case "acknowledged after cancellation": #expect(answer == .accepted)
        case "refused":
            guard case .refused = answer, answer != .withdrawn else { Issue.record("not refused by OpenCode"); return }
        default: #expect(answer == .withdrawn)
        }
        #expect((fake.lastPrompt != nil) == (outcome == "refused" || cancelled))
        let message = OpencodeMessages.messageId(request: "check")
        stream.inbox("enqueued", message: message)
        stream.step("execution.started", id: "evt_t")
        stream.inbox("delivered", message: message)
        stream.inbox("enqueued", message: "msg_barrier")
        try #require(await waitFor { changes.events.contains(.typed(session: at.conversationKey)) })
        #expect(changes.all.contains(.delivered(request: "check", at: at, turn: "evt_t")) == cancelled)
    }

    @Test func theHTTPTransportReportsARevokedRequestAsWithdrawn() async {
        let authority = AgentSendAuthority(deadline: .now + waitForLimit)
        authority.revoke()
        let service = OpencodeService(url: URL(string: "http://127.0.0.1:0")!, password: nil, pid: 1, version: nil)
        #expect(await OpencodeHTTP().call("POST", "/api/session/ses_shown/prompt", body: Data(), to: service, timeout: 3, authority: authority) == .withdrawn)
    }

    @Test func aLiveToggleClosesTheStreamBeforeAnEarlierHostRescanAnswers() async throws {
        let fake = FakeOpencode()
        let clock = AgentHubTests.Clock()
        let opencode = host(fake, now: { clock.now })
        let prior = AgentHostTests.FakeHost()
        let enrollment = Enrollment()
        enrollment.allowed = true
        let hub = AgentHub(
            transport: AgentHubTests.FakeTransport(), discovery: [], scanDeadline: waitForLimit * 10,
            hosts: [
                AgentHostIntegration(kind: AgentHostTests.kind, make: { prior }),
                AgentHostIntegration(kind: OpencodeHost.kind, make: { opencode }),
            ], hostAllowed: { $0 != OpencodeHost.kind.id || enrollment.allowed }, now: { clock.now })
        defer { prior.scanGate.open(); hub.stop() }
        await hub.rescan()
        let stream = try #require(fake.streams.last)
        clock.now += HostDiscovery.fallbackInterval
        prior.scanGate.closed = true
        enrollment.allowed = false
        let scan = hub.requestScan(rereadingTitles: true, wantingHosts: true)
        #expect(stream.cancelled)
        try #require(await waitFor { prior.scanGate.waiting == 1 })
        #expect(await opencode.deliver("go", images: [], request: "off", to: location("ses_shown")) == .withdrawn)
        prior.scanGate.open()
        await scan?.value
    }

    @Test func serviceRegistrationTrustsOnlyALiveLocalServiceWhoseRecordIsNotStale() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("syswrite STDOUT, 'ready'; getc STDIN;".utf8).write(to: folder.appendingPathComponent("serve"))
        let file = folder.appendingPathComponent("service.json")
        for arg in ["--service", "--unrelated"] {
            let child = Process()
            let input = Pipe()
            child.executableURL = URL(fileURLWithPath: "/bin/zsh")
            child.currentDirectoryURL = folder
            child.arguments = ["-fc", #"exec -a "$1" /usr/bin/perl serve "$2""#, "zsh", folder.appendingPathComponent("opencode").path, arg]
            child.standardInput = input
            child.standardOutput = Pipe()
            try child.run()
            defer { try? input.fileHandleForWriting.close(); if child.isRunning { child.terminate() } }
            try #require(await waitFor {
                let arguments = SystemTerminalFacts.arguments(of: Int(child.processIdentifier), keeping: [])?.arguments
                return arguments?.dropFirst().first == "serve" && arguments?.last == arg
            })
            func write(_ host: String = "127.0.0.1") throws {
                try Data(#"{"pid":\#(child.processIdentifier),"url":"http://\#(host):45000"}"#.utf8).write(to: file)
            }
            try write()
            if arg == "--service" {
                #expect(OpencodeHost.registered(at: file)?.pid == Int(child.processIdentifier))
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
                #expect(OpencodeHost.registered(at: file) == nil)
                try write("192.0.2.1")
                #expect(OpencodeHost.registered(at: file) == nil)
                try write()
            } else {
                #expect(OpencodeHost.registered(at: file) == nil)
            }
            try input.fileHandleForWriting.close()
            try #require(await waitFor { !child.isRunning })
            #expect(OpencodeHost.registered(at: file) == nil)
        }
    }

    @Test func theHTTPTransportDoesNotFollowARedirectToAnotherLoopbackPort() async throws {
        let queue = DispatchQueue(label: "opencode-redirect-test")
        let contacted = Signal("redirect target contacted")
        func server(response: String, onRequest: @escaping @Sendable () -> Void = {}) async throws -> NWListener {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { connection in
                onRequest()
                connection.start(queue: queue)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                    connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
            return try await withCheckedThrowingContinuation { continuation in
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        listener.stateUpdateHandler = nil
                        continuation.resume(returning: listener)
                    case .failed(let error):
                        listener.stateUpdateHandler = nil
                        listener.cancel()
                        continuation.resume(throwing: error)
                    default: break
                    }
                }
                listener.start(queue: queue)
            }
        }
        let target = try await server(response: "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n") { contacted.fire() }
        defer { target.cancel() }
        let port = try #require(target.port)
        let redirect = try await server(response:
            "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:\(port.rawValue)/target\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        defer { redirect.cancel() }
        let from = try #require(redirect.port)
        let service = OpencodeService(url: URL(string: "http://127.0.0.1:\(from.rawValue)")!, password: nil, pid: 1, version: nil)
        let answer = await OpencodeHTTP().call("GET", "/api/session", body: nil, to: service, timeout: 3, authority: nil)
        guard case .answered(let reply) = answer else { Issue.record("no redirect response"); return }
        #expect(reply.status == 307)
        #expect(!contacted.hasFired)
    }

    @Test func unwatchingClosesTheStreamAndStopsReportingTurns() async {
        let fake = FakeOpencode()
        let opencode = host(fake)
        opencode.watch { _ in }
        _ = await opencode.scan()
        opencode.unwatch()
        #expect(fake.streams.last?.cancelled == true)
        #expect(!opencode.reportsTurns(at: location("ses_busy")))
    }

    @Test func theConversationInFrontIsTheOneItsTerminalTitleShows() async {
        let fake = FakeOpencode()
        let app = AgentHostApp(bundle: "com.mitchellh.ghostty", pid: 77, name: "Ghostty")
        let opencode = host(fake, front: (app, "OC | Fix the login bug"))
        _ = await opencode.scan()
        let front = await opencode.front(among: [location("ses_shown"), location("ses_busy")], reported: nil, in: nil)
        #expect(front == .shown(location("ses_shown"), in: app))
        let home = host(fake, front: (app, "OpenCode"))
        _ = await home.scan()
        #expect(await home.front(among: [location("ses_shown")], reported: nil, in: nil) == .unknown)
    }

    @Test func aTitleSharedWithAnUnlistedSessionDoesNotNameTheFrontConversation() async {
        let fake = FakeOpencode()
        fake.sessions.append(FakeOpencode.session("ses_unlisted", "Fix the login bug"))
        fake.active.append("ses_shown")
        let app = AgentHostApp(bundle: "com.mitchellh.ghostty", pid: 77, name: "Ghostty")
        let opencode = host(fake, front: (app, "OC | Fix the login bug"))
        let listed = sessions(await opencode.scan())
        #expect(listed.contains { $0.id == "ses_shown" })
        #expect(!listed.contains { $0.id == "ses_unlisted" })
        #expect(await opencode.front(among: listed.compactMap(\.host), reported: nil, in: app) == .unknown)
    }

    @Test func renamingSetsTheSessionTitle() async {
        let fake = FakeOpencode()
        let opencode = host(fake)
        _ = await opencode.scan()
        #expect(await opencode.rename(location("ses_busy"), to: "Login work"))
        let patch = fake.calls.last { $0.method == "PATCH" }
        #expect(patch?.path == "/api/session/ses_busy")
        #expect(patch?.body?["title"] as? String == "Login work")
    }
}
