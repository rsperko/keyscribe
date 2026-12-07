import Foundation
import KeyScribeKit

public struct AgentPlaceQuery: Equatable, Sendable {
    public var id: String
    public var agent: String
    public var native: String
    public var pid: Int
    public var environment: [String: String] = [:]
    public var placed = false

    public init(id: String, agent: String, native: String, pid: Int, environment: [String: String] = [:], placed: Bool = false) {
        self.id = id
        self.agent = agent
        self.native = native
        self.pid = pid
        self.environment = environment
        self.placed = placed
    }
}

public enum AgentPlaceAnswer: Equatable, Sendable {
    case found(AgentPlace)
    case absent
    case unknown
}

public protocol AgentPlaceReading: Sendable {
    func read(_ queries: [AgentPlaceQuery]) async -> [String: AgentPlaceAnswer]
}

protocol AgentHostAppReading: Sendable {
    func readWithApps(_ queries: [AgentPlaceQuery]) async -> (answers: [String: AgentPlaceAnswer], apps: [String: String])
}

struct CombinedPlaceReader: AgentPlaceReading, AgentHostAppReading {
    var readers: [any AgentPlaceReading]

    func readWithApps(_ queries: [AgentPlaceQuery]) async -> (answers: [String: AgentPlaceAnswer], apps: [String: String]) {
        var answers: [[String: AgentPlaceAnswer]] = []
        var apps: [String: String] = [:]
        for reader in readers {
            if let withApps = reader as? any AgentHostAppReading {
                let read = await withApps.readWithApps(queries)
                answers.append(read.answers)
                apps.merge(read.apps) { first, _ in first }
            } else {
                answers.append(await reader.read(queries))
            }
        }
        return (Self.merged(answers, for: queries), apps)
    }

    func read(_ queries: [AgentPlaceQuery]) async -> [String: AgentPlaceAnswer] {
        var answers: [[String: AgentPlaceAnswer]] = []
        for reader in readers { answers.append(await reader.read(queries)) }
        return Self.merged(answers, for: queries)
    }

    static func merged(_ answers: [[String: AgentPlaceAnswer]], for queries: [AgentPlaceQuery]) -> [String: AgentPlaceAnswer] {
        Dictionary(queries.map { query in
            (query.id, merge(answers.map { $0[query.id] ?? .absent }))
        }, uniquingKeysWith: { first, _ in first })
    }

    static func merge(_ answers: [AgentPlaceAnswer]) -> AgentPlaceAnswer {
        if answers.contains(.unknown) { return .unknown }
        let places = answers.compactMap { if case .found(let place) = $0 { place } else { nil } }
        guard let first = places.first else { return .absent }
        return .found(AgentPlace(
            surface: first.surface, labels: places.flatMap(\.labels),
            containers: places.flatMap(\.containers).reduce(into: []) { if !$0.contains($1) { $0.append($1) } },
            workspace: places.lazy.compactMap(\.workspace).first))
    }
}

struct TerminalPlaceReader: AgentPlaceReading, AgentHostAppReading {
    let surfaces: ResolvedSurfaces
    var walk: @Sendable (Int, [String: String], TerminalFacts) -> TerminalPlaceWalk?
    var facts: @Sendable () -> TerminalFacts
    let answered = HostAnswers()

    init(
        surfaces: ResolvedSurfaces, walk: (@Sendable (Int, [String: String], TerminalFacts) -> TerminalPlaceWalk?)? = nil,
        facts: (@Sendable () -> TerminalFacts)? = nil,
        script: @escaping @Sendable (_ app: String, _ pid: Int, _ body: String) async -> TerminalRead = {
            await TerminalScripting.read($0, pid: $1, body: $2, asking: {}, mayAsk: false)
        }
    ) {
        self.surfaces = surfaces
        self.walk = walk ?? { pid, environment, facts in
            TerminalPlaces.walk(
                agent: pid, facts: facts.reporting(environment, for: pid, keeping: surfaces.environmentKeys), routes: surfaces.routes)
        }
        self.facts = facts ?? { CachedTerminalFacts(SystemTerminalFacts(environmentKeys: surfaces.environmentKeys)) }
        self.script = script
    }

    final class HostAnswers: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String: String] = [:]
        func remember(_ host: String, _ answer: String) { lock.withLock { answers[host] = answer } }
        func last(_ host: String) -> String? { lock.withLock { answers[host] } }
    }
    var script: @Sendable (_ app: String, _ pid: Int, _ body: String) async -> TerminalRead

    func read(_ queries: [AgentPlaceQuery]) async -> [String: AgentPlaceAnswer] {
        await readWithApps(queries).answers
    }

    func readWithApps(_ queries: [AgentPlaceQuery]) async -> (answers: [String: AgentPlaceAnswer], apps: [String: String]) {
        let shared = facts()
        let walks = queries.map { (query: $0, walk: walk($0.pid, $0.environment, shared)) }
        let apps = Dictionary(walks.compactMap { item in item.walk?.app.map { (item.query.id, $0) } }, uniquingKeysWith: { first, _ in first })
        var scripted: [String: String] = [:]
        for host in Set(walks.compactMap { $0.walk?.host.map { "\($0.route)\t\($0.app)\t\($0.pid)" } }).sorted() {
            let parts = host.split(separator: "\t").map(String.init)
            guard parts.count == 3, let route = surfaces.terminal(named: parts[0]), let body = route.placeScript, let pid = Int(parts[2])
            else { continue }
            switch await script(parts[1], pid, body) {
            case .value(let answer):
                scripted[host] = answer
                answered.remember(host, answer)
            case .failed, .neverAsked: scripted[host] = answered.last(host)
            case .notAllowed: break
            }
        }
        return (Dictionary(walks.map { item in
            let unreadable: AgentPlaceAnswer = item.query.placed ? .unknown : .absent
            guard let walk = item.walk else { return (item.query.id, unreadable) }
            if walk.layers.contains(where: \.unresolved) { return (item.query.id, unreadable) }
            var layers = walk.layers
            if let host = walk.host, let route = surfaces.terminal(named: host.route),
               let answer = scripted["\(host.route)\t\(host.app)\t\(host.pid)"],
               let outer = route.places(answer: answer, ttys: host.ttys) {
                layers.append(outer)
            }
            let labels = layers.flatMap(\.labels), containers = layers.flatMap(\.containers)
            guard !containers.isEmpty, let surface = walk.surface else { return (item.query.id, .absent) }
            return (item.query.id, .found(AgentPlace(surface: surface, labels: labels, containers: containers)))
        }, uniquingKeysWith: { first, _ in first }), apps)
    }
}

@MainActor
final class AgentPlaceTracker {
    static let busyInterval: TimeInterval = 3
    static let quietInterval: TimeInterval = 10

    private(set) var places: [String: AgentPlace] = [:]
    private(set) var apps: [String: String] = [:]
    private var stopped = false
    private(set) var checked: Set<String> = []
    private(set) var attempted: Set<String> = []
    private(set) var failingSince: [String: Date] = [:]
    var onChange: (() -> Void)?
    private let reader: any AgentPlaceReading
    private let now: () -> Date
    private let queries: () -> [AgentPlaceQuery]
    private var task: Task<Void, Never>?
    private var pendingAll = false
    private var pendingIds: Set<String> = []
    private var lastRead = Date.distantPast
    private var readAs: [String: AgentPlaceQuery] = [:]

    private let hasIcon: @MainActor (String) -> Bool

    init(
        reader: any AgentPlaceReading, now: @escaping () -> Date = Date.init,
        hasIcon: @escaping @MainActor (String) -> Bool = { InstalledApps.withIcon($0) != nil },
        queries: @escaping () -> [AgentPlaceQuery]
    ) {
        self.hasIcon = hasIcon
        self.reader = reader
        self.now = now
        self.queries = queries
    }

    var reading: Task<Void, Never>? { task }

    func tick() {
        let interval = places.values.contains { !$0.labels.isEmpty } ? Self.busyInterval : Self.quietInterval
        if now().timeIntervalSince(lastRead) >= interval { request() }
    }

    func notice() {
        notice(queries())
    }

    func notice(_ queries: [AgentPlaceQuery]) {
        let changed = queries.filter { readAs[$0.id] != Self.asked($0) }
        if !changed.isEmpty { request(only: Set(changed.map(\.id))) }
    }

    func request() {
        pendingAll = true
        start()
    }

    private func request(only ids: Set<String>) {
        pendingIds.formUnion(ids)
        start()
    }

    private func start() {
        guard task == nil, !stopped else { return }
        task = Task { @MainActor [weak self] in
            while let self, !self.stopped, self.pendingAll || !self.pendingIds.isEmpty {
                let all = self.pendingAll, ids = self.pendingIds
                self.pendingAll = false
                self.pendingIds = []
                let current = self.queries()
                let wanted = all ? current : current.filter { ids.contains($0.id) }
                for query in wanted { self.readAs[query.id] = Self.asked(query) }
                if wanted.count == current.count { self.lastRead = self.now() }
                let reader = self.reader
                let (answers, apps) = wanted.isEmpty ? ([:], [:]) : await Task.detached { () -> ([String: AgentPlaceAnswer], [String: String]) in
                    if let withApps = reader as? any AgentHostAppReading { return await withApps.readWithApps(wanted) }
                    return (await reader.read(wanted), [:])
                }.value
                guard !self.stopped else { break }
                let now = Dictionary(self.queries().map { ($0.id, Self.asked($0)) }, uniquingKeysWith: { first, _ in first })
                let unchanged = Set(wanted.filter { now[$0.id] == Self.asked($0) }.map(\.id))
                self.apply(answers, apps: apps, read: unchanged, listed: Set(now.keys))
            }
            self?.task = nil
        }
    }

    private static func asked(_ query: AgentPlaceQuery) -> AgentPlaceQuery {
        var asked = query
        asked.placed = false
        return asked
    }

    func stop() {
        stopped = true
        task?.cancel()
        onChange = nil
    }

    func unchecked(_ ids: some Sequence<String>) -> Set<String> {
        Set(ids).subtracting(checked)
    }

    func unattempted(_ ids: some Sequence<String>) -> Set<String> {
        Set(ids).subtracting(attempted)
    }

    private func apply(_ read: [String: AgentPlaceAnswer], apps found: [String: String], read asked: Set<String>, listed: Set<String>) {
        var nextApps = apps.filter { listed.contains($0.key) && !asked.contains($0.key) }
        for (id, app) in found where listed.contains(id) && asked.contains(id) && hasIcon(app) { nextApps[id] = app }
        let answers = read.filter { listed.contains($0.key) }
        readAs = readAs.filter { listed.contains($0.key) }
        var next = places.filter { listed.contains($0.key) }
        let nowChecked = checked.intersection(listed).union(answers.filter { $0.value != .unknown }.keys)
        let nowAttempted = attempted.intersection(listed).union(answers.keys)
        var failing = failingSince.filter { listed.contains($0.key) }
        for (id, answer) in answers {
            switch answer {
            case .found(let place):
                next[id] = place
                failing[id] = nil
            case .absent:
                next[id] = nil
                failing[id] = nil
            case .unknown:
                if failing[id] == nil { failing[id] = now() }
            }
        }
        guard nextApps != apps || next != places || nowChecked != checked || nowAttempted != attempted || failing != failingSince
        else { return }
        apps = nextApps
        places = next
        checked = nowChecked
        attempted = nowAttempted
        failingSince = failing
        onChange?()
    }
}
