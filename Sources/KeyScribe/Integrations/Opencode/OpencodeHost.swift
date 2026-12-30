import AppKit
import Foundation
import KeyScribeKit

@MainActor
final class OpencodeHost: AgentHost {
    nonisolated static let kind = AgentKind(
        id: OpencodeSession.agent, displayName: "OpenCode", connectorName: "OpenCode plugin", symbol: AgentSymbol(glyph: "▯", artwork: "opencode"))
    nonisolated static let integration: AgentHostIntegration = {
        var integration = AgentHostIntegration(kind: kind, make: { OpencodeHost() })
        integration.processRule = .opencode
        integration.withSurfaces = { _, surfaces in OpencodeHost(panes: HostPaneReader.reading(.opencode, surfaces: surfaces)) }
        return integration
    }()

    nonisolated static let callTimeout: TimeInterval = 3
    nonisolated static let streamSilence: TimeInterval = 30
    static let installedRecheck: TimeInterval = 60
    nonisolated static let paneLifetime: TimeInterval = 5
    nonisolated static let recentDelivery: TimeInterval = 300
    nonisolated static let listLimit = 50
    nonisolated static let eventBacklog = 1024
    nonisolated static let sentMemory = 32
    nonisolated static let notRunning = "OpenCode isn\u{2019}t running. Start opencode in a terminal to reach its conversations."
    nonisolated static let tooOld =
        "This OpenCode is older than version \(OpencodeInstall.firstSupportedMajor). Update OpenCode to reach its conversations."
    nonisolated static let unanswered = "OpenCode\u{2019}s service didn\u{2019}t answer. Try again in a moment."

    private let instance: String
    private let service: @Sendable () -> OpencodeService?
    private let transport: any OpencodeTransport
    private let installed: () -> Bool
    private let version: @Sendable () async -> String?
    private let panes: HostPaneReader.Read?
    private let showsWindowTitle: @Sendable () -> Bool
    private let frontmost: @MainActor () -> (app: AgentHostApp, title: String)?
    private let now: () -> Date

    private var turns = OpencodeTurns()
    private var sessions: [String: OpencodeSession] = [:]
    private var delivered: [String: Date] = [:]
    private var shownPanes: (at: Date, panes: [HostPane])?
    private var sent: [(session: String, message: String, request: String)] = []
    private var installedSeen: (at: Date, installed: Bool)?
    private var enabled: UUID?
    private var changed: (@MainActor (AgentHostChange) -> Void)?
    private var stream: (any OpencodeStream)?
    private var consumer: Task<Void, Never>?
    private var streamGeneration = 0
    private var openedAt: Date?
    private var seedTask: Task<Void, Never>?
    private var seeding: [OpencodeEvent]?

    init(
        instance: String = OpencodeService.registration(
            home: FileManager.default.homeDirectoryForCurrentUser.path, environment: ProcessInfo.processInfo.environment
        ).deletingLastPathComponent().path,
        service: (@Sendable () -> OpencodeService?)? = nil,
        transport: any OpencodeTransport = OpencodeHTTP(),
        installed: @escaping () -> Bool = { OpencodeInstall.find() != nil },
        version: @escaping @Sendable () async -> String? = OpencodeInstall.version,
        panes: HostPaneReader.Read? = nil,
        showsWindowTitle: @escaping @Sendable () -> Bool = OpencodeHost.readsWindowTitle,
        frontmost: @escaping @MainActor () -> (app: AgentHostApp, title: String)? = HostFront.window,
        now: @escaping () -> Date = Date.init
    ) {
        self.instance = instance
        let registration = URL(fileURLWithPath: instance).appendingPathComponent("service.json")
        self.service = service ?? { OpencodeHost.registered(at: registration) }
        self.transport = transport
        self.installed = installed
        self.version = version
        self.panes = panes
        self.showsWindowTitle = showsWindowTitle
        self.frontmost = frontmost
        self.now = now
    }

    nonisolated static func registered(at file: URL) -> OpencodeService? {
        guard let data = FileManager.default.contents(atPath: file.path), let service = OpencodeService.parse(data),
              let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
              case .started(let started) = ProcessStart.read(pid: service.pid),
              LocalServiceRecord.trusts(processStarted: Date(timeIntervalSince1970: Double(started) / 1000), recordedAt: modified),
              let process = SystemTerminalFacts.arguments(of: service.pid, keeping: []), OpencodeInstall.isService(arguments: process.arguments)
        else { return nil }
        return service
    }

    nonisolated static func readsWindowTitle() -> Bool {
        let file = OpencodeInstall.tuiSettings(home: FileManager.default.homeDirectoryForCurrentUser.path, environment: ProcessInfo.processInfo.environment)
        return OpencodeInstall.showsWindowTitle(settings: FileManager.default.contents(atPath: file.path))
    }

    var isEnabled: Bool {
        if let seen = installedSeen, now().timeIntervalSince(seen.at) < Self.installedRecheck { return seen.installed }
        let found = installed()
        installedSeen = (now(), found)
        return found
    }

    var takesImages: Bool { true }

    func reportsTurns(at location: AgentHostLocation) -> Bool {
        stream != nil && owns(location)
    }

    var reportsDeliveredTurns: Bool { true }

    func watch(_ changed: @escaping @MainActor (AgentHostChange) -> Void) {
        self.changed = changed
    }

    func unwatch() {
        changed = nil
        turnedOff()
    }

    func turnedOff() {
        guard enabled != nil else { return }
        enabled = nil
        dropStream()
        openedAt = nil
        turns = OpencodeTurns()
        sessions = [:]
        delivered = [:]
        shownPanes = nil
        sent = []
    }

    private func owns(_ location: AgentHostLocation) -> Bool {
        location.host == Self.kind.id && location.instance == instance && !location.native.isEmpty
    }

    private func location(_ id: String) -> AgentHostLocation {
        AgentHostLocation(host: Self.kind.id, instance: instance, native: id)
    }

    private func key(_ id: String) -> String { location(id).conversationKey }

    private func call(_ method: String, _ path: String, body: Data? = nil, to service: OpencodeService) async -> OpencodeCall {
        await transport.call(method, path, body: body, to: service, timeout: Self.callTimeout, authority: AgentSendAuthority.current)
    }

    private func get(_ path: String, from service: OpencodeService) async -> Data? {
        guard case .answered(let reply) = await call("GET", path, to: service), reply.ok else { return nil }
        return reply.body
    }

    private(set) var isClosed = false

    func scan() async -> AgentHostScan {
        guard !Task.isCancelled else { return .found([]) }
        let enrollment = enabled ?? UUID()
        enabled = enrollment
        let service = service()
        isClosed = service == nil
        guard let service else {
            dropStream()
            if let version = await version(), !OpencodeInstall.supports(version: version) { return .unreadable(Self.tooOld) }
            return .unreadable(Self.notRunning)
        }
        guard let list = await get("/api/session?parentID=null&archived=false&limit=\(Self.listLimit)", from: service).flatMap(OpencodeSessions.parse),
              enabled == enrollment, let active = await get("/api/session/active", from: service).flatMap(OpencodeSessions.active)
        else { return .unreadable(Self.unanswered) }
        guard enabled == enrollment else { return .found([]) }
        let shown = await processes(showing: list)
        guard enabled == enrollment else { return .found([]) }
        sessions = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let cutoff = now().addingTimeInterval(-Self.recentDelivery)
        delivered = delivered.filter { $0.value > cutoff && sessions[$0.key] != nil }
        var listed: [AgentSession] = []
        var titles: [String: String] = [:]
        var shownInstead: [String: String] = [:]
        for session in list {
            let asking = turns.asking(session.id)
            let running = active.contains(session.id) || turns.running[session.id] != nil
            guard shown[session.id] != nil || running || asking != nil || delivered[session.id] != nil else { continue }
            var entry = session.agentSession(instance: instance, running: running, asking: asking)
            entry.pid = shown[session.id]
            listed.append(entry)
            if let title = session.shownTitle {
                if turns.titledByUser(session.id) { titles[key(session.id)] = title } else { shownInstead[key(session.id)] = title }
            }
        }
        ensureStream(from: service)
        return .found(listed, titles: titles, shownInstead: shownInstead)
    }

    private func processes(showing list: [OpencodeSession]) async -> [String: Int] {
        guard let panes, showsWindowTitle() else { return [:] }
        let current: [HostPane]
        if let known = shownPanes, now().timeIntervalSince(known.at) < Self.paneLifetime {
            current = known.panes
        } else {
            let enrollment = enabled
            let fresh = await panes { _ in true }
            guard enabled == enrollment else { return [:] }
            let kept = (shownPanes?.panes ?? []).filter { fresh.unread.contains($0.pid) }
            current = fresh.panes + kept
            shownPanes = (fresh.unread.isEmpty ? now() : .distantPast, current)
        }
        var shown: [String: Set<Int>] = [:]
        for pane in current {
            guard let id = OpencodePaneTitle.session(in: pane.title, among: list) else { continue }
            shown[id, default: []].insert(pane.pid)
        }
        return shown.compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    private func ensureStream(from service: OpencodeService) {
        guard changed != nil, stream == nil,
              openedAt.map({ now().timeIntervalSince($0) >= HostDiscovery.fallbackInterval }) ?? true
        else { return }
        openedAt = now()
        streamGeneration += 1
        let generation = streamGeneration
        seeding = []
        let (events, sink) = AsyncStream<OpencodeEvent>.makeStream(bufferingPolicy: .bufferingOldest(Self.eventBacklog))
        stream = transport.stream(
            from: service,
            onEvent: { data in if case .dropped = sink.yield(data) { sink.finish() } },
            onClose: { sink.finish() })
        consumer = Task { @MainActor [weak self] in
            for await data in events { self?.received(data, generation: generation) }
            self?.closed(generation: generation)
        }
        seedTask = Task { @MainActor [weak self] in
            await self?.seed(from: service, generation: generation)
        }
    }

    private func seed(from service: OpencodeService, generation: Int) async {
        guard generation == streamGeneration, !Task.isCancelled else { return }
        let active = await get("/api/session/active", from: service).flatMap(OpencodeSessions.active) ?? []
        guard generation == streamGeneration else { return }
        var lost: [String] = []
        for (session, turn) in turns.running {
            if active.contains(session), let created = turn.created,
               let idle = await get("/api/session/\(session)/message?type=idle&limit=1&order=desc", from: service),
               OpencodeMessages.stillRunning(idle, since: created) { continue }
            lost.append(session)
        }
        guard generation == streamGeneration else { return }
        var parents: [String: String] = [:]
        var reads: [(permissions: Data?, forms: Data?)] = []
        for session in active.sorted() {
            let path = "/api/session/\(session)"
            async let detail = get(path, from: service)
            async let permissions = get(path + "/permission", from: service)
            async let forms = get(path + "/form", from: service)
            let (record, pending, asked) = await (detail, permissions, forms)
            guard generation == streamGeneration else { return }
            parents[session] = record.flatMap(OpencodeSessions.parent)
            reads.append((pending, asked))
        }
        var read = active
        while let ancestor = parents.values.first(where: { !read.contains($0) }) {
            read.insert(ancestor)
            parents[ancestor] = await get("/api/session/\(ancestor)", from: service).flatMap(OpencodeSessions.parent)
            guard generation == streamGeneration else { return }
        }
        for session in lost { report(turns.finish(session, reason: "disconnected", key: key), native: session) }
        report(turns.seedPrompts(parents: parents, reads: reads, key: key), native: nil)
        let queued = seeding ?? []
        seeding = nil
        for event in queued { apply(event) }
        changed?(.listing)
    }

    private func received(_ event: OpencodeEvent, generation: Int) {
        guard generation == streamGeneration else { return }
        if let count = seeding?.count {
            guard count < Self.eventBacklog else { return closed(generation: generation) }
            seeding?.append(event)
            return
        }
        apply(event)
    }

    private func apply(_ event: OpencodeEvent) {
        var native: String?
        let changes = turns.apply(event) { id in
            native = id
            return key(id)
        }
        report(changes, native: native)
    }

    private func report(_ changes: [OpencodeChange], native: String?) {
        var relist = false
        for change in changes {
            switch change {
            case .listing:
                relist = true
            case .delivered(let session, let message, let turn):
                guard let index = sent.firstIndex(where: { $0.session == session && $0.message == message }) else { continue }
                changed?(.delivered(request: sent.remove(at: index).request, at: location(session), turn: turn))
            case .event(let event):
                changed?(.event(event))
                if let session = native, let state = state(after: event, in: session) {
                    changed?(.state(location(session), state))
                }
            }
        }
        if relist { changed?(.listing) }
    }

    private func state(after event: AgentEvent, in session: String) -> AgentLiveState? {
        switch event {
        case .turnStarted(_, _, nil), .turnComplete:
            if let prompt = turns.asking(session) { return AgentLiveState.userDialog.named(by: prompt) }
            if case .turnStarted = event { return .working }
            return .idle
        case .waiting(_, let prompt?): return AgentLiveState.userDialog.named(by: prompt)
        case .waiting(_, nil): return turns.running[session] == nil ? .idle : .working
        default: return nil
        }
    }

    private func closed(generation: Int) {
        guard generation == streamGeneration else { return }
        let ranLongEnough = openedAt.map { now().timeIntervalSince($0) >= HostDiscovery.fallbackInterval } ?? false
        dropStream()
        if ranLongEnough { changed?(.listing) }
    }

    private func dropStream() {
        streamGeneration += 1
        seedTask?.cancel()
        seedTask = nil
        consumer?.cancel()
        consumer = nil
        stream?.cancel()
        stream = nil
        seeding = nil
    }

    func deliver(_ text: String, images: [String], request: String, to location: AgentHostLocation) async -> AgentHostDelivery {
        await deliver(text, images: images, request: request, to: location, stillWanted: { true })
    }

    func deliver(
        _ text: String, images: [String], request: String, to location: AgentHostLocation, stillWanted: @escaping @MainActor () -> Bool
    ) async -> AgentHostDelivery {
        guard let enrollment = enabled else { return .withdrawn }
        guard owns(location) else { return .refused("OpenCode no longer lists this conversation.") }
        guard let service = service() else { return .refused(Self.notRunning) }
        let session = location.native
        let id = OpencodeMessages.messageId(request: request)
        var prompt: [String: Any] = ["id": id, "text": text, "delivery": "steer"]
        if !images.isEmpty { prompt["files"] = images.map { ["uri": URL(fileURLWithPath: $0).absoluteString] } }
        guard let body = try? JSONSerialization.data(withJSONObject: prompt) else { return .refused("OpenCode did not take the message.") }
        guard !Task.isCancelled, stillWanted() else { return .withdrawn }
        sent.append((session, id, request))
        if sent.count > Self.sentMemory { sent.removeFirst(sent.count - Self.sentMemory) }
        let result = await call("POST", "/api/session/\(session)/prompt", body: body, to: service)
        if result == .withdrawn {
            if enabled == enrollment { sent.removeAll { $0.session == session && $0.message == id } }
            return .withdrawn
        }
        guard case .answered(let reply) = result else { return .uncertain }
        if (400..<500).contains(reply.status) {
            if enabled == enrollment { sent.removeAll { $0.session == session && $0.message == id } }
            return .refused("OpenCode did not take the message.")
        }
        guard reply.ok, OpencodeMessages.isMessage(reply.body, id: id) else { return .uncertain }
        guard enabled == enrollment else { return .accepted }
        delivered[session] = now()
        return turns.asking(session, includingChildren: false) == nil ? .accepted : .queued
    }

    func confirm(request: String, at location: AgentHostLocation) async -> Bool? {
        guard let enrollment = enabled, owns(location), let service = service() else { return nil }
        let id = OpencodeMessages.messageId(request: request)
        guard case .answered(let reply) = await call("GET", "/api/session/\(location.native)/message/\(id)", to: service),
              enabled == enrollment else { return nil }
        if reply.ok, OpencodeMessages.isMessage(reply.body, id: id) { return true }
        guard let inbox = await get("/api/session/\(location.native)/inbox", from: service), enabled == enrollment else { return nil }
        let waiting = (try? JSONSerialization.jsonObject(with: inbox) as? [String: Any])?["data"] as? [[String: Any]]
        return waiting?.contains { $0["id"] as? String == id }
    }

    func rename(_ location: AgentHostLocation, to name: String) async -> Bool {
        guard enabled != nil, owns(location), let service = service(),
              let body = try? JSONSerialization.data(withJSONObject: ["title": name]),
              case .answered(let reply) = await call("PATCH", "/api/session/\(location.native)", body: body, to: service)
        else { return false }
        return reply.ok
    }

    func front(among locations: [AgentHostLocation], reported: AgentHostLocation?, in app: AgentHostApp?) async -> AgentHostFront {
        guard enabled != nil, showsWindowTitle(), let (app, title) = frontmost() else { return .unknown }
        guard let id = OpencodePaneTitle.session(in: title, among: Array(sessions.values)),
              let shown = locations.first(where: { owns($0) && $0.native == id }) else { return .unknown }
        return .shown(shown, in: app)
    }
}
