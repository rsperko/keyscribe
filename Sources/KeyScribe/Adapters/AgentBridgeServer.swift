import Darwin
import Foundation
import KeyScribeKit

final class AgentBridgeServer: @unchecked Sendable {
    enum StartError: Error { case pathTooLong, socket(Int32) }

    static let defaultPollHold: TimeInterval = 25
    static let longestPollHold: TimeInterval = 300

    static func hold(stating wait: Double?, otherwise fallback: TimeInterval) -> TimeInterval {
        wait.map { min(longestPollHold, max(1, $0 - min(10, $0 / 10))) } ?? fallback
    }

    enum Report: Sendable {
        case events([AgentEvent])
        case refused
        case malformed
    }

    private struct Member: Equatable {
        var session: String
        var instance: String
    }

    private struct Parked: Equatable {
        var fd: Int32
        var members: [Member]
        var connection: String
        var deadline: Date
        var shared: Bool
        var unknown: [String] = []
    }

    let directory: URL
    var socketURL: URL { directory.appendingPathComponent("bridge.sock") }
    var readyURL: URL { directory.appendingPathComponent("ready.json") }
    private(set) var launch: String?
    private var boundSocket: FileIdentity?

    private let token: String
    private let admits: @Sendable (_ agent: String, _ installation: String?) -> Bool
    private let excludes: @Sendable (_ session: String) -> Bool
    private let pollHold: TimeInterval
    private let onEvent: @Sendable (AgentEvent) -> Void
    private let onHello: @Sendable (AgentEvent.Hello, @escaping @Sendable (_ filedUnder: String?) -> Void) -> Void
    private let onNotify: @Sendable (AgentEvent, @escaping @Sendable (Bool) -> Void) -> Void
    private let onReport: @Sendable (_ agent: String, _ installation: String, _ body: Data) -> Report
    private let queue = DispatchQueue(label: "com.keyscribe.agent-bridge")
    enum Delay: Sendable {
        case until(Date)
        case after(TimeInterval)
    }

    typealias Schedule = @Sendable (DispatchQueue, Delay, @escaping @Sendable () -> Void) -> Void

    private let now: @Sendable () -> Date
    private let schedule: Schedule?
    private let activeWindow: TimeInterval
    private var hangUpObserver: (queue: DispatchQueue, observe: @Sendable (Set<String>) -> Void)?
    private var cutObserver: (@Sendable (ReplyCut) -> Void)?
    private var hungUp: [String: Date] = [:]
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var wake: Date?
    private var readers: [Int32: DispatchSourceRead] = [:]
    private var buffers: [Int32: Data] = [:]
    private var replies: [Int32: Reply] = [:]
    private let replyDeadline: TimeInterval
    static let defaultReplyDeadline: TimeInterval = 10
    private var parked: [Parked] = [] {
        didSet {
            holdLive()
            parkedBySession = [:]
            for (index, p) in parked.enumerated() {
                for (position, member) in p.members.enumerated() { parkedBySession[member.session, default: [:]][index, default: []].append(position) }
            }
        }
    }
    private var parkedBySession: [String: [Int: [Int]]] = [:]
    private var membersVisited = 0
    private var ticked = 0
    private var rescheduled = 0
    var ticks: Int { queue.sync { ticked } }
    var reschedules: Int { queue.sync { rescheduled } }
    var flushedMembers: Int { queue.sync { membersVisited } }
    var repliesBeingWritten: Int { queue.sync { replies.count } }
    var parkedPolls: Int { queue.sync { parked.count } }
    var pendingHangUps: Int { queue.sync { hungUp.count } }
    private var greeting: Set<Int32> = []
    private var agentByInstance: [String: String] = [:]
    private var installationByInstance: [String: String] = [:]
    private var filedByInstance: [String: (id: String, native: String)] = [:]
    private var sessionByInstance: [String: String] = [:]
    private var commands: AgentCommandQueue
    private var silenced: Set<String> = []

    init(
        directory: URL, token: String, admits: @escaping @Sendable (_ agent: String, _ installation: String?) -> Bool,
        excludes: @escaping @Sendable (_ session: String) -> Bool = { _ in false }, pollHold: TimeInterval = AgentBridgeServer.defaultPollHold,
        activeWindow: TimeInterval = AgentCommandQueue.activeWindow, ackTimeout: TimeInterval = AgentCommandQueue.ackTimeout,
        replyDeadline: TimeInterval = AgentBridgeServer.defaultReplyDeadline,
        now: @escaping @Sendable () -> Date = Date.init, schedule: Schedule? = nil,
        onHello: @escaping @Sendable (AgentEvent.Hello, @escaping @Sendable (_ filedUnder: String?) -> Void) -> Void = { $1(nil) },
        onNotify: @escaping @Sendable (AgentEvent, @escaping @Sendable (Bool) -> Void) -> Void = { $1(false) },
        onReport: @escaping @Sendable (_ agent: String, _ installation: String, _ body: Data) -> Report = { _, _, _ in .refused },
        onEvent: @escaping @Sendable (AgentEvent) -> Void
    ) {
        self.now = now
        self.schedule = schedule
        self.onHello = onHello
        self.onNotify = onNotify
        self.onReport = onReport
        commands = AgentCommandQueue(activeWindow: activeWindow, ackTimeout: ackTimeout)
        self.replyDeadline = replyDeadline
        self.activeWindow = activeWindow
        self.directory = directory
        self.token = token
        self.admits = admits
        self.excludes = excludes
        self.pollHold = pollHold
        self.onEvent = onEvent
    }

    func start() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        chmod(directory.path, 0o700)
        let path = socketURL.path
        unlink(readyURL.path)
        unlink(path)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = path.utf8CString
        guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { throw StartError.pathTooLong }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in pathBytes.withUnsafeBytes { raw.copyMemory(from: $0) } }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError.socket(errno) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 32) == 0 else {
            let error = errno
            close(fd)
            unlink(path)
            throw StartError.socket(error)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        listenFD = fd
        boundSocket = Self.identity(of: path)

        let accept = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        accept.setEventHandler { [weak self] in self?.acceptAll() }
        accept.resume()
        acceptSource = accept

        if schedule == nil {
            let tick = DispatchSource.makeTimerSource(queue: queue)
            tick.schedule(deadline: .distantFuture)
            tick.setEventHandler { [weak self] in self?.tick() }
            tick.resume()
            timer = tick
        }

        let id = UUID().uuidString
        do {
            try publishReadiness(launch: id)
        } catch {
            stop()
            throw error
        }
        launch = id
    }

    private func publishReadiness(launch id: String) throws {
        let body = try JSONSerialization.data(withJSONObject: ["launch": id, "protocol": AgentBridgeCodec.protocolVersion])
        let staging = directory.appendingPathComponent(".ready-\(id).json")
        guard FileManager.default.createFile(atPath: staging.path, contents: body, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(staging.path, readyURL.path) == 0 else {
            let error = errno
            unlink(staging.path)
            throw StartError.socket(error)
        }
    }

    private func withdrawReadiness() {
        guard let launch,
              let data = FileManager.default.contents(atPath: readyURL.path),
              let ready = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              ready["launch"] as? String == launch
        else { return }
        unlink(readyURL.path)
    }

    func stop() {
        queue.sync {
            withdrawReadiness()
            launch = nil
            timer?.cancel()
            wake = nil
            acceptSource?.cancel()
            for (fd, reader) in readers {
                reader.cancel()
                close(fd)
            }
            for p in parked where readers[p.fd] == nil { close(p.fd) }
            closeReplies(reporting: false) { _ in true }
            for fd in greeting { close(fd) }
            greeting = []
            readers = [:]
            buffers = [:]
            parked = []
            if listenFD >= 0 { close(listenFD) }
            listenFD = -1
            hungUp = [:]
            if let bound = boundSocket, Self.identity(of: socketURL.path) == bound { unlink(socketURL.path) }
            boundSocket = nil
        }
    }

    private struct FileIdentity: Equatable {
        var device: dev_t
        var inode: ino_t
    }

    private static func identity(of path: String) -> FileIdentity? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return FileIdentity(device: info.st_dev, inode: info.st_ino)
    }

    func enqueue(_ command: AgentCommand, for session: String, instance: String?, waitsForInstance: Bool) {
        queue.async {
            self.commands.enqueue(command, for: session, instance: instance, waitsForInstance: waitsForInstance, at: self.now())
            self.flush(session: session)
            self.wake(by: self.commands.nextDue(of: command.id, at: self.now()))
        }
    }

    func enqueue(_ command: AgentCommand, for session: String, on holder: AgentCommandQueue.Holder) {
        queue.async {
            guard self.commands.enqueue(command, for: session, on: holder, at: self.now()) else {
                self.onEvent(.undelivered(request: command.id, reason: "connectionGap", handedOff: false, instance: holder.instance))
                return
            }
            self.flush(session: session)
            self.wake(by: self.commands.nextDue(of: command.id, at: self.now()))
        }
    }

    func retire() {
        queue.async {
            self.agentByInstance = [:]
            self.installationByInstance = [:]
            self.filedByInstance = [:]
            self.sessionByInstance = [:]
            self.closeReplies { _ in true }
            self.answerRetired(self.commands.retire(), parked: self.parked)
            self.parked = []
            self.reschedule()
        }
    }

    func retire(installation: String) {
        queue.async {
            let instances = Set(self.installationByInstance.filter { $0.value == installation }.keys)
            guard !instances.isEmpty else { return }
            for instance in instances {
                self.agentByInstance[instance] = nil
                self.installationByInstance[instance] = nil
                self.filedByInstance[instance] = nil
                self.sessionByInstance[instance] = nil
            }
            self.closeReplies { reply in reply.holders.contains { instances.contains($0.instance) } }
            let waiting = self.parked.filter { $0.members.contains { instances.contains($0.instance) } }
            if !waiting.isEmpty { self.parked.removeAll { $0.members.contains { instances.contains($0.instance) } } }
            self.answerRetired(self.commands.retire(instances: instances), parked: waiting)
            self.reschedule()
        }
    }

    private func answerRetired(_ refusals: [AgentCommandQueue.Refusal], parked waiting: [Parked]) {
        for refusal in refusals {
            onEvent(.undelivered(request: refusal.command.id, reason: refusal.reason.rawValue, handedOff: refusal.handedOff, instance: refusal.instance))
        }
        for p in waiting { respond(p.fd, body: Data(#"[{"op":"retire","id":"retire"}]"#.utf8)) }
    }

    func silence(agents: Set<String>) {
        queue.async {
            let changed = self.silenced.symmetricDifference(agents)
            self.silenced = agents
            self.sendBack(Set(self.agentByInstance.filter { changed.contains($0.value) }.keys), because: "its agent was quieted or admitted")
            self.reschedule()
        }
    }

    private func quiets(_ session: String) -> Bool {
        excludes(session) || AgentSessionID.agent(of: session).map(silenced.contains) == true
    }

    func rehello(session: String) {
        queue.async {
            self.sendBack(Set(self.sessionByInstance.filter { $0.value == session }.keys), because: "the app asked its conversation to say hello again")
            self.reschedule()
        }
    }

    private func sendBack(_ instances: Set<String>, because reason: String) {
        guard !instances.isEmpty else { return }
        closeReplies { reply in reply.holders.contains { instances.contains($0.instance) } }
        for instance in instances {
            agentByInstance[instance] = nil
            filedByInstance[instance] = nil
            sessionByInstance[instance] = nil
        }
        var kept: [Parked] = []
        for var p in parked {
            guard p.members.contains(where: { instances.contains($0.instance) }) else { kept.append(p); continue }
            guard p.shared else { turnAway(p.fd, status: 409, because: reason); continue }
            p.unknown += p.members.filter { instances.contains($0.instance) }.map(\.instance)
            p.members.removeAll { instances.contains($0.instance) }
            answer(p, with: [])
        }
        parked = kept
    }

    private func session(native: String, instance: String, agent: String) -> String {
        guard let filed = filedByInstance[instance], filed.native == native else { return AgentSessionID.make(agent: agent, native: native) }
        return filed.id
    }

    private func native(of session: String, on instance: String) -> String {
        guard let filed = filedByInstance[instance], filed.id == session else { return AgentSessionID.native(session) }
        return filed.native
    }

    func withdraw(_ id: String) -> Bool {
        queue.sync {
            defer { reschedule() }
            return commands.withdraw(id)
        }
    }

    func forget(session: String) {
        queue.async {
            if self.commands.forget(session: session) { self.reschedule() }
        }
    }

    func onHangUp(on delivery: DispatchQueue = .global(qos: .utility), _ observe: @escaping @Sendable (_ agents: Set<String>) -> Void) {
        queue.sync { hangUpObserver = (delivery, observe) }
    }

    func onReplyCut(_ observe: @escaping @Sendable (ReplyCut) -> Void) {
        queue.sync { cutObserver = observe }
    }

    func isLive(session: String) -> Bool {
        queue.sync { commands.isLive(session: session, at: now()) }
    }

    func isLive(instance: String) -> Bool {
        queue.sync { commands.isLive(instance: instance, at: now()) }
    }

    func liveness(sessions: Set<String>, instances: Set<String>) -> AgentLiveness {
        queue.sync {
            let now = now()
            return AgentLiveness(
                sessions: sessions.filter { commands.isLive(session: $0, at: now) },
                instances: instances.filter { commands.isLive(instance: $0, at: now) })
        }
    }

    func liveSessions(_ sessions: Set<String>, at date: Date) -> Set<String> {
        queue.sync { sessions.filter { commands.isLive(session: $0, at: date) } }
    }

    var nextWake: Date? { queue.sync { wake } }

    private func reschedule() {
        rescheduled += 1
        guard timer != nil || schedule != nil else { return }
        let next = [commands.nextDue(at: now()), parked.map(\.deadline).min()].compactMap { $0 }.min()
        guard next != wake else { return }
        armTick(at: next)
    }

    private func wake(by due: Date?) {
        guard timer != nil || schedule != nil, let due, wake.map({ due < $0 }) ?? true else { return }
        armTick(at: due)
    }

    private func armTick(at due: Date?) {
        wake = due
        if let schedule, let due {
            schedule(queue, .until(due)) { [weak self] in
                guard let self, self.wake == due else { return }
                self.tick()
            }
        } else {
            timer?.schedule(wallDeadline: due.map { .now() + max(0, $0.timeIntervalSinceNow) } ?? .distantFuture)
        }
    }

    private func later(_ delay: Delay, _ work: @escaping @Sendable () -> Void) {
        if let schedule { schedule(queue, delay, work); return }
        switch delay {
        case .until(let date): queue.asyncAfter(wallDeadline: .now() + max(0, date.timeIntervalSinceNow), execute: work)
        case .after(let seconds): queue.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    private func acceptAll() {
        while true {
            let client = Darwin.accept(listenFD, nil, nil)
            guard client >= 0 else { return }
            let reader = DispatchSource.makeReadSource(fileDescriptor: client, queue: queue)
            reader.setEventHandler { [weak self] in self?.readable(client) }
            readers[client] = reader
            buffers[client] = Data()
            reader.resume()
        }
    }

    private func readable(_ fd: Int32) {
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        let n = read(fd, &chunk, chunk.count)
        if n < 0, errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { return }
        guard n > 0 else { return finish(fd) }
        buffers[fd, default: Data()].append(contentsOf: chunk[0..<n])
        switch AgentBridgeHTTP.parse(buffers[fd] ?? Data()) {
        case .incomplete:
            return
        case .invalid:
            turnAway(fd, status: 400, because: "the request could not be read or is over the size limit")
        case .request(let request):
            readers.removeValue(forKey: fd)?.cancel()
            buffers[fd] = nil
            handle(request, on: fd)
            reschedule()
        }
    }

    private func handle(_ request: AgentBridgeHTTP.Request, on fd: Int32) {
        guard request.method == "POST", request.isAuthorized(token: token) else { return turnAway(fd, status: 401, because: "the request is not a POST with the current token") }
        switch request.path {
        case "/poll": handlePoll(request.body, on: fd)
        case "/event": handleEvent(request.body, on: fd)
        case "/report": handleReport(request, on: fd)
        default: turnAway(fd, status: 404, because: "no such path")
        }
    }

    private func handleReport(_ request: AgentBridgeHTTP.Request, on fd: Int32) {
        guard let agent = request.headers["x-keyscribe-agent"], !agent.isEmpty,
              let installation = request.headers["x-keyscribe-installation"], !installation.isEmpty
        else { return turnAway(fd, status: 400, because: "the report names no agent or installation") }
        guard admits(agent, installation) else { return turnAway(fd, status: 403, because: "the report's \(Self.notAdmitted)") }
        let decoded: [AgentEvent]
        switch onReport(agent, installation, request.body) {
        case .refused: return turnAway(fd, status: 403, because: "the report was refused")
        case .malformed: return turnAway(fd, status: 400, because: "the report could not be read")
        case .events(let events): decoded = events
        }
        let reported = decoded.filter(\.isReport).map { $0.renamingSession { AgentSessionID.make(agent: agent, native: $0) } }
        let heard = reported.filter { $0.session.map(quiets) != true }
        guard !heard.isEmpty || reported.isEmpty else {
            return respond(fd, body: Data(#"{"ok":true,"quiet":true}"#.utf8))
        }
        for event in heard where !event.isNotify { onEvent(event) }
        guard let notify = heard.first(where: \.isNotify) else { return respond(fd, body: Data(#"{"ok":true}"#.utf8)) }
        onNotify(notify) { [weak self] spoken in
            self?.queue.async { [weak self] in self?.respond(fd, body: Data(#"{"ok":true,"spoken":\#(spoken)}"#.utf8)) }
        }
    }

    private func handlePoll(_ body: Data, on fd: Int32) {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let connection = json["connection"] as? String
        else { return turnAway(fd, status: 400, because: "the poll could not be read or names no connection") }
        let asked: [(native: String, instance: String)]
        let shared = json["members"] != nil
        if shared {
            guard let list = json["members"] as? [[String: Any]], !list.isEmpty else { return turnAway(fd, status: 400, because: "the poll lists no conversations") }
            let pairs = list.compactMap { item in
                (item["session"] as? String).flatMap { native in (item["instance"] as? String).map { (native, $0) } }
            }
            guard pairs.count == list.count else { return turnAway(fd, status: 400, because: "a conversation in the poll has no session or instance") }
            asked = pairs
        } else {
            guard let native = json["session"] as? String, let instance = json["instance"] as? String else { return turnAway(fd, status: 400, because: "the poll has no session or instance") }
            asked = [(native, instance)]
        }
        var acks: [AgentCommandQueue.Holder: Set<String>] = [:]
        for ack in json["acks"] as? [[String: Any]] ?? [] {
            if let request = ack["request"] as? String, let instance = ack["instance"] as? String {
                acks[AgentCommandQueue.Holder(instance: instance, connection: connection), default: []].insert(request)
            }
        }
        commands.ack(acks)
        let now = now()
        let named = asked.map { native, instance -> Member? in
            guard let agent = agentByInstance[instance], filedByInstance[instance].map({ $0.native == native }) ?? true else { return nil }
            return Member(session: self.session(native: native, instance: instance, agent: agent), instance: instance)
        }
        let known = named.compactMap { $0 }
        var polled = commands.poll(known.map { ($0.session, $0.instance) }, connection: connection, at: now).makeIterator()
        var members: [Member] = []
        var unknown: [String] = []
        var ready: [(Member, [AgentCommand])] = []
        for (index, member) in named.enumerated() {
            guard let member, let found = polled.next() ?? nil else {
                unknown.append(asked[index].instance)
                continue
            }
            members.append(member)
            if !found.isEmpty { ready.append((member, found)) }
        }
        guard !members.isEmpty else { return turnAway(fd, status: 409, because: "none of the poll's conversations is registered on its connection") }
        let hold = Self.hold(stating: json["wait"] as? Double, otherwise: pollHold)
        let p = Parked(fd: fd, members: members, connection: connection, deadline: now.addingTimeInterval(max(0, hold)), shared: shared, unknown: unknown)
        if ready.isEmpty && unknown.isEmpty {
            parked.append(p)
            watchForHangUp(fd)
        } else {
            answer(p, with: ready)
        }
    }

    private func handleEvent(_ body: Data, on fd: Int32) {
        let decoded: (event: AgentEvent, envelope: AgentBridgeCodec.Envelope)
        do {
            decoded = try AgentBridgeCodec.decodeFrame(body)
        } catch {
            return turnAway(fd, status: 400, because: Self.unreadable(error))
        }
        let (received, envelope) = decoded
        let event: AgentEvent
        if case .hello(let hello) = received {
            guard hello.protocolVersion == AgentBridgeCodec.protocolVersion else {
                return refuse(hello, fd, status: 426, because: "it speaks protocol \(hello.protocolVersion), not \(AgentBridgeCodec.protocolVersion)")
            }
            guard hello.connection != nil else { return refuse(hello, fd, status: 400, because: "it names no connection") }
            guard admits(hello.agent, hello.installation) else { return refuse(hello, fd, status: 403, because: Self.notAdmitted) }
            event = received.renamingSession { AgentSessionID.make(agent: hello.agent, native: $0) }
        } else {
            guard let instance = envelope.instance, let connection = envelope.connection,
                  commands.isCurrent(instance: instance, connection: connection), let agent = agentByInstance[instance]
            else { return turnAway(fd, status: 409, because: "the event's connection is not its conversation's current one") }
            event = received.renamingSession { self.session(native: $0, instance: instance, agent: agent) }
            if let session = event.session, quiets(session) {
                return respond(fd, body: Data(#"{"ok":true,"quiet":true}"#.utf8))
            }
        }
        switch event {
        case .hello(let hello):
            greeting.insert(fd)
            onHello(hello) { [weak self] filed in
                self?.queue.async { [weak self] in self?.register(hello, filedUnder: filed, answering: fd) }
            }
            return
        case .fronted, .renamed:
            guard let instance = envelope.instance, let connection = envelope.connection,
                  commands.accept(event, from: .init(instance: instance, connection: connection), at: now())
            else { return respond(fd, body: Data(#"{"ok":true}"#.utf8)) }
        case .ack(let request), .submitted(let request, _, _), .refused(let request, _, _), .focused(let request):
            if let instance = envelope.instance, let connection = envelope.connection {
                commands.ack(request, instance: instance, connection: connection)
            }
        case .notify:
            onNotify(event) { [weak self] spoken in
                self?.queue.async { [weak self] in self?.respond(fd, body: Data(#"{"ok":true,"spoken":\#(spoken)}"#.utf8)) }
            }
            return
        case .typed, .turnStarted, .turnInput, .absorbed, .turnComplete, .undelivered, .title, .waiting, .checked, .shown:
            break
        }
        onEvent(event)
        respond(fd, body: Data(#"{"ok":true}"#.utf8))
    }

    private func tick() {
        let now = now()
        wake = nil
        ticked += 1
        commands.tick(at: now)
        for refusal in commands.undeliverable(at: now) {
            onEvent(.undelivered(request: refusal.command.id, reason: refusal.reason.rawValue, handedOff: refusal.handedOff, instance: refusal.instance))
        }
        let expired = parked.filter { $0.deadline <= now }
        if !expired.isEmpty { parked.removeAll { $0.deadline <= now } }
        for p in expired { answer(p, with: []) }
        for session in commands.waitingSessions { flush(session: session) }
        reschedule()
    }

    private func flush(session: String) {
        guard let polls = parkedBySession[session] else { return }
        let now = now()
        var answering: [(p: Parked, ready: [(Member, [AgentCommand])]?)] = []
        for (index, positions) in polls {
            var p = parked[index]
            var ready: [(Member, [AgentCommand])] = []
            membersVisited += positions.count
            let found = commands.poll(positions.map { (session, p.members[$0].instance) }, connection: p.connection, at: now)
            for (position, commands) in zip(positions, found) {
                let member = p.members[position]
                switch commands {
                case nil: p.unknown.append(member.instance)
                case let commands? where commands.isEmpty: break
                case let commands?: ready.append((member, commands))
                }
            }
            if !p.shared, !p.unknown.isEmpty {
                answering.append((p, nil))
            } else if !ready.isEmpty || !p.unknown.isEmpty {
                answering.append((p, ready))
            }
        }
        for (p, ready) in answering {
            if let ready { answer(p, with: ready) } else { turnAway(p.fd, status: 409, because: "the poll's conversation is no longer registered on its connection") }
        }
    }

    private static let notAdmitted = "its installation is not one of the enrolled setups"

    private func refuse(_ hello: AgentEvent.Hello, _ fd: Int32, status: Int, because reason: String) {
        Log.agents.error(
            "hello refused (\(status, privacy: .public)): \(hello.agent, privacy: .public) session \(hello.session, privacy: .public), pid \(hello.pid, privacy: .public): \(reason, privacy: .public)")
        writeResponse(fd, status: status)
    }

    private func register(_ greeted: AgentEvent.Hello, filedUnder filed: String?, answering fd: Int32) {
        guard greeting.remove(fd) != nil else { return }
        guard admits(greeted.agent, greeted.installation) else { return refuse(greeted, fd, status: 403, because: Self.notAdmitted) }
        var hello = greeted
        if let filed {
            sendBack(Set(filedByInstance.filter { $0.key != hello.instance && $0.value.id == filed }.keys), because: "its conversation was taken over by a newer hello")
            filedByInstance[hello.instance] = (filed, AgentSessionID.native(greeted.session))
            hello.session = filed
        } else {
            filedByInstance[hello.instance] = nil
        }
        agentByInstance[hello.instance] = hello.agent
        installationByInstance[hello.instance] = hello.installation
        sessionByInstance[hello.instance] = hello.session
        closeReplies { reply in
            reply.holders.contains { $0.instance == hello.instance && (hello.resumesAfterGap || $0.connection != (hello.connection ?? "")) }
        }
        if hello.resumesAfterGap {
            for refusal in commands.connectionGap(session: hello.session, instance: hello.instance) {
                onEvent(.undelivered(request: refusal.command.id, reason: refusal.reason.rawValue, handedOff: refusal.handedOff, instance: refusal.instance))
            }
        }
        for refusal in commands.hello(session: hello.session, instance: hello.instance, connection: hello.connection ?? "", at: now()) {
            onEvent(.undelivered(request: refusal.command.id, reason: refusal.reason.rawValue, handedOff: refusal.handedOff, instance: refusal.instance))
        }
        let holding = parkedBySession[hello.session] ?? [:]
        let superseded: (Parked) -> Bool = { p in
            !p.shared && p.members.allSatisfy { $0.instance == hello.instance && $0.session != hello.session }
        }
        let earlier = parked.indices.filter { holding[$0] != nil || superseded(parked[$0]) }
        if !earlier.isEmpty {
            let answering = earlier.map { parked[$0] }
            parked = parked.indices.filter { !earlier.contains($0) }.map { parked[$0] }
            for p in answering { answer(p, with: []) }
        }
        reschedule()
        if quiets(hello.session) {
            onEvent(.hello(hello.withoutContent))
            respond(fd, body: Data(#"{"ok":true,"quiet":true,"acks":true}"#.utf8))
        } else {
            onEvent(.hello(hello))
            respond(fd, body: Data(#"{"ok":true,"acks":true}"#.utf8))
        }
    }

    private struct Carried {
        var instance: String
        var connection: String
        var ids: [String]
    }

    private final class Reply {
        let id = UUID()
        let source: DispatchSourceWrite
        let carried: [Carried]
        let holders: Set<AgentCommandQueue.Holder>
        let data: Data
        let started: Date
        var offset: Int

        init(source: DispatchSourceWrite, carried: [Carried], holders: Set<AgentCommandQueue.Holder>, data: Data, started: Date, offset: Int) {
            self.source = source
            self.carried = carried
            self.holders = holders
            self.data = data
            self.started = started
            self.offset = offset
        }
    }

    struct ReplyCut: Equatable, Sendable {
        enum Cause: String, Sendable {
            case sendError = "a send error", hangUp = "the reader hanging up", deadline = "the write deadline", closed = "the bridge closing it"
        }
        var written: Int
        var total: Int
        var elapsed: TimeInterval
        var cause: Cause
    }

    private func holdLive(touchingReleased: Bool = true) {
        let polling = parked.flatMap { p in p.members.map { AgentCommandQueue.Holder(instance: $0.instance, connection: p.connection) } }
        commands.hold(Set(polling).union(replies.values.flatMap(\.holders)), at: now(), touchingReleased: touchingReleased)
    }

    private func answer(_ p: Parked, with ready: [(Member, [AgentCommand])]) {
        let carried = ready.map { member, commands in Carried(instance: member.instance, connection: p.connection, ids: commands.map(\.id)) }
        let holders = Set(p.members.map { AgentCommandQueue.Holder(instance: $0.instance, connection: p.connection) })
        let wire = ready.flatMap { member, commands in commands.map { $0.renamingSession { self.native(of: $0, on: member.instance) } } }
        guard let encoded = try? AgentBridgeCodec.encode(wire) else {
            settle(carried, whole: false)
            return turnAway(p.fd, status: 500, because: "the commands could not be encoded")
        }
        guard p.shared else { return respond(p.fd, body: encoded, carrying: carried, holding: holders) }
        let unknown = (try? JSONSerialization.data(withJSONObject: p.unknown)) ?? Data("[]".utf8)
        respond(
            p.fd, body: Data(#"{"commands":"#.utf8) + encoded + Data(#","unknown":"#.utf8) + unknown + Data("}".utf8),
            carrying: carried, holding: holders)
    }

    private func turnAway(_ fd: Int32, status: Int, because reason: String) {
        Log.agents.notice("bridge answered \(status, privacy: .public): \(reason, privacy: .public)")
        writeResponse(fd, status: status)
    }

    static func unreadable(_ error: Error) -> String {
        switch error as? AgentBridgeCodec.CodecError {
        case .tooLarge: "the event is over the size limit"
        case .unknownOp: "the event names an op this app does not know"
        case .malformed: "the event lacks a field its op needs"
        case nil: "the event is not the JSON the bridge expects"
        }
    }

    private func respond(
        _ fd: Int32, body: Data = Data(), carrying carried: [Carried] = [], holding holders: Set<AgentCommandQueue.Holder> = []
    ) {
        writeResponse(fd, status: 200, body: body, carrying: carried, holding: holders)
    }

    private func writeResponse(
        _ fd: Int32, status: Int, body: Data = Data(), carrying carried: [Carried] = [], holding holders: Set<AgentCommandQueue.Holder> = []
    ) {
        let data = AgentBridgeHTTP.response(status: status, body: body)
        let started = now()
        let first = send(data, from: 0, on: fd)
        guard first.cause == nil, first.sent < data.count else {
            finish(fd)
            if let cause = first.cause { noteCut(carried, written: first.sent, of: data.count, since: started, cause: cause) }
            return settle(carried, whole: first.cause == nil)
        }
        let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        let reply = Reply(source: source, carried: carried, holders: holders, data: data, started: started, offset: first.sent)
        source.setEventHandler { [weak self, weak reply] in
            guard let self, let reply, self.replies[fd] === reply else { return }
            let next = self.send(reply.data, from: reply.offset, on: fd)
            reply.offset += next.sent
            if next.cause != nil || reply.offset >= reply.data.count { self.end(fd, cause: next.cause) }
        }
        replies[fd] = reply
        detach(fd)
        holdLive()
        source.resume()
        let replyID = reply.id
        later(.after(replyDeadline)) { [weak self] in
            guard let self, self.replies[fd]?.id == replyID else { return }
            self.end(fd, cause: .deadline)
        }
    }

    private func end(_ fd: Int32, cause: ReplyCut.Cause?, reporting: Bool = true) {
        guard let reply = replies.removeValue(forKey: fd) else { return }
        reply.source.cancel()
        close(fd)
        holdLive(touchingReleased: cause == nil)
        if let cause { noteCut(reply.carried, written: reply.offset, of: reply.data.count, since: reply.started, cause: cause) }
        settle(reply.carried, whole: cause == nil, reporting: reporting)
    }

    private func closeReplies(reporting: Bool = true, where affected: (Reply) -> Bool) {
        for (fd, reply) in replies where affected(reply) { end(fd, cause: .closed, reporting: reporting) }
    }

    private func noteCut(_ carried: [Carried], written: Int, of total: Int, since started: Date, cause: ReplyCut.Cause) {
        guard !carried.isEmpty else { return }
        let replyCut = ReplyCut(written: written, total: total, elapsed: now().timeIntervalSince(started), cause: cause)
        Log.agents.notice(
            "bridge reply cut after \(written, privacy: .public) of \(total, privacy: .public) bytes in \(Int(replyCut.elapsed * 1000), privacy: .public) ms by \(cause.rawValue, privacy: .public)")
        cutObserver?(replyCut)
    }

    private func settle(_ carried: [Carried], whole: Bool, reporting: Bool = true) {
        guard !carried.isEmpty else { return }
        let batch = carried.reduce(into: [AgentCommandQueue.Holder: Set<String>]()) { batch, c in
            batch[AgentCommandQueue.Holder(instance: c.instance, connection: c.connection), default: []].formUnion(c.ids)
        }
        if whole {
            commands.written(batch, at: now())
            return reschedule()
        }
        let refusals = commands.cut(batch, at: now())
        guard reporting else { return }
        for refusal in refusals {
            onEvent(.undelivered(request: refusal.command.id, reason: refusal.reason.rawValue, handedOff: refusal.handedOff, instance: refusal.instance))
        }
        reschedule()
        queue.async { [weak self] in
            guard let self else { return }
            for session in self.commands.waitingSessions { self.flush(session: session) }
            self.reschedule()
        }
    }

    private func send(_ data: Data, from offset: Int, on fd: Int32) -> (sent: Int, cause: ReplyCut.Cause?) {
        data.withUnsafeBytes { raw in
            var sent = 0
            while offset + sent < raw.count {
                let n = Darwin.send(fd, raw.baseAddress!.advanced(by: offset + sent), raw.count - offset - sent, MSG_NOSIGNAL)
                if n > 0 { sent += n; continue }
                if n < 0, errno == EINTR { continue }
                if n < 0, errno == EAGAIN || errno == EWOULDBLOCK { break }
                return (sent, n < 0 && (errno == EPIPE || errno == ECONNRESET) ? .hangUp : .sendError)
            }
            return (sent, nil)
        }
    }

    private func watchForHangUp(_ fd: Int32) {
        let watch = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        watch.setEventHandler { [weak self] in
            guard let self, let held = self.parked.first(where: { $0.fd == fd }) else { return }
            var byte: UInt8 = 0
            let n = recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
            if n < 0, errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { return }
            self.finish(fd)
            self.noteHangUp(Set(held.members.map(\.instance)))
        }
        readers[fd] = watch
        watch.resume()
    }

    private func noteHangUp(_ instances: Set<String>) {
        guard hangUpObserver != nil, !instances.isEmpty else { return }
        let armed = hungUp.values.min()
        let due = now().addingTimeInterval(activeWindow + 0.1)
        for instance in instances { hungUp[instance] = due }
        if armed == nil { checkHangUps(at: due) }
    }

    private func checkHangUps(at due: Date) {
        later(.until(due)) { [weak self] in
            guard let self, let observe = self.hangUpObserver else { return }
            let now = self.now()
            let ready = self.hungUp.filter { $0.value <= now }
            for instance in ready.keys { self.hungUp[instance] = nil }
            let gone = ready.keys.filter { !self.commands.isLive(instance: $0, at: now) }
            let agents = Set(gone.compactMap { self.agentByInstance[$0] })
            if !agents.isEmpty { observe.queue.async { observe.observe(agents) } }
            if let next = self.hungUp.values.min() { self.checkHangUps(at: next) }
        }
    }

    private func finish(_ fd: Int32) {
        detach(fd)
        close(fd)
    }

    private func detach(_ fd: Int32) {
        readers.removeValue(forKey: fd)?.cancel()
        buffers[fd] = nil
        if parked.contains(where: { $0.fd == fd }) {
            parked.removeAll { $0.fd == fd }
            reschedule()
        }
    }
}

private extension AgentEvent {
    var isReport: Bool {
        switch self {
        case .turnStarted, .turnComplete, .waiting, .notify: true
        default: false
        }
    }

    var isNotify: Bool {
        if case .notify = self { return true }
        return false
    }
}
