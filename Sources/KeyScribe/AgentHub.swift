import ApplicationServices
import Foundation
import KeyScribeKit

protocol AgentTransport: AnyObject {
    func enqueue(_ command: AgentCommand, for session: String, instance: String?, waitsForInstance: Bool)
    func enqueue(_ command: AgentCommand, for session: String, on holder: AgentCommandQueue.Holder)
    func isLive(session: String) -> Bool
    func isLive(instance: String) -> Bool
    func liveness(sessions: Set<String>, instances: Set<String>) -> AgentLiveness
    func withdraw(_ id: String) -> Bool
    func forget(session: String)
    func rehello(session: String)
    func silence(agents: Set<String>)
}

struct AgentLiveness: Equatable {
    var sessions: Set<String>
    var instances: Set<String>
}

extension AgentBridgeServer: AgentTransport {}

extension AgentTransport {
    func enqueue(_ command: AgentCommand, for session: String, on holder: AgentCommandQueue.Holder) {
        enqueue(command, for: session, instance: holder.instance)
    }

    func enqueue(_ command: AgentCommand, for session: String, instance: String? = nil) {
        enqueue(command, for: session, instance: instance, waitsForInstance: false)
    }
}

enum AgentReceipt: Equatable {
    enum PromptBoxCause: Equatable { case afterStop, awaitingReturn, besideText, joinedDraft, joinedDraftMidTurn }
    enum KeptReason: Equatable {
        case composing, typedSince, interrupted, connectionGap, dialog, inPromptBox(PromptBoxCause), declined(by: String, saying: String, besideText: Bool)
    }
    enum NotSentReason: Equatable {
        case conversationEnded, connectorNotRunning(fix: String? = nil), conversationChanged, stopped, cancelled, expired, disconnected, refused(String), hostRefused(String)
        case hostTakesNoMessages(String)
        case newConversationNotInFront(String), couldNotStart(String)
        case tooLarge(bytes: Int), connectionDropped
    }

    case sent(String)
    case sentWithDraft(String)
    case queued(String, waitingOn: AgentDeliveryDecision.QueueReason = .working)
    case kept(String, reason: KeptReason)
    case notSent(String?, reason: NotSentReason)
    case uncertain(String)
    case waiting(String, busy: Bool = false)
}

@MainActor
final class AgentHub {
    private struct Request {
        let message: AgentOutbox.Message
        let handle: String
        let attempt: Int
        let retry: Int
        var box = false
        var phase = Phase.handing
        var check: Check?
        var keepsRecords: Set<String> = []
        var turnDuringHandOff: TurnDuringHandOff?
        var awaitedTurn: AwaitedTurn?

        var answered: Bool { phase != .handing }

        var wire: String { retry == 0 ? message.id : "\(message.id)~\(retry)" }
    }

    private enum Phase {
        case handing, waiting, inDoubt
    }

    private struct Check {
        let id: String
        var lost: Bool
        var vouches = false
        var answered = false
    }

    private enum TurnDuringHandOff {
        case started(String, prompt: String?)
        case ended
    }

    private enum AwaitedTurn: Equatable {
        case next
        case inputOf(String)
    }

    private struct Traced {
        var conversation: String
        var delivery: AgentDelivery
    }

    static let runningGrace: TimeInterval = 5
    static let defaultCheckWait: Duration = .seconds(2)
    private static let keptDeliveries = 64
    nonisolated static let movedOnAfter: TimeInterval = 120

    var onNotice: ((AgentReceipt, _ request: String, _ conversation: String) -> Void)?
    var onForget: ((_ request: String) -> Void)?
    var onLeftInPromptBox: ((_ request: String, _ conversation: String, _ handle: String) -> Void)?
    var onChange: (() -> Void)?
    var onResult: ((_ conversation: String, _ handle: String, _ answer: String, _ requested: Bool, _ origin: String?, _ cause: SpokenResult.Cause?) -> Void)?
    var onEnded: ((_ conversation: String, _ handle: String, _ body: String, _ requested: Bool, _ origin: String?) -> Void)?
    var onAttention: ((_ conversation: String, _ handle: String, _ attention: AgentAttention?, _ requested: Bool) -> Void)?
    var onWithdraw: ((_ conversation: String) -> Void)?
    var onDelivery: ((_ request: String, _ fact: HistoryEntry.Fact) -> Void)?
    private var traced: [String: Traced] = [:]
    private var tracedOrder: [String] = []
    private var asked: [String: (text: String, at: Date, conversation: String)] = [:]
    private var askedOrder: [String] = []
    private var lastAsked: [String: Date] = [:]
    private var attempts = 0
    private var retries: [String: Int] = [:]
    var speaks: () -> Bool = { false }
    var bundledVersion: (_ agent: String) -> String? = { _ in nil }
    private var awaitingResult: [String: String] = [:]
    private var awaitedRequests: [String: String] = [:]
    private(set) var nextTyped: [String: PromptBoxTake] = [:]
    private(set) var steersWaiting: [String: [WaitingSteer]] = [:]
    private var awaitedStamp: [String: Int] = [:]
    private var takenIn: [String] = []
    private var stamps = 0
    private var filed: [String: Filing] = [:]
    private var inHosts: [String: String] = [:]
    private(set) var rehelloAsked: Set<String> = []
    private(set) var expected: Set<String> = []
    private var carriedNames: [String: (from: String, previous: [String])] = [:]
    private var processIdentities: [String: ProcessIdentity] = [:]
    private var hostFollows: [String: [HostFollow]] = [:]
    private var endedTurns: [String: [EndedTurn]] = [:]
    private var continuing: [String: (request: String, at: Date)] = [:]
    private var namedTurns: [String: [(turn: String, request: String, stamp: Int)]] = [:]
    private var delivering: [String: String] = [:]
    private(set) var linked: [String: String] = [:]
    private var excludedWhenForgotten: Set<String>? = []
    private var matched: Set<String> = []
    private var heldResults: [String: () -> Void] = [:]
    private var uncertainHosted: [String: (handle: String, conversation: String, withDraft: Bool)] = [:]
    struct PromptBoxTake {
        var request: String
        var typedAt: Date?
    }
    struct WaitingSteer {
        var request: String
        var prompt: String
    }
    var typedTurnWindow: TimeInterval = 5
    private var requested: Set<String> = []
    private(set) var nextRequested: Set<String> = []
    private var attention: [String: AgentAttention] = [:]
    private var goneSince: [String: Date] = [:]
    private var awaitedHandles: [String: String] = [:]
    private var liveSessions: Set<String> = []
    private var waitingPrompts: [String: AgentPrompt] = [:]
    private(set) var directory = AgentDirectory()
    private(set) var namesProblem: String?
    private(set) var namesNotSaved: String?
    private(set) var discoveryProblems: [String: String] = [:]
    private var shownProblems: [String: String] = [:]
    private var lastScan: [String: [AgentSession]] = [:]
    private var scannedIds: [String: Set<String>] = [:]

    private var scanIndex: [String: [String: [Int]]] = [:]
    private var scannedPids: [Int: Set<String>]?

    private func scanned(_ agent: String, _ sessions: [AgentSession]) {
        lastScan[agent] = sessions
        scannedIds[agent] = Set(sessions.map { AgentSessionID.make(agent: $0.agent, native: $0.id) })
        scanIndex[agent] = Dictionary(grouping: sessions.indices, by: { sessions[$0].id })
        scannedPids = nil
    }

    private func scannedEntries(_ agent: String, _ native: String) -> [AgentSession] {
        guard let listed = lastScan[agent] else { return [] }
        return (scanIndex[agent]?[native] ?? []).map { listed[$0] }
    }

    private func sessionsRunning(_ pid: Int) -> Set<String> {
        if scannedPids == nil {
            var pids: [Int: Set<String>] = [:]
            for (agent, listed) in lastScan {
                for entry in listed { if let pid = entry.pid { pids[pid, default: []].insert(AgentSessionID.make(agent: agent, native: entry.id)) } }
            }
            scannedPids = pids
        }
        return scannedPids?[pid] ?? []
    }
    private var lastExtras: [String: AgentScanExtras] = [:]
    private var staleAgents: Set<String> = []
    private var shownExtras: [String: AgentScanExtras] = [:]
    private var scanTask: Task<Void, Never>?
    private var pendingScan: (rereading: Bool, agents: Set<String>?, reusingProcesses: Bool)?
    private var outstanding: [String: Outstanding] = [:]
    private var connectorNamesAt: [String: Date] = [:]
    private(set) var stopped = false
    private var savedRemembered: [String: RememberedName] = [:]
    let exclusions: AgentExclusions
    private(set) var exclusionsNotSaved: String?
    var disconnected: [AgentConversation] { directory.disconnected }
    var onSilence: ((_ conversation: String) -> Void)?

    private let transport: AgentTransport
    private let nameStore: AgentNameStore?
    private let focus: AgentTerminalFocusing?
    private let front: AgentFronting?
    private let glance: AgentFronting?
    private let discoveries: [any AgentDiscovery]
    private let hosts: [HostDiscovery]
    private let addresses: [AgentNativeAddress]
    private let addressesTurnedOn: @MainActor (String) -> Bool
    private let hostDeadline: Duration
    private let hostOpenDeadline: Duration?
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var handOffSleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var scheduleReceiptTimeout: (@escaping @MainActor () async -> Void) -> Void = { action in Task { await action() } }
    private let hostConfirmDelay: Duration
    private let heldLimit: Duration
    private(set) var retryWaiting: Set<String> = []
    private var lastEndedTurn: [String: String] = [:]
    private let processEnvironment: (_ pid: Int, _ keys: Set<String>) -> [String: String]
    private let processParent: (_ pid: Int) -> Int?
    private let accessibilityTrusted: @MainActor () -> Bool
    private let receiptTimeout: Duration
    private let handOffLimit: Duration
    private let checkWait: Duration
    private let makeId: () -> String
    private let now: () -> Date
    private var outbox = AgentOutbox()
    private var requests: [String: Request] = [:]
    private var waiters: [String: CheckedContinuation<AgentReceipt, Never>] = [:]
    private let pending: AgentPendingReplies
    private var disconnections: [String: Int] = [:]
    private var sendAuthorities: [String: [ObjectIdentifier: AgentSendAuthority]] = [:]
    private(set) var installations: [String: String] = [:]
    private struct Connector {
        let session: String
        let isHost: Bool
        let features: Set<String>
        let codeVersion: String?
        let connection: String
    }
    private var connectors: [String: Connector] = [:]
    private var sessionInstances: [String: [String]] = [:]
    private var environments: [String: [String: String]] = [:]
    private var prompts: [String: Int] = [:]
    private(set) var typedCounts: [String: Int] = [:]
    private(set) var absorbed: [String: [(turn: String, prompt: String, stamp: Int)]] = [:]
    struct Steered {
        let wire: String
        let request: String
        let handle: String
        let conversation: String
    }

    private(set) var steered: [Steered] = []
    private(set) var leftInBox: [String: [Steered]] = [:]
    private var filledWires: [String: String] = [:] {
        didSet { if filledWires.count > Self.keptDeliveries { filledWires.remove(at: filledWires.startIndex) } }
    }
    private enum HostJoin { case sent, empty, kept(AgentReceipt.KeptReason), unknown, withdrawn(AgentReceipt.NotSentReason) }
    private enum HostStart { case sent(withDraft: Bool), refused(String, detail: String?), unknown, withdrawn, dropped }
    private var startFollows: [String: [HostFollow]] = [:]
    private var newConversationShown: [String: String] = [:]
    private struct HostReportWaiter {
        let copies: Set<String>
        let continuation: CheckedContinuation<Bool, Never>
        let timer: Task<Void, Never>
    }
    private var hostReportWaiters: [Int: HostReportWaiter] = [:]
    private var nextHostReportWaiter = 0
    private var hostReportsHeard: [String: Int] = [:]
    private var hostScanRounds = (started: 0, finished: 0)
    var promptBoxCheckWait: Duration = .seconds(1)
    private var connectorNames: [String: String?] = [:]
    private(set) var registryNames: [String: String?] = [:]
    private var labels: [String: String] = [:]
    private var handingOff: [String: String] = [:]
    private(set) var running: [String: Date] = [:]
    private var turns: [String: String] = [:]
    private var lastUsed: [String: Date] = [:]
    private var visibleByHost: [String: Set<String>] = [:]
    private let recencyStore: AgentRecencyStore?
    private var recency: AgentRecency
    private var shownByHost: [String: String] = [:]
    private struct DisconnectedFront { let reporter: String; let conversation: String }
    private var disconnectedShownByHost: [String: DisconnectedFront] = [:]
    private var shownWithDraft: [String: String] = [:]

    init(
        transport: AgentTransport, discovery: [any AgentDiscovery], names: AgentNameStore? = nil,
        focus: AgentTerminalFocusing? = nil, front: AgentFronting? = nil, glance: AgentFronting? = nil,
        receiptTimeout: Duration = .seconds(8), handOffLimit: Duration = .seconds(30), checkWait: Duration = AgentHub.defaultCheckWait,
        disconnectGrace: Duration = AgentHub.defaultDisconnectGrace, scanDeadline: Duration = AgentHub.defaultScanDeadline, exclusions: AgentExclusions = AgentExclusions(nil),
        places: (any AgentPlaceReading)? = nil, hosts: [AgentHostIntegration] = [], addresses: [AgentNativeAddress] = [],
        hostAllowed: @escaping @MainActor (String) -> Bool = { _ in false },
        hostDeadline: Duration = AgentHub.defaultHostDeadline, hostOpenDeadline: Duration? = nil,
        hostConfirmDelay: Duration = .seconds(3), heldLimit: Duration = .seconds(120),
        processEnvironment: @escaping (_ pid: Int, _ keys: Set<String>) -> [String: String] = { _, _ in [:] },
        processParent: @escaping (_ pid: Int) -> Int? = { _ in nil },
        now: @escaping () -> Date = Date.init, makeId: @escaping () -> String = { UUID().uuidString },
        accessibilityTrusted: @escaping @MainActor () -> Bool = { AXIsProcessTrusted() }
    ) {
        self.accessibilityTrusted = accessibilityTrusted
        self.processEnvironment = processEnvironment
        self.processParent = processParent
        self.hosts = hosts.map { host in HostDiscovery(host, allowed: { hostAllowed(host.kind.id) }, now: now) }
        self.addresses = addresses + hosts.compactMap(\.addresses)
        self.addressesTurnedOn = hostAllowed
        self.hostDeadline = hostDeadline
        self.hostOpenDeadline = hostOpenDeadline
        self.hostConfirmDelay = hostConfirmDelay
        self.heldLimit = heldLimit
        self.exclusions = exclusions
        self.transport = transport
        pending = AgentPendingReplies(withdraw: transport.withdraw)
        self.disconnectGrace = disconnectGrace
        self.scanDeadline = scanDeadline
        nameStore = names
        recencyStore = names.map { AgentRecencyStore(directory: $0.directory) }
        recency = recencyStore?.load() ?? AgentRecency()
        self.focus = focus
        self.front = front
        self.glance = glance
        discoveries = discovery + self.hosts
        self.receiptTimeout = receiptTimeout
        self.handOffLimit = handOffLimit
        self.checkWait = checkWait
        self.now = now
        self.makeId = makeId
        if recency.prune(at: now()) { recencyStore?.save(recency) }
        adopt(names?.load() ?? .names([:]))
        placeTracker = places.map { reader in
            AgentPlaceTracker(reader: reader, now: now) { [weak self] in self?.placeQueries ?? [] }
        }
        placeTracker?.onChange = { [weak self] in self?.refresh() }
        for discovery in discoveries {
            let agent = discovery.kind.id
            discovery.follow { [weak self] native, title in self?.retitle(native, as: title, agent: agent) }
        }
        silenceHostsTurnedOff()
        for source in self.hosts { watch(source) }
    }

    private func watch(_ source: HostDiscovery) {
        let agent = source.kind.id
        source.host.watch { [weak self, weak source] change in
            guard let self, let source, !self.stopped else { return }
            switch change {
            case .listing:
                source.expect()
                requestScan(rereadingTitles: false, agents: [agent])
            case .event(let event):
                self.handle(event.renamingSession { AgentSessionID.make(agent: agent, native: $0) })
            case .delivered(let request, let location, let turn, let position):
                guard location.host == agent else { return }
                self.followDelivered(request, turn: turn, position: position, in: AgentSessionID.make(agent: agent, native: location.conversationKey))
            case .state(let location, let state):
                guard location.host == agent, let listed = self.lastScan[agent],
                      listed.contains(where: { $0.id == location.conversationKey })
                else { return }
                source.note(state, at: location)
                self.scanned(agent, source.overlaid(listed))
                self.refresh()
            }
        }
    }

    private(set) var placeTracker: AgentPlaceTracker?
    private var silencedHosts: Set<String>?

    func hostApp(of conversation: AgentConversation) -> String? {
        let shown = host(of: conversation).flatMap { source, location in source.host.appShowing(location) }.flatMap(InstalledApps.withKnownIcon)
        return shown ?? placeTracker?.apps[conversation.id]
    }

    private func silenceHostsTurnedOff() {
        let off = Set(hosts.filter { !$0.isEnabled }.map(\.kind.id))
        guard off != silencedHosts else { return }
        silencedHosts = off
        for source in hosts where off.contains(source.kind.id) { source.turnedOff() }
        forgetVisible(of: off)
        transport.silence(agents: off)
    }

    private static func newestOfEach(_ entries: [AgentSession]) -> [AgentSession] {
        var kept: [String: Int] = [:]
        var result: [AgentSession] = []
        for entry in entries {
            guard let index = kept[entry.id] else {
                kept[entry.id] = result.count
                result.append(entry)
                continue
            }
            if (entry.startedAt ?? .min) > (result[index].startedAt ?? .min) { result[index] = entry }
        }
        return result
    }

    private static func isGenerated(_ reported: String?, _ title: AgentTitle) -> Bool {
        guard let reported, let generated = title.generatedTitle, title.explicitName == nil else { return false }
        return AgentHandles.matchKey(reported) == AgentHandles.matchKey(generated)
    }

    private var placeQueries: [AgentPlaceQuery] {
        (directory.conversations + directory.disconnected).compactMap(placeQuery)
    }

    private func placeQuery(_ conversation: AgentConversation) -> AgentPlaceQuery? {
        guard let pid = conversation.pid else { return nil }
        return AgentSessionID.split(conversation.id).map {
            AgentPlaceQuery(
                id: conversation.id, agent: $0.agent, native: $0.native, pid: pid,
                environment: environments[conversation.id] ?? [:], placed: placeTracker?.places[conversation.id] != nil)
        }
    }

    func placesUnread(_ ids: [String]) -> Bool {
        let readable = Set(placeQueries.map(\.id))
        return placeTracker.map { !$0.unattempted(ids.filter(readable.contains)).isEmpty } ?? false
    }

    func readPlaces() {
        placeTracker?.request()
    }

    func tickPlaces(settingsOpen: Bool) {
        guard settingsOpen else { return }
        placeTracker?.tick()
    }

    var sharedNames: [String: AgentRecipient.SharedName] {
        guard namesProblem == nil else { return [:] }
        return directory.sharedPlaceNames
    }

    func defaultName(for id: String) -> AgentDirectory.DefaultName? {
        directory.defaultName(for: id)
    }

    func useDefaultName(_ id: String) throws {
        guard namesProblem == nil else { throw NamesUnavailable() }
        guard directory.chosenNames[id] != nil else { return }
        var restored = directory
        restored.useDefaultName(id)
        try nameStore?.save(restored.chosenNames, remembered: restored.remembered, excluded: exclusions.excluded)
        savedRemembered = restored.remembered
        namesNotSaved = nil
        directory = restored
        refresh()
        sendLabels()
        onChange?()
    }

    struct NamesUnavailable: LocalizedError {
        var errorDescription: String? { "Names are off until they can be loaded." }
    }

    var names: [String: String] {
        guard namesProblem == nil else { return [:] }
        return Dictionary(directory.conversations.map { ($0.handle, $0.id) }, uniquingKeysWith: { first, _ in first })
    }

    var rows: [String] { directory.conversations.map(\.id) }

    var watchedFolders: [URL] { discoveries.flatMap(\.watchedFolders) }

    var candidates: [AgentCandidate] { discoveries.flatMap { lastExtras[$0.kind.id]?.candidates ?? [] } }

    struct Unconnected: Equatable {
        var agent: String
        var folder: String
        var row: String
        var name: String { "\(agent) in \(folder)" }
    }

    var unconnected: [Unconnected] {
        discoveries.flatMap { discovery in
            (lastExtras[discovery.kind.id]?.candidates ?? []).map {
                Unconnected(agent: discovery.kind.displayName, folder: URL(fileURLWithPath: $0.cwd).lastPathComponent, row: $0.rowId)
            }
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var discoveredSetupsByAgent: [String: [String]] { lastExtras.mapValues(\.setups) }

    var lastSeen: Set<String> {
        var seen: Set<String> = []
        for (agent, sessions) in lastScan {
            let carried = staleAgents.contains(agent) ? Set(sessions.map(\.id)) : lastExtras[agent]?.carried ?? []
            for native in carried { seen.insert(AgentSessionID.make(agent: agent, native: native)) }
        }
        return seen
    }

    func handle(of id: String) -> String? {
        directory.listed(id: id)?.handle
    }

    private var kinds: [AgentKind] { discoveries.map(\.kind) + hosts.map(\.kind) }

    var agentNames: [String: String] {
        Dictionary(kinds.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
    }

    var agentSymbols: [String: AgentSymbol] {
        Dictionary(kinds.compactMap { kind in kind.symbol.map { (kind.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    var registeredKinds: [AgentKind] { kinds }

    func kind(of id: String) -> AgentKind? {
        guard let conversation = directory.listed(id: id) else { return nil }
        return discoveries.first { $0.kind.id == conversation.runningAgent }?.kind
    }

    private func stillRunning(_ remembered: RememberedName) -> Bool {
        discoveries.first { $0.kind.id == remembered.agent }?.stillRunning(remembered) ?? false
    }

    var recordingOrder: [AgentConversation] {
        AgentRoster.recordingOrder(directory.conversations, lastUsed: lastUsed)
    }

    var onScreen: Set<String> {
        let shown = visibleByHost.values.reduce(into: Set<String>()) { $0.formUnion($1) }.filter { !exclusions.excludes($0) }
        guard !shown.isEmpty else { return [] }
        return pluginHeld(shown)
    }

    private func forgetVisible(of agents: Set<String>) {
        visibleByHost = visibleByHost.filter { slot, _ in !agents.contains { slot.hasPrefix(Self.slot($0, "")) } }
    }

    func seenConversations(onScreen: Set<String>) -> [AgentConversation] {
        let hidden = unnameable(onScreen: onScreen)
        return hidden.isEmpty ? recordingOrder : recordingOrder.filter { !hidden.contains($0.id) }
    }

    func closeness(of id: String, onScreen: Set<String>) -> AgentNameTier {
        if onScreen.contains(id) { return .shown }
        return recency.tier(of: id, prominence: directory.conversation(id: id)?.prominence ?? [], now: now())
    }

    func unnameable(onScreen: Set<String>) -> Set<String> {
        Set((directory.conversations + directory.disconnected).filter { $0.prominence.contains(.hidden) && !onScreen.contains($0.id) }.map(\.id))
    }

    func noteUsed(_ id: String) {
        let at = now()
        lastUsed[id] = at
        recency.used(id, at: at)
        recencyStore?.save(recency)
    }

    var needsDictationSeed: Bool { !recency.historySeeded }

    func seedDictations(_ dictations: [String: Date]) {
        guard !recency.historySeeded else { return }
        var current: [String: Date] = [:]
        for (id, at) in dictations {
            let mapped = directory.conversation(id: id) != nil ? id : counterpart(of: id).flatMap { directory.conversation(id: $0)?.id } ?? id
            if at > current[mapped] ?? .distantPast { current[mapped] = at }
        }
        recency.seed(dictations: current, at: now())
        recencyStore?.save(recency)
    }

    func open(
        _ id: String, stillWanted: @escaping @MainActor @Sendable () -> Bool = { true },
        asking: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) async -> AgentFocusResult {
        guard let conversation = directory.conversations.first(where: { $0.id == id }) else { return .none }
        if let (source, location) = host(of: conversation) {
            guard stillWanted() else { return .none }
            let late = AgentHostOpen.refused("\(source.kind.displayName) didn\u{2019}t answer in time.")
            switch await within(hostOpenDeadline ?? source.host.openDeadline, otherwise: late, { await source.host.open(location, stillWanted: stillWanted) }) {
            case .opened: return .exact
            case .requested: return .requested(source.kind.displayName)
            case .refused(let why): return stillWanted() && !Task.isCancelled ? .refused(why) : .none
            case .failed, .unsupported: break
            }
        }
        guard let pid = conversation.pid else { return .none }
        let pane = await focus?.focus(
            session: id, pid: pid, environment: environments[id] ?? [:], stillWanted: stillWanted, asking: asking) ?? .none
        guard pane == .exact, sharesProcess(of: conversation) else { return pane }
        return await askFront(id, show: true, stillWanted: stillWanted) == id ? .exact : .conversationNotShown
    }

    private func sharesProcess(of conversation: AgentConversation) -> Bool {
        guard let pid = conversation.pid else { return false }
        return (directory.conversations + disconnected).contains { $0.pid == pid && $0.id != conversation.id }
    }

    func opensConversation(_ id: String) async -> Bool {
        guard let conversation = directory.conversations.first(where: { $0.id == id }) else { return false }
        if let (source, _) = host(of: conversation), source.host.opensConversations { return true }
        guard let pid = conversation.pid, let focus else { return false }
        if sharesProcess(of: conversation), connector(for: id, with: "front") == nil { return false }
        return await focus.selects(pid: pid, environment: environments[id] ?? [:])
    }

    func sessionInFront(asking: @escaping @MainActor @Sendable (String) -> Void = { _ in }) async -> FrontSession? {
        let answer = if let front { await answerInFront(front, asking: asking) } else { FrontAnswer.nothing }
        if case .refused = answer { return nil }
        if let shown = answer.session { return shown }
        return await hostInFront()
    }

    func sessionInFrontWithoutAsking() async -> FrontSession? {
        if let glance, !frontCandidates.isEmpty {
            let answer = await answerInFront(glance)
            if case .refused = answer { return nil }
            if let shown = answer.session { return shown }
        }
        return await hostInFront()
    }

    func terminalSessionInFrontWithoutAsking() async -> FrontSession? {
        guard let glance, !frontCandidates.isEmpty else { return nil }
        return await answerInFront(glance).session
    }

    func terminalAnswerInFrontWithoutAsking() async -> FrontAnswer {
        guard let glance else { return .nothing }
        guard !frontCandidates.isEmpty else { return await glance.refusal().map(FrontAnswer.refused) ?? .nothing }
        return await answerInFront(glance)
    }

    private func answerInFront(
        _ reader: AgentFronting, asking: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) async -> FrontAnswer {
        let candidates = frontCandidates
        let answer = await reader.answer(among: candidates, asking: asking)
        guard case .several(let ids, let app, _) = answer, let first = ids.first else { return answer }
        let refusal = FrontAnswer.refused(
            "\(agentName(of: first)) didn\u{2019}t confirm which conversation this pane shows, so \(Branding.appName) can\u{2019}t tell which one is in front.")
        let tied = Set(ids)
        let matches = candidates.filter { tied.contains($0.id) }.sorted { $0.id < $1.id }
        guard matches.count == tied.count, Set(matches.map(\.pid)).count == 1,
              let reporter = ids.first(where: { connector(for: $0, with: "front") != nil }),
              let shown = await askFront(reporter), tied.contains(shown), !Task.isCancelled,
              await reader.answer(among: frontCandidates, asking: { _ in }) == answer, !Task.isCancelled,
              frontCandidates.filter({ tied.contains($0.id) }).sorted(by: { $0.id < $1.id }) == matches
        else { return refusal }
        return .shown(FrontSession(id: shown, app: app))
    }

    static func newConversation(in host: String) -> String {
        AgentSessionID.make(agent: host, native: newConversationNative)
    }

    private static let newConversationNative = "new conversation"

    private static func carriesNewConversations(_ session: String) -> Bool {
        AgentSessionID.native(session).hasPrefix(newConversationNative + "@")
    }

    private static func instance(of session: String) -> String? {
        let key = AgentSessionID.native(session)
        return key.firstIndex(of: "@").map { String(key[key.index(after: $0)...]) }
    }

    enum HostCopyNotReady: Equatable {
        case missing(String)
        case notConnected(String)
        case notSetUp(String)
        case needsAccessibility(String)
        case windowUnknown(String)
        case nothingShown(String)
        case pageSilent(String)
        case pageUnfocused(String, AgentPageView)
        case notListed(String)
        case cannotStart(String)
        case unavailable(String)
        case notAnswering(String)
        case cameBackUnconfirmed(String)

        var pageView: AgentPageView? {
            if case .pageUnfocused(_, let view) = self { view } else { nil }
        }

        var caseName: String {
            switch self {
            case .missing: "missing"
            case .notConnected: "notConnected"
            case .notSetUp: "notSetUp"
            case .needsAccessibility: "needsAccessibility"
            case .windowUnknown: "windowUnknown"
            case .nothingShown: "nothingShown"
            case .pageSilent: "pageSilent"
            case .pageUnfocused: "pageUnfocused"
            case .notListed: "notListed"
            case .cannotStart: "cannotStart"
            case .unavailable: "unavailable"
            case .notAnswering: "notAnswering"
            case .cameBackUnconfirmed: "cameBackUnconfirmed"
            }
        }

        var isSpecific: Bool {
            switch self {
            case .nothingShown, .pageSilent: false
            default: true
            }
        }

        var isPageWord: Bool {
            switch self {
            case .nothingShown, .pageSilent, .pageUnfocused: true
            default: false
            }
        }
    }

    struct HostRecovery: Equatable {
        let host: String
        let name: String
        let conversation: String?
        var number: String?
        var port: Int?

        func admits(_ id: String, onPort port: Int?) -> Bool {
            if let conversation { return id == conversation }
            guard let number, let (agent, native) = AgentSessionID.split(id), agent == host, port == self.port else { return false }
            return native.hasPrefix(number + "@")
        }
    }

    struct HostFrontCheck {
        var shown: FrontSession?
        var starts = false
        var notReady: HostCopyNotReady?
        var copySlot: String?
        var recovery: HostRecovery?
        var fresh = false
        var app: FrontApp?
        var pagePort: Int?
        var reportedAt: UInt64?
        var copyName: String?
        var unanswered = false
        var readsFront = false
        var pageUnfocused = false
        var trace: FrontReadTrace?
    }

    private enum FreshRead: Sendable {
        case answered(AgentHostFocus?)
        case timedOut
    }

    func checkHostFront(
        fresh: Bool = false, answerWithin: Duration? = nil, reported: (@MainActor (HostFrontCheck) -> Void)? = nil
    ) async -> HostFrontCheck {
        var fallback = HostFrontCheck()
        var anyFresh = false
        let started = DispatchTime.now().uptimeNanoseconds
        for source in hosts {
            var focus: AgentHostFocus?
            var timedOut = false
            var pending: FrontReadTrace?
            if !source.isEnabled, source.host.readsFront {
                focus = Self.unenrolled(source)
            } else if fresh, source.host.readsFront {
                let early: @MainActor (AgentHostFocus) -> Void = { [weak self] early in
                    guard let reported else { return }
                    Task { @MainActor [weak self] in
                        guard let self, source.isEnabled else { return }
                        var check = await self.shownCheck(of: source, focus: early) ?? HostFrontCheck()
                        check.copyName = early.copy?.name
                        check.readsFront = true
                        check.pageUnfocused = early.pageUnfocused != nil
                        check.copySlot = early.copy.map { Self.slot(source.kind.id, $0.instance) }
                        reported(check)
                    }
                }
                switch await within(answerWithin ?? hostDeadline, otherwise: FreshRead.timedOut, {
                    .answered(await source.host.freshFocusInFront(reporting: early))
                }) {
                case .answered(let answer): focus = answer
                case .timedOut:
                    timedOut = true
                    pending = source.host.latestFrontRead.flatMap { ($0.askedAt ?? 0) >= started ? $0 : nil }
                }
            } else {
                focus = await within(hostDeadline, otherwise: nil) { await source.host.focusInFront(requireClaim: false) }
            }
            let read = focus?.fresh == true
            anyFresh = anyFresh || read
            fallback.unanswered = fallback.unanswered || timedOut || focus?.unanswered == true
            fallback.readsFront = fallback.readsFront || source.isEnabled && source.host.readsFront && (focus != nil || timedOut)
            let copySlot = focus?.copy.map { Self.slot(source.kind.id, $0.instance) }
            if read, let focus, let copySlot { adopt(fresh: focus, of: source, in: copySlot) }
            var dropped: String?
            if source.isEnabled {
                if fallback.copyName == nil { fallback.copyName = focus?.copy?.name }
                if focus != nil || !source.host.readsFront, var check = await shownCheck(of: source, focus: focus, dropped: &dropped) {
                    check.copySlot = copySlot
                    check.fresh = read
                    check.copyName = focus?.copy?.name
                    check.readsFront = source.host.readsFront
                    check.trace = focus?.trace
                    return check
                }
            }
            var trace = focus?.trace ?? pending
            if trace != nil, trace?.dropped == nil { trace?.dropped = dropped }
            if let focus, fallback.notReady == nil, let notReady = notReady(in: source, focus: focus) {
                let recovery = focus.copy.flatMap { copy -> HostRecovery? in
                    guard !copy.answering else { return nil }
                    if let addressed = focus.addressed {
                        return HostRecovery(
                            host: source.kind.id, name: copy.name,
                            conversation: AgentSessionID.make(agent: source.kind.id, native: addressed.conversationKey))
                    }
                    return focus.addressedNumber.map {
                        HostRecovery(host: source.kind.id, name: copy.name, conversation: nil, number: $0, port: focus.pagePort)
                    }
                }
                if read, trace != nil, trace?.dropped == nil { trace?.dropped = "notReady: \(notReady.caseName)" }
                fallback = HostFrontCheck(
                    notReady: notReady, copySlot: focus.copy.map { Self.slot(source.kind.id, $0.instance) }, recovery: recovery, fresh: read,
                    app: focus.app.map { FrontApp(bundle: $0.bundle, pid: $0.pid, name: $0.name, window: $0.window) },
                    copyName: focus.copy?.name ?? fallback.copyName, unanswered: fallback.unanswered, readsFront: fallback.readsFront,
                    trace: trace ?? fallback.trace)
            }
            if let trace, fallback.trace == nil { fallback.trace = trace }
        }
        fallback.fresh = fallback.fresh || anyFresh && fallback.notReady == nil
        return fallback
    }

    private func shownCheck(of source: HostDiscovery, focus: AgentHostFocus?) async -> HostFrontCheck? {
        var dropped: String?
        return await shownCheck(of: source, focus: focus, dropped: &dropped)
    }

    private func shownCheck(of source: HostDiscovery, focus: AgentHostFocus?, dropped: inout String?) async -> HostFrontCheck? {
        let unanswered = focus?.unanswered == true
        if let shown = await inFront(of: source, focus: focus, dropped: &dropped) {
            return HostFrontCheck(shown: shown, pagePort: focus?.pagePort, reportedAt: focus?.reportedAt, unanswered: unanswered)
        }
        guard let focus, focus.allowsNewConversation, let app = focus.app, startCarrier(source, instance: app.instance) != nil else { return nil }
        return HostFrontCheck(
            shown: FrontSession(
                id: Self.newConversation(in: source.kind.id), app: FrontApp(bundle: app.bundle, pid: app.pid, name: app.name, window: app.window)),
            starts: true, reportedAt: focus.reportedAt, unanswered: unanswered)
    }

    private func adopt(fresh focus: AgentHostFocus, of source: HostDiscovery, in slot: String) {
        let mine = (directory.conversations + disconnected).filter { $0.host?.host == source.kind.id && $0.host?.instance == focus.copy?.instance }
        shownByHost[slot] = focus.conversation.map { location in
            mine.first { $0.host == location }?.id ?? AgentSessionID.make(agent: source.kind.id, native: location.conversationKey)
        }
        if !focus.allowsNewConversation {
            newConversationShown[slot] = nil
        } else if newConversationShown[slot] == nil {
            let held = pluginHeld(mine.map(\.id))
            newConversationShown[slot] = mine.first {
                held.contains($0.id) && pluginFeatures(of: $0.id).contains(AgentBridgeFeature.start.rawValue) && !exclusions.excludes($0.id)
            }?.id
        }
    }

    private static func unenrolled(_ source: HostDiscovery) -> AgentHostFocus? {
        source.host.copyInFront().flatMap { $0.enrolled ? nil : AgentHostFocus(copy: $0) }
    }

    func hostCopyNotReadyInFront() async -> HostCopyNotReady? {
        for source in hosts {
            let found = source.isEnabled || !source.host.readsFront
                ? await within(hostDeadline, otherwise: nil, { await source.host.focusInFront(requireClaim: false) })
                : Self.unenrolled(source)
            guard let focus = found,
                  let notReady = notReady(in: source, focus: focus)
            else { continue }
            return notReady
        }
        return nil
    }

    private func notReady(in source: HostDiscovery, focus: AgentHostFocus) -> HostCopyNotReady? {
        if let problem = focus.problem { return .unavailable(problem) }
        guard let copy = focus.copy else { return nil }
        guard copy.answering else { return .notAnswering(copy.name) }
        guard copy.setUp else { return .notSetUp(copy.name) }
        guard copy.enrolled else { return .missing(copy.name) }
        let held = self.held(source, instance: copy.instance)
        guard !held.isEmpty else { return .notConnected(copy.name) }
        guard accessibilityTrusted() else { return .needsAccessibility(copy.name) }
        guard let window = focus.app, window.window != nil, window.instance == copy.instance else {
            return .windowUnknown(copy.name)
        }
        let slot = Self.slot(source.kind.id, copy.instance)
        if let thread = shownByHost[slot], held.contains(thread),
           focus.conversation.map({ AgentSessionID.make(agent: source.kind.id, native: $0.conversationKey) == thread }) ?? !focus.resolvesConversation {
            return (directory.conversations + disconnected).contains { $0.id == thread } ? nil : .notListed(copy.name)
        }
        if focus.allowsNewConversation, let page = newConversationShown[slot], held.contains(page) {
            return pluginFeatures(of: page).contains(AgentBridgeFeature.start.rawValue) ? nil : .cannotStart(copy.name)
        }
        if let view = focus.pageUnfocused { return .pageUnfocused(copy.name, view) }
        return focus.pageSilent ? .pageSilent(copy.name) : .nothingShown(copy.name)
    }

    func copyConnected(_ slot: String) -> Bool {
        let parts = slot.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, let source = hosts.first(where: { $0.kind.id == parts[0] }) else { return false }
        return !held(source, instance: parts[1]).isEmpty
    }

    private func held(_ source: HostDiscovery, instance: String) -> Set<String> {
        pluginHeld(sessionInstances.keys.filter { AgentSessionID.agent(of: $0) == source.kind.id && Self.instance(of: $0) == instance })
    }

    struct HostReportMark { fileprivate let heard: [String: Int] }

    private static let hostsListed = ""
    private static let scanRound = "\n"
    private static let takeInput = "\t"

    private var hostListings: Int { hosts.reduce(0) { $0 + $1.listings } }

    func hostReportMark() -> HostReportMark {
        HostReportMark(heard: hostReportsHeard)
    }

    func copyReported(_ copySlot: String?, since mark: HostReportMark) -> Bool {
        guard let copySlot else { return false }
        return hostReportsHeard[copySlot, default: 0] != mark.heard[copySlot, default: 0]
    }

    var parkedOnHostReport: Bool {
        hostReportWaiters.values.contains { !$0.copies.contains(Self.scanRound) }
    }

    func nextHostReport(
        since mark: HostReportMark, watching copySlot: String? = nil, awaitingRefresh: Bool = false, wakesOnInput: Bool = false,
        before deadline: ContinuousClock.Instant, timing: AgentTake.Timing? = nil
    ) async -> Bool {
        let id = nextHostReportWaiter
        nextHostReportWaiter += 1
        var copies: Set<String> = [Self.hostsListed]
        if awaitingRefresh { copies.insert(Self.scanRound) }
        if wakesOnInput { copies.insert(Self.takeInput) }
        if let copySlot { copies.insert(copySlot) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, !stopped, (timing?.now() ?? ContinuousClock.now) < deadline else { return continuation.resume(returning: false) }
                if copies.contains(where: { hostReportsHeard[$0, default: 0] != mark.heard[$0, default: 0] }) {
                    return continuation.resume(returning: true)
                }
                let timer = Task { @MainActor [weak self] in
                    if let timing { try? await timing.sleepUntil(deadline) }
                    else { try? await Task.sleep(until: deadline) }
                    self?.resumeHostReportWaiter(id, false)
                }
                hostReportWaiters[id] = HostReportWaiter(copies: copies, continuation: continuation, timer: timer)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resumeHostReportWaiter(id, false) }
        }
    }

    func heardTakeInput() {
        heardHostReport(from: Self.takeInput)
    }

    private func heardHostReport(from copy: String) {
        hostReportsHeard[copy, default: 0] += 1
        for (id, waiter) in hostReportWaiters where waiter.copies.contains(copy) { resumeHostReportWaiter(id, true) }
    }

    private func resumeHostReportWaiter(_ id: Int, _ answer: Bool) {
        guard let waiter = hostReportWaiters.removeValue(forKey: id) else { return }
        waiter.timer.cancel()
        waiter.continuation.resume(returning: answer)
    }

    func hostSessionInFront() async -> FrontSession? {
        await hostInFront()
    }

    func paneProblemWithoutAsking() async -> String? {
        await glance?.focusProblem()
    }

    private func startingHost(_ id: String) -> HostDiscovery? {
        guard let (agent, native) = AgentSessionID.split(id), native == Self.newConversationNative else { return nil }
        return hosts.first { $0.kind.id == agent }
    }

    func newConversationName(_ id: String) -> String? {
        startingHost(id).map { Self.newConversationName(of: $0.kind) }
    }

    private static func newConversationName(of kind: AgentKind) -> String {
        "a new \(kind.displayName) conversation"
    }

    private static func slot(_ host: String, _ instance: String?) -> String { host + "\n" + (instance ?? "") }

    private func shown(in slots: [String: String], host: String, instance: String?) -> String? {
        instance.flatMap { slots[Self.slot(host, $0)] }
    }

    private func shown(in slots: [String: String], by source: HostDiscovery, instance: String?) -> String? {
        let mine = slots.filter { $0.key.hasPrefix(Self.slot(source.kind.id, nil)) }
        guard mine.count > 1 else { return mine.first?.value }
        return shown(in: slots, host: source.kind.id, instance: instance)
    }

    private func startCarrier(_ source: HostDiscovery, instance: String?) -> String? {
        guard source.isEnabled, let carrier = shown(in: newConversationShown, host: source.kind.id, instance: instance),
              pluginHolds(carrier),
              pluginFeatures(of: carrier).contains(AgentBridgeFeature.start.rawValue), !exclusions.excludes(carrier)
        else { return nil }
        return carrier
    }

    func newConversationInFront() async -> FrontSession? {
        for source in hosts where source.isEnabled {
            guard let focus = await within(hostDeadline, otherwise: nil, { await source.host.focusInFront(requireClaim: true) }),
                  focus.allowsNewConversation, let app = focus.app, startCarrier(source, instance: app.instance) != nil
            else { continue }
            return FrontSession(id: Self.newConversation(in: source.kind.id), app: FrontApp(bundle: app.bundle, pid: app.pid, name: app.name, window: app.window))
        }
        return nil
    }

    private func start(_ text: String, through source: HostDiscovery, request: String, inFront: Bool) async -> AgentReceipt {
        let host = source.kind.id
        remember(asked: text, for: request, in: request)
        let name = Self.newConversationName(of: source.kind)
        let notInFront = AgentReceipt.notSent(nil, reason: .newConversationNotInFront(source.kind.displayName))
        guard inFront,
              let focus = await within(hostDeadline, otherwise: nil, { await source.host.focusInFront(requireClaim: true) }),
              focus.allowsNewConversation,
              let carrier = startCarrier(source, instance: focus.app?.instance)
        else { return notInFront }
        let known = Set((directory.conversations + disconnected).filter { $0.host?.host == host }.map(\.id))
        let at = now()
        let copy = Self.slot(host, Self.instance(of: carrier))
        var follows = startFollows[copy, default: []] + [HostFollow(
            prompt: AgentPromptDigest.of(text), request: request, expires: at.addingTimeInterval(Self.hostTurnWait), known: known, sentAt: at)]
        let dropped = follows.enumerated().filter { index, follow in
            (follow.expires ?? .distantFuture) <= at || index < follows.count - Self.hostFollowLimit
        }.map(\.element.request)
        follows.removeAll { dropped.contains($0.request) }
        for old in dropped { uncertainHosted[old] = nil }
        startFollows[copy] = follows
        let wire = makeId()
        let wait = receiptTimeout
        let answer = await pending.wait(
            for: wire, in: carrier, timeout: wait, timedOut: HostStart.unknown, cancelled: .ends(uncollected: .withdrawn, collected: .unknown),
            disconnected: .keepsWaiting,
            send: { send(.start(id: wire, expectedSession: carrier, text: text, expiresAt: deadline(after: wait)), to: carrier) }
        ) { event in
            switch event {
            case .submitted(_, _, let report): .sent(withDraft: report.withDraft)
            case .refused(_, let reason, let detail): reason == Self.unclearRefusal ? .unknown : .refused(reason, detail: detail)
            case .undelivered(_, let reason, let mayHaveArrived, _):
                mayHaveArrived ? .unknown : reason == AgentCommandQueue.Undeliverable.cut.rawValue ? .dropped : .refused("", detail: nil)
            default: nil
            }
        }
        switch answer {
        case .sent(let withDraft):
            return withDraft ? .sentWithDraft(name) : .sent(name)
        case .unknown:
            uncertainHosted[request] = (name, Self.newConversation(in: host), false)
            return .uncertain(name)
        case .withdrawn:
            startFollows[copy]?.removeAll { $0.request == request }
            return .notSent(nil, reason: .cancelled)
        case .dropped:
            startFollows[copy]?.removeAll { $0.request == request }
            return .notSent(nil, reason: .connectionDropped)
        case .refused(let reason, let detail):
            startFollows[copy]?.removeAll { $0.request == request }
            if let detail { return .kept(name, reason: .declined(by: source.kind.displayName, saying: detail, besideText: reason == "added")) }
            switch reason {
            case "draft": return .kept(name, reason: .composing)
            case "added": return .kept(name, reason: .inPromptBox(.besideText))
            case "filled": return .kept(name, reason: .inPromptBox(.awaitingReturn))
            case "gone": return notInFront
            default: return .notSent(nil, reason: .couldNotStart(source.kind.displayName))
            }
        }
    }

    private func hostInFront() async -> FrontSession? {
        for source in hosts where source.isEnabled {
            if let shown = await inFront(of: source) { return shown }
        }
        return nil
    }

    func hostShows(_ id: String) async -> Bool? {
        guard let hosted = (directory.conversations + disconnected).first(where: { $0.id == id })?.host?.host else { return nil }
        guard let source = hosts.first(where: { $0.kind.id == hosted }), source.isEnabled else { return false }
        let front = await inFront(of: source)
        Log.agents.debug(
            "\(source.kind.displayName, privacy: .public) has \(front.flatMap { self.handle(of: $0.id) } ?? "no listed conversation", privacy: .private) in front")
        return front?.id == id
    }

    func showsInFront(_ id: String, glancing front: AgentFronting) async -> Bool {
        if await hostShows(id) == true { return true }
        guard (directory.conversations + disconnected).first(where: { $0.id == id })?.pid != nil else { return false }
        return await answerInFront(front).session?.id == id
    }

    private func inFront(of source: HostDiscovery, focus: AgentHostFocus? = nil) async -> FrontSession? {
        var dropped: String?
        return await inFront(of: source, focus: focus, dropped: &dropped)
    }

    private func inFront(of source: HostDiscovery, focus: AgentHostFocus?, dropped: inout String?) async -> FrontSession? {
        let mine = (directory.conversations + disconnected).filter { $0.host?.host == source.kind.id }
        guard !mine.isEmpty else {
            if focus?.fresh == true, let shown = focus?.conversation {
                dropped = droppedInFront("mine", "no listed \(source.kind.displayName) conversation; the read shows \(shown.native)")
            }
            return nil
        }
        let locations = mine.compactMap(\.host)
        let focus = if let focus { focus } else { await within(hostDeadline, otherwise: nil) { await source.host.focusInFront(requireClaim: true) } }
        if let focus, focus.resolvesConversation {
            if let location = focus.disconnected, let app = focus.app,
               let shown = mine.first(where: { $0.host == location }), userDisconnected(shown.id),
               focus.fresh && !focus.unanswered || disconnectedFront(of: source, instance: app.instance) == shown.id {
                return FrontSession(id: shown.id, app: FrontApp(bundle: app.bundle, pid: app.pid, name: app.name, window: app.window))
            }
            guard let location = focus.conversation, let app = focus.app else { return nil }
            guard locations.contains(location), let shown = mine.first(where: { $0.host == location }) else {
                if focus.fresh { dropped = droppedInFront("locations", "\(location.native) is not among the listed conversations of its copy") }
                return nil
            }
            let slotted = self.shown(in: shownByHost, by: source, instance: app.instance)
            let holds = slotted.map(pluginHolds) ?? false
            let reported = slotted.flatMap { id in holds ? mine.first { $0.id == id }?.host : nil }
            guard reported == location else {
                if focus.fresh {
                    let slot = slotted.map { id in
                        let number = mine.first { $0.id == id }?.host?.native ?? String(AgentSessionID.native(id).prefix { $0 != "@" })
                        return "\(number) (\(holds ? "held" : "not held by its connector"))"
                    } ?? "empty"
                    dropped = droppedInFront("reported", "the read shows \(location.native), the hub's slot for its copy shows \(slot)")
                }
                return nil
            }
            return FrontSession(id: shown.id, app: FrontApp(bundle: app.bundle, pid: app.pid, name: app.name, window: app.window))
        }
        let app = focus?.app
        let connected = shown(in: shownByHost, by: source, instance: app?.instance)
            .flatMap { id in pluginHolds(id) ? mine.first { $0.id == id }?.host : nil }
        let quiet = disconnectedFront(of: source, instance: app?.instance).flatMap { id in mine.first { $0.id == id }?.host }
        let reported = [connected, quiet].compactMap { $0 }.first { app?.instance == nil || $0.instance == app?.instance } ?? connected ?? quiet
        guard case .shown(let location, let app) = await within(
            hostDeadline, otherwise: AgentHostFront.unknown, { await source.host.front(among: locations, reported: reported, in: app) }),
              let shown = mine.first(where: { $0.host == location })
        else { return nil }
        return FrontSession(id: shown.id, app: FrontApp(bundle: app.bundle, pid: app.pid, name: app.name, window: app.window))
    }

    var latestFrontReads: [FrontReadTrace] { hosts.compactMap { $0.host.latestFrontRead } }

    private func droppedInFront(_ guardName: String, _ detail: String) -> String {
        Log.agents.notice("inFront dropped the front read at \(guardName, privacy: .public): \(detail, privacy: .public)")
        return "inFront (\(guardName)): \(detail)"
    }

    var frontCandidates: [AgentFrontCandidate] {
        (directory.conversations + disconnected).compactMap { conversation in
            conversation.pid.map { AgentFrontCandidate(id: conversation.id, pid: $0, environment: environments[conversation.id] ?? [:]) }
        }
    }

    static let focusTimeout: Duration = .seconds(3)

    func focusInPlace(_ session: String, definition: String, within timeout: Duration = focusTimeout) async -> TerminalSelection {
        guard liveSession(session), holder(of: session) != nil else { return .notFound }
        let features = features(of: session)
        guard features.contains(AgentBridgeFeature.focus.rawValue), features.contains(AgentBridgeFeature.focusDefinitions.rawValue) else {
            return directory.conversations.first(where: { $0.id == session }).map(runsOlderConnector) == true ? .outdated : .unsupported
        }
        let id = makeId()
        let expiresAt = deadline(after: timeout)
        return await pending.wait(
            for: id, in: session, timeout: timeout, timedOut: TerminalSelection.notFound, cancelled: .ends(.notFound), disconnected: .ends(.notFound),
            send: { send(.focus(id: id, expectedSession: session, expiresAt: expiresAt, definition: definition), to: session) }
        ) { event in
            switch event {
            case .focused: .selected
            case .refused(_, let reason, _): reason == "unknownFocus" ? .outdated : .notFound
            case .undelivered: .notFound
            default: nil
            }
        }
    }

    private func connector(for session: String, with feature: String) -> AgentCommandQueue.Holder? {
        guard !exclusions.excludes(session), liveSession(session), let instance = holder(of: session), liveInstance(instance),
              let connector = connectors[instance], !connector.isHost, connector.features.contains(feature) else { return nil }
        return AgentCommandQueue.Holder(instance: instance, connection: connector.connection)
    }

    private static let conversationCommandTimeout: Duration = .milliseconds(750)

    private func askFront(
        _ session: String, show: Bool = false, stillWanted: @escaping @MainActor () -> Bool = { true }
    ) async -> String? {
        guard let holder = connector(for: session, with: "front") else { return nil }
        let event = await conversationCommand(in: session, on: holder, stillWanted: stillWanted) { id, expiresAt in
            .front(id: id, expectedSession: session, expiresAt: expiresAt, show: show)
        } answeredBy: { event in
            if case .fronted = event { true } else { false }
        }
        if case .fronted(_, let shown) = event { return shown }
        return nil
    }

    private func conversationCommand(
        in session: String, on holder: AgentCommandQueue.Holder, stillWanted: @MainActor () -> Bool = { true },
        make: (String, Date) -> AgentCommand, answeredBy: @escaping (AgentEvent) -> Bool
    ) async -> AgentEvent? {
        let id = makeId()
        let timeout = Self.conversationCommandTimeout
        let command = make(id, deadline(after: timeout))
        return await pending.wait(
            for: id, in: session, timeout: timeout, timedOut: nil, cancelled: .ends(nil), disconnected: .ends(nil),
            send: {
                guard stillWanted(), !Task.isCancelled else {
                    _ = pending.handle(.undelivered(request: id, reason: "cancelled", handedOff: false))
                    return
                }
                transport.enqueue(command, for: session, on: holder)
            }
        ) { event in
            switch event {
            case .refused, .undelivered: return .some(nil)
            default: return answeredBy(event) ? .some(event) : nil
            }
        }
    }

    func runsOlderConnector(_ conversation: AgentConversation) -> Bool {
        runsOlderConnector(conversation, holder: holder(of: conversation.id))
    }

    private func runsOlderConnector(_ conversation: AgentConversation, holder: String?) -> Bool {
        guard let connector = holder.flatMap({ connectors[$0] }), !connector.isHost, let bundled = bundledVersion(conversation.runningAgent)
        else { return false }
        return connector.codeVersion != bundled
    }

    var olderConnectors: Set<String> { Set(directory.conversations.filter(runsOlderConnector).map(\.id)) }

    private enum RenameTarget {
        case host(HostDiscovery, AgentHostLocation)
        case connector(AgentCommandQueue.Holder)
    }
    private var queuedRenames: [String: (name: String, target: RenameTarget)] = [:]
    private var renaming: Set<String> = []

    func rename(_ id: String, to name: String) throws {
        guard namesProblem == nil else { throw NamesUnavailable() }
        guard directory.conversation(id: id) != nil else { return }
        var renamed = directory
        try renamed.rename(id, to: name)
        try nameStore?.save(renamed.chosenNames, remembered: renamed.remembered, excluded: exclusions.excluded)
        savedRemembered = renamed.remembered
        namesNotSaved = nil
        directory = renamed
        sendLabels()
        onChange?()
        guard let conversation = directory.conversations.first(where: { $0.id == id }) else { return }
        let target: RenameTarget
        if let (source, location) = host(of: conversation) {
            target = .host(source, location)
        } else if conversation.host == nil, let holder = connector(for: id, with: "rename") {
            target = .connector(holder)
        } else {
            queuedRenames[id] = nil
            return
        }
        queuedRenames[id] = (conversation.handle, target)
        guard renaming.insert(id).inserted else { return }
        Task { [weak self] in
            while let self, let rename = self.queuedRenames.removeValue(forKey: id) {
                switch rename.target {
                case .host(let source, let location):
                    let renamed = await source.host.rename(location, to: rename.name)
                    guard renamed, self.queuedRenames[id] == nil else { continue }
                    source.expect()
                    await self.rescan(rereadingTitles: false, agents: [source.kind.id])
                case .connector(let holder):
                    guard self.connector(for: id, with: "rename") == holder else { continue }
                    _ = await self.conversationCommand(in: id, on: holder) { request, expiresAt in
                        .rename(id: request, expectedSession: id, text: rename.name, expiresAt: expiresAt)
                    } answeredBy: { event in
                        if case .renamed = event { true } else { false }
                    }
                }
            }
            self?.renaming.remove(id)
        }
    }

    func isExcluded(_ id: String) -> Bool { exclusions.excludes(id) }

    private func userDisconnected(_ id: String) -> Bool { exclusions.isKnown && exclusions.excludes(id) }

    private func disconnectedFront(of source: HostDiscovery, instance: String?) -> String? {
        let reports = disconnectedShownByHost.filter { $0.key.hasPrefix(Self.slot(source.kind.id, nil)) }
        guard let report = instance.flatMap({ reports[Self.slot(source.kind.id, $0)] }) ?? (reports.count == 1 ? reports.first?.value : nil),
              pluginHolds(report.reporter), !exclusions.excludes(report.reporter), userDisconnected(report.conversation)
        else { return nil }
        return report.conversation
    }

    var openPrompts: [String: AgentPrompt] { waitingPrompts }

    var formerNames: [String: String] {
        guard namesProblem == nil else { return [:] }
        return directory.formerNames
    }

    var disconnectedNames: [String: String] {
        guard namesProblem == nil else { return [:] }
        return Dictionary(disconnected.map { ($0.handle, $0.id) }, uniquingKeysWith: { first, _ in first })
    }

    var nativeRoster: AgentNativeRoster {
        let listed = namesProblem == nil ? directory.conversations + disconnected : []
        let places = effectivePlaces
        let reaching = sharedNames.reduce(into: [String: [String]]()) { reaching, shared in
            for handle in shared.value.names { reaching[handle, default: []].append(shared.key) }
        }
        let members = listed.map { conversation in
            AgentNativeRoster.Member(
                agent: conversation.agent, native: conversation.host?.native ?? AgentSessionID.native(conversation.id),
                id: conversation.id, handle: conversation.handle,
                otherNames: (reaching[conversation.handle] ?? []).sorted(),
                workspace: places[conversation.id]?.workspace)
        }
        return AgentNativeRoster(
            addresses: addresses.filter { address in addressesTurnedOn(address.agent) || members.contains { $0.agent == address.agent } },
            members: members)
    }

    private var effectivePlaces: [String: AgentPlace] {
        let hostPlaces = lastExtras.values.reduce(into: [String: AgentPlace]()) { places, extras in
            places.merge(extras.places) { kept, _ in kept }
        }
        return (placeTracker?.places ?? [:]).merging(hostPlaces) { tracked, _ in tracked }
    }

    func disconnect(_ id: String) {
        guard exclusions.isKnown else { return }
        exclusions.insert(id)
        if let other = counterpart(of: id) { exclusions.insert(other) }
        let sessions = [id] + [counterpart(of: id)].compactMap { $0 }
        for session in sessions { endSends(to: session) }
        forgetSteered { sessions.contains($0.conversation) }
        for left in sessions.flatMap({ leftInBox.removeValue(forKey: $0) ?? [] }) {
            filledWires[left.request] = nil
            onForget?(left.request)
        }
        uncertainHosted = uncertainHosted.filter { !sessions.contains($0.value.conversation) }
        for (request, conversation) in delivering where conversation == id { stopFollowingHosted(request, in: id) }
        hostFollows[id] = nil
        continuing[id] = nil
        endedTurns[id] = nil
        namedTurns[id] = nil
        shownByHost = shownByHost.filter { $0.value != id && $0.value != counterpart(of: id) }
        shownWithDraft = shownWithDraft.filter { $0.value != id && $0.value != counterpart(of: id) }
        newConversationShown = newConversationShown.filter { $0.value != id && $0.value != counterpart(of: id) }
        visibleByHost = visibleByHost.mapValues { $0.subtracting([id] + [counterpart(of: id)].compactMap { $0 }) }
        saveExclusions()
        for message in outbox.withdraw(conversation: id) {
            retries[message.id] = nil
            report(.notSent(handle(of: id), reason: .disconnected), for: message.id, in: id)
        }
        for (request, entry) in requests where entry.message.conversation == id && !entry.answered {
            if transport.withdraw(entry.wire) {
                clearHandOff(request)
                settle(request, .notSent(entry.handle, reason: .disconnected))
            }
        }
        queuedRenames[id] = nil
        pending.withdraw(sessions: Set(sessions))
        stopAwaiting(id)
        nextRequested.remove(id)
        waitingPrompts[id] = nil
        lastUsed[id] = nil
        onSilence?(id)
        send(.quiet(id: makeId(), expectedSession: id), to: id)
        refresh()
        onChange?()
    }

    func disconnections(of id: String) -> Int { disconnections[id, default: 0] }

    func holds(_ id: String, since: Int) -> Bool {
        !stopped && !exclusions.excludes(id) && disconnections(of: id) == since
    }

    private func holds(_ message: AgentOutbox.Message) -> Bool { holds(message.conversation, since: message.since) }

    private func endSends(to session: String) {
        disconnections[session, default: 0] += 1
        for authority in (sendAuthorities.removeValue(forKey: session) ?? [:]).values { authority.revoke() }
    }

    private func dropSendAuthority(_ authority: AgentSendAuthority, of conversation: String) {
        sendAuthorities[conversation]?[ObjectIdentifier(authority)] = nil
        if sendAuthorities[conversation]?.isEmpty == true { sendAuthorities[conversation] = nil }
    }

    func isLeftInPromptBox(_ request: String, in conversation: String) -> Bool {
        leftInBox[conversation]?.contains { $0.request == request } == true
    }

    func reconnect(_ id: String) {
        guard exclusions.isKnown, exclusions.remove(id) else { return }
        if let other = counterpart(of: id) { _ = exclusions.remove(other) }
        saveExclusions()
        send(.admit(id: makeId(), expectedSession: id), to: id)
        refresh()
        onChange?()
        requestScan(rereadingTitles: true)
    }

    func retrySavingExclusions() {
        saveExclusions()
        onChange?()
    }

    private func saveExclusions() {
        guard let nameStore else { return }
        do {
            try nameStore.save(directory.chosenNames, remembered: directory.remembered, excluded: exclusions.excluded)
            savedRemembered = directory.remembered
            exclusionsNotSaved = nil
        } catch {
            exclusionsNotSaved = error.localizedDescription
            Log.agents.error("disconnected conversations not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    func renameProblem(_ id: String, to name: String) -> AgentHandles.RenameError? {
        directory.renameProblem(id, to: name)
    }

    func reloadNames() {
        guard let nameStore, namesProblem != nil else { return }
        adopt(nameStore.load())
        refresh()
        onChange?()
    }

    private func rememberNames() {
        let remembered = directory.remembered
        guard let nameStore, namesProblem == nil else { return }
        guard remembered != savedRemembered else {
            namesNotSaved = nil
            return
        }
        do {
            try nameStore.save(directory.chosenNames, remembered: remembered, excluded: exclusions.excluded)
            savedRemembered = remembered
            namesNotSaved = nil
        } catch {
            namesNotSaved = error.localizedDescription
            Log.agents.error("conversation names not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func adopt(_ loaded: AgentNameStore.Loaded) {
        switch loaded {
        case .names(let names, let remembered, let excluded):
            directory = AgentDirectory(chosen: names, remembered: remembered)
            built = nil
            savedRemembered = remembered
            namesProblem = nil
            exclusions.adopt(excluded)
        case .unavailable(let reason):
            namesProblem = reason
            Log.agents.error("conversation names unavailable: \(reason, privacy: .public)")
        }
    }

    static let defaultScanDeadline: Duration = .seconds(3)
    static let defaultDisconnectGrace: Duration = .seconds(5)
    private let disconnectGrace: Duration
    private let scanDeadline: Duration

    func hungUp(agents: Set<String>) async {
        for source in hosts where agents.contains(source.kind.id) { source.expect() }
        await rescan(rereadingTitles: false, agents: agents)
    }

    func refreshHostsForPress() async {
        await rescan(rereadingTitles: false, wantingHosts: hosts.contains(where: \.isEnabled))
    }

    struct HostRefresh { fileprivate let after: Int }

    func startHostRefreshForPress() -> HostRefresh? {
        let refresh = hosts.contains(where: \.isEnabled) ? HostRefresh(after: hostScanRounds.started) : nil
        Task { await refreshHostsForPress() }
        return refresh
    }

    var drainEvents: @MainActor () -> Void = {}
    var onScanned: (() -> Void)?
    var onProcesses: ((Set<Int>) -> Void)?
    private var processesShown: Set<Int> = []

    func reread(host kind: String) {
        guard let source = hosts.first(where: { $0.kind.id == kind && $0.isEnabled }) else { return }
        source.expect()
        requestScan(rereadingTitles: false, agents: [kind])
    }

    func hostsRefreshed(_ refresh: HostRefresh?) -> Bool {
        refresh.map { hostScanRounds.finished > $0.after } ?? true
    }

    func rescan(rereadingTitles: Bool = true, wantingHosts: Bool = false, agents: Set<String>? = nil) async {
        await requestScan(rereadingTitles: rereadingTitles, wantingHosts: wantingHosts, agents: agents)?.value
    }

    @discardableResult
    func requestScan(
        rereadingTitles: Bool, wantingHosts: Bool = false, agents: Set<String>? = nil, reusingProcesses: Bool = false
    ) -> Task<Void, Never>? {
        guard !stopped else { return nil }
        if wantingHosts {
            silenceHostsTurnedOff()
            hosts.forEach { $0.want() }
        }
        let reusing = reusingProcesses && !wantingHosts
        pendingScan = pendingScan.map {
            ($0.rereading || rereadingTitles, Self.joined($0.agents, agents), $0.reusingProcesses && reusing)
        } ?? (rereadingTitles, agents, reusing)
        if let scanTask { return scanTask }
        let task = Task { @MainActor [weak self] in
            while let self, !self.stopped, let round = self.pendingScan {
                self.pendingScan = nil
                let full = round.agents == nil
                if full { self.hostScanRounds.started += 1 }
                let listed = self.hostListings
                await self.scanOnce(rereadingTitles: round.rereading, reusingProcesses: round.reusingProcesses, only: round.agents)
                if full { self.hostScanRounds.finished += 1 }
                if self.hostListings != listed { self.heardHostReport(from: Self.hostsListed) }
                if full { self.heardHostReport(from: Self.scanRound) }
            }
            self?.scanTask = nil
        }
        scanTask = task
        return task
    }

    func scansSettled() async {
        while let scanTask { await scanTask.value }
    }

    private struct Outstanding {
        let task: Task<AgentScan, Never>
        let startedAt: Date
        let choice: ScanChoice
        var owed: ScanChoice?
        var result: AgentScan?
        var waiter: FirstAnswer?
    }

    private struct ScanChoice {
        var rereadingTitles: Bool
        var reusingProcesses: Bool

        func covers(_ other: ScanChoice) -> Bool {
            (rereadingTitles || !other.rereadingTitles) && (!reusingProcesses || other.reusingProcesses)
        }

        func joined(_ other: ScanChoice) -> ScanChoice {
            ScanChoice(
                rereadingTitles: rereadingTitles || other.rereadingTitles,
                reusingProcesses: reusingProcesses && other.reusingProcesses)
        }
    }

    private static func joined(_ wanted: Set<String>?, _ more: Set<String>?) -> Set<String>? {
        guard let wanted, let more else { return nil }
        return wanted.union(more)
    }

    private func agents(of sessions: Set<String>) -> Set<String> {
        Set(sessions.flatMap { session in
            [AgentSessionID.agent(of: session), filed[session].flatMap { AgentSessionID.agent(of: $0.session) }].compactMap { $0 }
        })
    }

    private func knowsProcess(_ pid: Int) -> Bool {
        !sessionsRunning(pid).isEmpty
    }

    var processAgents: Set<String> {
        Set(discoveries.map(\.kind.id)).subtracting(hosts.map(\.kind.id))
    }

    var watchingAgents: Set<String> {
        Set(discoveries.filter { !$0.watchedFolders.isEmpty }.map(\.kind.id))
    }

    private func relist(_ sessions: Set<String>) -> Bool {
        var unlisted: Set<String> = []
        var changed = false
        for (agent, natives) in Dictionary(grouping: sessions.compactMap(AgentSessionID.split), by: \.agent) {
            guard let discovery = discoveries.first(where: { $0.kind.id == agent }) else { continue }
            guard lastScan[agent] != nil else {
                unlisted.insert(agent)
                continue
            }
            for (_, native) in natives {
                guard let current = discovery.listed(native), let at = scanIndex[agent]?[native]?.first else {
                    unlisted.insert(agent)
                    continue
                }
                guard lastScan[agent]?[at] != current else { continue }
                if lastScan[agent]?[at].pid != current.pid { scannedPids = nil }
                lastScan[agent]?[at] = current
                changed = true
            }
        }
        if !unlisted.isEmpty { requestScan(rereadingTitles: false, agents: unlisted, reusingProcesses: true) }
        return changed
    }

    private func scanOnce(rereadingTitles: Bool, reusingProcesses: Bool, only: Set<String>? = nil) async {
        var results: [(String, AgentScan)] = []
        var scannedAt: [String: Date] = [:]
        for discovery in discoveries where only?.contains(discovery.kind.id) ?? true {
            let agent = discovery.kind.id
            let choice = ScanChoice(rereadingTitles: rereadingTitles, reusingProcesses: reusingProcesses)
            if let running = outstanding[agent] {
                if !running.choice.covers(choice) { outstanding[agent]?.owed = running.owed.map { $0.joined(choice) } ?? choice }
            } else {
                begin(agent: agent, choice: choice) {
                    await discovery.scan(rereadingTitles: rereadingTitles, reusingProcesses: reusingProcesses)
                }
            }
            let startedAt = outstanding[agent]?.startedAt ?? now()
            if let result = await bounded(agent: agent) {
                let owed = outstanding[agent]?.owed
                outstanding[agent] = nil
                if let owed { requestOwed(owed, agent: agent) }
                results.append((agent, result))
                scannedAt[agent] = startedAt
            } else {
                results.append((agent, .unreadable(
                    "\(discovery.kind.displayName)\u{2019}s session list is not answering, so these are the sessions last seen.")))
            }
        }
        guard !stopped else { return }
        for (agent, result) in results {
            switch result {
            case .found(let scanned, let extras):
                let source = discoveries.first { $0.kind.id == agent }
                self.scanned(agent, source?.current(scanned) ?? scanned)
                lastExtras[agent] = extras
                discoveryProblems[agent] = extras.problem
                staleAgents.remove(agent)
            case .unreadable(let why):
                discoveryProblems[agent] = why
                staleAgents.insert(agent)
            }
        }
        withLiveness {
            settleFiling()
            refresh(scannedAt: scannedAt)
        }
        applyCarriedNames()
        onScanned?()
    }

    private func begin(agent: String, choice: ScanChoice, _ scan: @escaping @MainActor () async -> AgentScan) {
        let task = Task { @MainActor in await scan() }
        outstanding[agent] = Outstanding(task: task, startedAt: now(), choice: choice)
        Task { @MainActor [weak self] in
            let result = await task.value
            guard let self, self.outstanding[agent]?.task == task else { return }
            self.outstanding[agent]?.result = result
            let answered = self.outstanding[agent]?.waiter?.resume(result) ?? false
            self.outstanding[agent]?.waiter = nil
            if !answered { self.requestOwed(self.outstanding[agent]?.owed ?? choice, agent: agent) }
        }
    }

    private func requestOwed(_ owed: ScanChoice, agent: String) {
        requestScan(rereadingTitles: owed.rereadingTitles, agents: [agent], reusingProcesses: owed.reusingProcesses)
    }

    func stop() {
        stopped = true
        endCues { _ in true }
        onStillWorking = nil
        onStillWorkingEnded = nil
        for id in Array(hostReportWaiters.keys) { resumeHostReportWaiter(id, false) }
        pending.stop()
        for authority in sendAuthorities.values.flatMap(\.values) { authority.revoke() }
        sendAuthorities = [:]
        for source in hosts { source.host.unwatch() }
        for discovery in discoveries { discovery.stop() }
        scanTask?.cancel()
        scanTask = nil
        placeTracker?.stop()
        onChange = nil
        onNotice = nil
        onForget = nil
        onResult = nil
        onAttention = nil
    }

    private func bounded(agent: String) async -> AgentScan? {
        if let result = outstanding[agent]?.result { return result }
        let deadline = scanDeadline
        let sleep = sleep
        return await withCheckedContinuation { (continuation: CheckedContinuation<AgentScan?, Never>) in
            let answer = FirstAnswer(continuation)
            outstanding[agent]?.waiter = answer
            Task {
                try? await sleep(deadline)
                answer.resume(nil)
            }
        }
    }

    private final class FirstAnswer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<AgentScan?, Never>?

        init(_ continuation: CheckedContinuation<AgentScan?, Never>) {
            self.continuation = continuation
        }

        @discardableResult
        func resume(_ result: AgentScan?) -> Bool {
            let waiting = lock.withLock {
                let pending = continuation
                continuation = nil
                return pending
            }
            waiting?.resume(returning: result)
            return waiting != nil
        }
    }

    private struct RosterInputs: Equatable {
        var entries: [AgentSession]
        var live: Set<String>
        var titles: [String: String]
        var nativeNames: [String: String?]
        var excluded: Set<String>
        var places: [String: AgentPlace]
        var unplaced: Set<String>
        var unreadSince: [String: Date]
        var rememberedRunning: Set<String>
        var hostPluginHeld: Set<String>
    }

    private var built: (inputs: RosterInputs, revision: Int, positions: [String: Int], ids: Set<String>)?
    var refreshesRowsAlone = true
    private(set) var fullRefreshes = 0
    private(set) var rosterRebuilds = 0
    private(set) var attentionPasses = 0

    private var liveness: (asked: AgentLiveness, live: AgentLiveness, retained: Set<String>)?

    private func liveSession(_ session: String) -> Bool {
        guard let liveness, liveness.asked.sessions.contains(session) else { return transport.isLive(session: session) }
        return liveness.live.sessions.contains(session)
    }

    private func liveInstance(_ instance: String) -> Bool {
        guard let liveness, liveness.asked.instances.contains(instance) else { return transport.isLive(instance: instance) }
        return liveness.live.instances.contains(instance)
    }

    private func withLiveness(_ body: () -> Void) {
        guard liveness == nil else { return body() }
        let retained = retainedSessions
        let asked = AgentLiveness(
            sessions: Set(scannedIds.values.joined()).union(filed.keys).union(retained).union(expected).union(linked.keys)
                .union(linked.values),
            instances: Set(sessionInstances.values.joined()))
        liveness = (asked, transport.liveness(sessions: asked.sessions, instances: asked.instances), retained)
        defer { liveness = nil }
        body()
    }

    private var retainedSessions: Set<String> {
        connectorStateSessions.union(installations.keys).union(registryNames.keys).union(rehelloAsked).union(nextRequested).union(running.keys).union(typedCounts.keys).union(absorbed.keys)
            .union(steersWaiting.keys).union(nextTyped.keys)
    }

    private static func rowChanges(from old: RosterInputs, to new: RosterInputs) -> [String: AgentDirectory.Row]? {
        guard old.entries.count == new.entries.count, old.nativeNames == new.nativeNames, old.excluded == new.excluded,
              old.places == new.places, old.unplaced == new.unplaced, old.rememberedRunning == new.rememberedRunning
        else { return nil }
        var rows: [String: AgentDirectory.Row] = [:]
        for index in new.entries.indices {
            let (was, now) = (old.entries[index], new.entries[index])
            guard sameNames(was, now) else { return nil }
            let id = AgentSessionID.make(agent: now.agent, native: now.id)
            let row = row(for: now, id: id, in: new)
            if row != Self.row(for: was, id: id, in: old) { rows[id] = row }
        }
        return rows
    }

    private static func sameNames(_ was: AgentSession, _ now: AgentSession) -> Bool {
        var aligned = now
        aligned.state = was.state
        aligned.title = was.title
        aligned.setup = was.setup
        aligned.host = was.host
        aligned.innerAgent = was.innerAgent
        aligned.prominence = was.prominence.subtracting(.hidden).union(now.prominence.intersection(.hidden))
        aligned.explicitName = was.explicitName
        return aligned == was
    }

    private static func sameOutside(
        _ ids: Set<String>, _ was: Set<String>, _ answered: Set<String>, live: (String) -> Bool
    ) -> Bool {
        for id in was where !ids.contains(id) && !live(id) { return false }
        var now = 0
        for id in answered where !ids.contains(id) && live(id) { now += 1 }
        return now == was.count - was.intersection(ids).count
    }

    private func nativeName(of entry: AgentSession, id: String) -> String? {
        if let reported = connectorNames[id], !Self.isGenerated(reported, entry.title) { return reported }
        return entry.explicitName ?? entry.title.explicitName
    }

    private static func row(for entry: AgentSession, id: String, in inputs: RosterInputs) -> AgentDirectory.Row {
        row(
            for: entry, live: inputs.live.contains(id), hostPluginLive: inputs.hostPluginHeld.contains(id), title: inputs.titles[id],
            unreadSince: inputs.unreadSince[id])
    }

    private static func row(
        for entry: AgentSession, live: Bool, hostPluginLive: Bool, title: String?, unreadSince: Date?
    ) -> AgentDirectory.Row {
        AgentDirectory.Row(
            state: entry.state, connectorLive: live, title: title, setup: entry.setup,
            placeUnreadSince: unreadSince, host: entry.host, innerAgent: entry.innerAgent, prominence: entry.prominence,
            hostPluginLive: hostPluginLive)
    }

    func refresh(namesReportedFor: Set<String> = [], scannedAt: [String: Date] = [:]) {
        withLiveness { rebuild(namesReportedFor: namesReportedFor, scannedAt: scannedAt) }
    }

    private func refresh(rows ids: Set<String>, namesReportedFor: Set<String> = []) {
        withLiveness {
            guard refreshesRowsAlone, !ids.isEmpty, refreshedAlone(ids) else {
                return rebuild(namesReportedFor: namesReportedFor, scannedAt: [:])
            }
        }
    }

    private func refreshedAlone(_ ids: Set<String>) -> Bool {
        guard let planned = rowsAlone(ids) else { return false }
        let before = directory.revision
        let problemsBefore = shownProblems
        var changed: [String: AgentDirectory.Row] = [:]
        for plan in planned {
            built?.inputs.entries[plan.index] = plan.entry
            built?.inputs.titles[plan.id] = plan.title
            if plan.live { built?.inputs.live.insert(plan.id) } else { built?.inputs.live.remove(plan.id) }
            if plan.hostPluginLive { built?.inputs.hostPluginHeld.insert(plan.id) } else { built?.inputs.hostPluginHeld.remove(plan.id) }
            if placeTracker != nil { built?.inputs.unreadSince[plan.id] = plan.unreadSince }
            if plan.row != plan.was { changed[plan.id] = plan.row }
        }
        if !changed.isEmpty { directory.patch(changed) }
        built?.revision = directory.revision
        pruneHostFollows(listed: nil)
        placeTracker?.notice(ids.compactMap { id in directory.conversation(id: id).flatMap(placeQuery) })
        sendLabels(for: ids)
        let stale = now().addingTimeInterval(-Self.runningGrace)
        running = running.filter { directory.listed(id: $0.key)?.state != .idle || $0.value > stale }
        releaseHeld()
        reconcileAttention(changed: ids)
        shownProblems = discoveryProblems
        if directory.revision != before || discoveryProblems != problemsBefore { onChange?() }
        return true
    }

    private struct RowPlan {
        let id: String
        let index: Int
        let entry: AgentSession
        let title: String?
        let live: Bool
        let hostPluginLive: Bool
        let unreadSince: Date?
        let row: AgentDirectory.Row
        let was: AgentDirectory.Row
    }

    private func rowsAlone(_ ids: Set<String>) -> [RowPlan]? {
        guard let built, built.revision == directory.revision, namesNotSaved == nil, let liveness else { return nil }
        let hidden = Set(inHosts.keys).union(filed.values.map(\.session))
        let hosting = Set(inHosts.values)
        let answered = liveness.live.sessions
        let ending = liveness.retained.contains { session in
            !answered.contains(session) && directory.conversation(id: session) == nil
                && !(AgentSessionID.agent(of: session).map { scannedIds[$0]?.contains(session) == true } ?? false)
        }
        guard !ending, built.ids.isSubset(of: liveness.asked.sessions) else { return nil }
        let liveNow = { (id: String) in built.ids.contains(id) && answered.contains(id) && !built.inputs.excluded.contains(id) }
        let pluginNow = { (id: String) in
            !built.inputs.excluded.contains(id) && self.plugin(of: id).map(liveness.live.instances.contains) == true
        }
        guard Self.sameOutside(ids, built.inputs.live, answered, live: liveNow),
              built.ids.allSatisfy({ ids.contains($0) || pluginNow($0) == built.inputs.hostPluginHeld.contains($0) })
        else { return nil }
        var planned: [RowPlan] = []
        for id in ids {
            guard let (agent, native) = AgentSessionID.split(id), discoveries.contains(where: { $0.kind.id == agent }),
                  !hidden.contains(id), !hosting.contains(id), let index = built.positions[id],
                  let entry = Self.newestOfEach(scannedEntries(agent, native)).first
            else { return nil }
            let was = built.inputs.entries[index]
            guard Self.sameNames(was, entry), exclusions.excludes(id) == built.inputs.excluded.contains(id),
                  registryNames[id] == .some(entry.explicitName)
            else { return nil }
            let name = nativeName(of: entry, id: id)
            guard built.inputs.nativeNames[id] == .some(name) else { return nil }
            var unreadSince = built.inputs.unreadSince[id]
            if let tracker = placeTracker {
                let hostListed = lastExtras.values.contains { $0.listed.contains(id) }
                let unplaced = !hostListed && tracker.places[id] == nil && !tracker.unchecked([id]).isEmpty
                guard unplaced == built.inputs.unplaced.contains(id) else { return nil }
                unreadSince = tracker.failingSince[id]
            }
            let title = name ?? entry.title.generatedTitle
            let live = liveNow(id)
            let hostPluginLive = pluginNow(id)
            planned.append(RowPlan(
                id: id, index: index, entry: entry, title: title, live: live, hostPluginLive: hostPluginLive, unreadSince: unreadSince,
                row: Self.row(for: entry, live: live, hostPluginLive: hostPluginLive, title: title, unreadSince: unreadSince),
                was: Self.row(for: was, id: id, in: built.inputs)))
        }
        return planned
    }


    private func retitle(_ native: String, as title: AgentTitle, agent: String) {
        guard let positions = scanIndex[agent]?[native], !positions.isEmpty else {
            requestScan(rereadingTitles: false, agents: [agent], reusingProcesses: true)
            return
        }
        guard positions.contains(where: { lastScan[agent]?[$0].title != title }) else { return }
        for index in positions { lastScan[agent]?[index].title = title }
        refresh(rows: [AgentSessionID.make(agent: agent, native: native)])
    }

    private func listedFromMemory(_ sessions: Set<String>) -> Set<String> {
        var found: Set<String> = []
        for (agent, natives) in Dictionary(grouping: sessions.filter { filed[$0] == nil }.compactMap(AgentSessionID.split), by: \.agent) {
            guard let discovery = discoveries.first(where: { $0.kind.id == agent }) else { continue }
            for (_, native) in natives where scanIndex[agent]?[native] != nil && discovery.listed(native) != nil {
                found.insert(AgentSessionID.make(agent: agent, native: native))
            }
        }
        return found
    }

    private func owns(_ pid: Int, _ session: String) -> Bool {
        guard let (agent, native) = AgentSessionID.split(session) else { return knowsProcess(pid) }
        let running = sessionsRunning(pid)
        return !running.isEmpty && !running.contains { AgentSessionID.agent(of: $0) == agent && AgentSessionID.native($0) != native }
    }

    private func rebuild(namesReportedFor: Set<String>, scannedAt: [String: Date]) {
        fullRefreshes += 1
        let before = directory.revision
        let problemsBefore = shownProblems
        var entries: [AgentSession] = []
        var shown: [String: String] = [:]
        var nativeNames: [String: String?] = [:]
        let hidden = Set(inHosts.keys).union(filed.values.map(\.session))
        let inner = Dictionary(
            (lastScan.values.joined()).compactMap { entry -> (String, AgentSession)? in
                inHosts[AgentSessionID.make(agent: entry.agent, native: entry.id)].map { ($0, entry) }
            }, uniquingKeysWith: { first, _ in first })
        for discovery in discoveries {
            let found = Self.newestOfEach(lastScan[discovery.kind.id] ?? []).compactMap { entry -> AgentSession? in
                let id = AgentSessionID.make(agent: entry.agent, native: entry.id)
                guard !hidden.contains(id) else { return nil }
                guard let process = inner[id] else { return entry }
                var hosted = entry
                hosted.innerAgent = process.agent
                hosted.setup = process.setup
                hosted.state = process.state
                return hosted
            }
            for entry in found {
                let id = AgentSessionID.make(agent: entry.agent, native: entry.id)
                if !namesReportedFor.contains(id), let previous = registryNames[id], previous != entry.explicitName,
                   (connectorNamesAt[id] ?? .distantPast) <= (scannedAt[entry.agent] ?? .distantFuture) {
                    connectorNames[id] = nil
                }
                registryNames[id] = .some(entry.explicitName)
                let native = nativeName(of: entry, id: id)
                nativeNames[id] = .some(native)
                shown[id] = native ?? entry.title.generatedTitle
            }
            entries += found
        }
        let excluded = Set(entries.map { AgentSessionID.make(agent: $0.agent, native: $0.id) }.filter(exclusions.excludes))
        let entryIds = Set(entries.map { AgentSessionID.make(agent: $0.agent, native: $0.id) })
        let live = entryIds.subtracting(excluded).filter(liveSession)
        let hostListed = lastExtras.values.reduce(into: Set<String>()) { $0.formUnion($1.listed) }
        let verdicts = directory.remembered.filter { !entryIds.contains($0.key) }.mapValues { (saved: $0, running: stillRunning($0)) }
        let inputs = RosterInputs(
            entries: entries, live: live, titles: shown, nativeNames: nativeNames, excluded: excluded, places: effectivePlaces,
            unplaced: placeTracker.map { tracker in
                tracker.unchecked(entries.map { AgentSessionID.make(agent: $0.agent, native: $0.id) })
                    .subtracting(tracker.places.keys).subtracting(hostListed)
            } ?? [], unreadSince: placeTracker?.failingSince ?? [:],
            rememberedRunning: Set(verdicts.filter(\.value.running).keys), hostPluginHeld: pluginHeld(entryIds.subtracting(excluded)))
        if built?.inputs != inputs || built?.revision != directory.revision {
            if let built, built.revision == directory.revision, let rows = Self.rowChanges(from: built.inputs, to: inputs) {
                directory.patch(rows)
            } else {
                rosterRebuilds += 1
                let running = Dictionary(verdicts.values.map { ($0.saved, $0.running) }, uniquingKeysWith: { first, _ in first })
                directory.update(
                    entries: inputs.entries, live: inputs.live, titles: inputs.titles, nativeNames: inputs.nativeNames,
                    running: { [weak self] saved in running[saved] ?? self?.stillRunning(saved) ?? false },
                    excluded: inputs.excluded, places: inputs.places, unplaced: inputs.unplaced, unreadSince: inputs.unreadSince,
                    hostPluginHeld: inputs.hostPluginHeld)
            }
            let positions = Dictionary(
                inputs.entries.enumerated().map { (AgentSessionID.make(agent: $0.element.agent, native: $0.element.id), $0.offset) },
                uniquingKeysWith: { first, _ in first })
            built = (inputs, directory.revision, positions, Set(positions.keys))
        }
        let reported = namesNotSaved
        rememberNames()
        let present = Set(directory.conversations.map(\.id))
        lastUsed = lastUsed.filter { present.contains($0.key) }
        let listed = Set((directory.conversations + directory.disconnected).map(\.id))
        pruneHostFollows(listed: listed)
        placeTracker?.notice()
        let keeping = listed.union(scannedIds.values.joined()).union(liveness?.live.sessions ?? [])
        let ended = (liveness?.retained ?? retainedSessions).subtracting(keeping)
        let excluding = exclusions.isKnown ? exclusions.excluded : nil
        if !ended.isEmpty || excluding != excludedWhenForgotten {
            forgetConnectorState(keepingEnvironments: { !ended.contains($0) }) { !ended.contains($0) && !(excluding?.contains($0) ?? true) }
            excludedWhenForgotten = excluding
        }
        if !ended.isEmpty { forget(ended) }
        sendLabels()
        let idle = Set(directory.conversations.filter { $0.state == .idle }.map(\.id))
        let stale = now().addingTimeInterval(-Self.runningGrace)
        running = running.filter { !idle.contains($0.key) || $0.value > stale }
        releaseHeld()
        reconcileAttention()
        shownProblems = discoveryProblems
        let processes = Set((directory.conversations + directory.disconnected).compactMap(\.pid))
            .union(discoveries.flatMap(\.watchedProcesses))
            .union(directory.remembered.filter { !listed.contains($0.key) }.compactMap(\.value.pid))
        if processes != processesShown {
            processesShown = processes
            onProcesses?(processes)
        }
        let extrasChanged = lastExtras != shownExtras
        shownExtras = lastExtras
        if directory.revision != before || namesNotSaved != reported || discoveryProblems != problemsBefore || extrasChanged { onChange?() }
    }

    private func host(of conversation: AgentConversation) -> (HostDiscovery, AgentHostLocation)? {
        guard let location = conversation.host, let source = hosts.first(where: { $0.kind.id == location.host }), source.isEnabled
        else { return nil }
        return (source, location)
    }

    private func deliveringHost(of conversation: AgentConversation) -> (HostDiscovery, AgentHostLocation)? {
        guard let (source, location) = host(of: conversation), source.host.deliveryRoute(at: location) == .host else { return nil }
        return (source, location)
    }

    static let defaultHostDeadline: Duration = .seconds(2)

    private func within<T: Sendable>(_ deadline: Duration, otherwise late: T, _ call: @escaping @MainActor () async -> T) async -> T {
        await Self.within(deadline, otherwise: late, sleep: sleep, call)
    }

    private static func within<T: Sendable>(
        _ deadline: Duration, otherwise late: T, sleep: @escaping @Sendable (Duration) async throws -> Void, _ call: @escaping @MainActor () async -> T
    ) async -> T {
        let answer = Once<T>()
        let timer = Task {
            try? await sleep(deadline)
            answer.giveUp(late)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
                answer.wait(continuation)
                answer.start(Task { @MainActor in answer.resume(await call()) })
            }
        } onCancel: {
            answer.giveUp(late)
        }
    }

    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Never>?
        private var early: T?
        private var done = false
        private var work: Task<Void, Never>?

        func wait(_ continuation: CheckedContinuation<T, Never>) {
            let answered = lock.withLock {
                if early == nil { self.continuation = continuation }
                return early
            }
            if let answered { continuation.resume(returning: answered) }
        }

        func start(_ task: Task<Void, Never>) {
            if lock.withLock({ work = task; return done }) { task.cancel() }
        }

        @discardableResult
        func resume(_ value: T) -> Bool {
            let (won, waiting): (Bool, CheckedContinuation<T, Never>?) = lock.withLock {
                guard !done else { return (false, nil) }
                done = true
                defer { continuation = nil }
                if continuation == nil { early = value }
                return (true, continuation)
            }
            waiting?.resume(returning: value)
            return won
        }

        func giveUp(_ late: T) {
            guard resume(late) else { return }
            lock.withLock { work }?.cancel()
        }
    }

    private func reconcileAttention(changed: Set<String>? = nil) {
        attentionPasses += 1
        let tracked = Set(attention.keys).union(awaitingResult.keys)
        for session in Set(attention.keys).union(goneSince.keys).union(awaitedHandles.keys) where awaitingResult[session] == nil {
            goneSince[session] = nil
            report(attention: nil, for: session)
            awaitedHandles[session] = nil
        }
        for session in Array(awaitingResult.keys) {
            let conversation = directory.listed(id: session)
            if let conversation { awaitedHandles[session] = conversation.handle }
            let wanted: AgentAttention?
            if let conversation, conversation.connectorLive {
                goneSince[session] = nil
                wanted = switch conversation.state {
                case .waitingApproval: .approval
                case .waitingQuestion: .question
                case .userDialog: waitingPrompts[session].map { .waiting($0) }
                default: nil
                }
            } else {
                let since = goneSince[session] ?? startGrace(for: session)
                let grace = Double(disconnectGrace.components.seconds) + Double(disconnectGrace.components.attoseconds) / 1e18
                if now().timeIntervalSince(since) >= grace {
                    wanted = .disconnected
                } else {
                    wanted = conversation == nil ? nil : attention[session]
                }
            }
            report(attention: wanted, for: session)
            if conversation == nil, wanted == .disconnected {
                stopAwaiting(session)
                attention[session] = nil
                goneSince[session] = nil
                awaitedHandles[session] = nil
            }
        }
        clearReturned(except: tracked, changed: changed)
    }

    private func clearReturned(except tracked: Set<String>, changed: Set<String>?) {
        guard let changed else {
            let live = Set(directory.conversations.filter(\.connectorLive).map(\.id))
            for session in live.subtracting(liveSessions).subtracting(tracked) {
                onAttention?(session, handle(of: session) ?? "", nil, false)
            }
            liveSessions = live
            waitingPrompts = waitingPrompts.filter { live.contains($0.key) || liveSession($0.key) }
            return
        }
        for session in changed {
            guard directory.listed(id: session)?.connectorLive == true else {
                liveSessions.remove(session)
                if waitingPrompts[session] != nil, !liveSession(session) { waitingPrompts[session] = nil }
                continue
            }
            if liveSessions.insert(session).inserted, !tracked.contains(session) {
                onAttention?(session, handle(of: session) ?? "", nil, false)
            }
        }
    }

    private func forget(_ ended: Set<String>) {
        visibleByHost = visibleByHost.compactMapValues { ids in
            let kept = ids.subtracting(ended)
            return kept.isEmpty ? nil : kept
        }
        installations = installations.filter { !ended.contains($0.key) }
        nextRequested.subtract(ended)
        registryNames = registryNames.filter { !ended.contains($0.key) }
        rehelloAsked.subtract(ended)
        running = running.filter { !ended.contains($0.key) }
        typedCounts = typedCounts.filter { !ended.contains($0.key) }
        absorbed = absorbed.filter { !ended.contains($0.key) }
        steersWaiting = steersWaiting.filter { !ended.contains($0.key) }
        nextTyped = nextTyped.filter { !ended.contains($0.key) }
        for session in ended { transport.forget(session: session) }
    }

    private func forgetConnectorState(keepingEnvironments keptEnvironment: ((String) -> Bool)? = nil, keeping kept: (String) -> Bool) {
        lastEndedTurn = lastEndedTurn.filter { kept($0.key) }
        sessionInstances = sessionInstances.filter { kept($0.key) }
        connectors = connectors.filter { kept($0.value.session) }
        environments = environments.filter { keptEnvironment?($0.key) ?? kept($0.key) }
        prompts = prompts.filter { kept($0.key) }
        connectorNames = connectorNames.filter { kept($0.key) }
        connectorNamesAt = connectorNamesAt.filter { kept($0.key) }
        labels = labels.filter { kept($0.key) }
        turns = turns.filter { kept($0.key) }
        forgetSteered { !kept($0.conversation) }
        leftInBox = leftInBox.filter { kept($0.key) }
    }

    var connectorStateSessions: Set<String> {
        Set(sessionInstances.keys).union(connectors.values.map(\.session)).union(environments.keys).union(prompts.keys)
            .union(connectorNames.keys).union(connectorNamesAt.keys).union(labels.keys).union(lastEndedTurn.keys).union(turns.keys)
            .union(steered.map(\.conversation)).union(leftInBox.keys)
    }

    private func startGrace(for session: String) -> Date {
        let started = now()
        goneSince[session] = started
        let grace = disconnectGrace
        Task { [weak self] in
            try? await Task.sleep(for: grace)
            self?.refresh()
        }
        return started
    }

    private func report(attention wanted: AgentAttention?, for session: String) {
        guard attention[session] != wanted else { return }
        attention[session] = wanted
        onAttention?(session, handle(of: session) ?? awaitedHandles[session] ?? "", wanted, requested.contains(session))
    }

    static let footerNameLimit = 20

    var connectorEnrolled: (_ agent: String) -> Bool = { _ in false }

    private func notRunning(_ id: String?) -> AgentReceipt.NotSentReason {
        guard let kind = id.flatMap({ kind(of: $0) }), connectorEnrolled(kind.id) else { return .connectorNotRunning() }
        return .connectorNotRunning(fix: Self.reconnectStep(kind))
    }

    static func reconnectStep(_ kind: AgentKind) -> String? {
        if let reload = kind.reloadCommand { return "Run \(reload) in it, then try again." }
        if let resume = kind.resumeCommand { return "Quit it and reopen it with \(resume), then try again." }
        return nil
    }

    static func updateStep(_ kind: AgentKind) -> String {
        kind.reloadCommand ?? kind.resumeCommand.map { "restart with \($0)" } ?? "restart"
    }

    static func footerLabel(_ handle: String, reload: String?) -> String {
        guard let reload else { return "\u{201C}\(handle)\u{201D}" }
        let name = handle.count > footerNameLimit
            ? String(handle.prefix(footerNameLimit)).trimmingCharacters(in: .whitespaces) + "\u{2026}" : handle
        return "\u{201C}\(name)\u{201D} \u{00B7} Update: \(reload)"
    }

    private func sendLabels(for ids: Set<String>? = nil) {
        let conversations = ids.map { ids in ids.compactMap { directory.listed(id: $0) }.sorted { $0.handle < $1.handle } }
            ?? directory.conversations
        for conversation in conversations where conversation.connectorLive {
            let holder = holder(of: conversation.id)
            guard let holder, connectors[holder]?.features.contains(AgentBridgeFeature.label.rawValue) == true else { continue }
            let reload = runsOlderConnector(conversation, holder: holder) ? kind(of: conversation.id).map(Self.updateStep) : nil
            let label = Self.footerLabel(conversation.handle, reload: reload)
            guard labels[conversation.id] != label else { continue }
            labels[conversation.id] = label
            send(.status(id: makeId(), expectedSession: conversation.id, text: label), to: conversation.id, via: holder)
        }
    }

    func deliver(
        _ text: String, to id: String, request: String? = nil, images: [String] = [], inFront: Bool = false, released: Bool = false,
        since: Int? = nil
    ) async -> AgentReceipt {
        let receipt = await handOff(text, to: id, request: request, images: images, inFront: inFront, released: released, since: since)
        noteDictated(receipt, to: id)
        return receipt
    }

    private func notice(_ receipt: AgentReceipt, request: String, in conversation: String) {
        noteDictated(receipt, to: conversation)
        onNotice?(receipt, request, conversation)
    }

    private func noteDictated(_ receipt: AgentReceipt, to id: String) {
        guard Self.accepted(receipt), directory.listed(id: id) != nil else { return }
        recency.dictated(to: id, at: now())
        recencyStore?.save(recency)
    }

    private static func accepted(_ receipt: AgentReceipt) -> Bool {
        switch receipt {
        case .sent, .sentWithDraft, .queued: true
        case .kept, .notSent, .uncertain, .waiting: false
        }
    }

    static let messageLimit = 256 * 1024

    static func messageBytes(_ text: String) -> Int {
        (try? JSONEncoder().encode(text).count) ?? text.utf8.count
    }

    private func handOff(
        _ text: String, to id: String, request: String?, images: [String], inFront: Bool, released: Bool, since: Int?
    ) async -> AgentReceipt {
        let bytes = Self.messageBytes(text)
        if bytes > Self.messageLimit {
            if released, let request { outbox.finish(request) }
            return .notSent(handle(of: id), reason: .tooLarge(bytes: bytes))
        }
        if let source = startingHost(id) { return await start(text, through: source, request: request ?? makeId(), inFront: inFront) }
        let since = since ?? disconnections(of: id)
        let stillDelivering: @MainActor () -> Bool = { [weak self] in self?.holds(id, since: since) ?? false }
        let conversation = directory.listed(id: id)
        if released, let request, stillDelivering(), conversation.flatMap(deliveringHost(of:)) == nil { outbox.finish(request) }
        if !stillDelivering() {
            if released, let request { outbox.finish(request) }
            return .notSent(handle(of: id) ?? disconnected.first { $0.id == id }?.handle, reason: .disconnected)
        }
        guard let conversation else { return .notSent(nil, reason: .conversationEnded) }
        lastUsed[id] = now()
        let handle = conversation.handle
        if released, deliveringHost(of: conversation) == nil {
            return .notSent(handle, reason: .hostTakesNoMessages(hubQueue(for: id)?.kind.displayName ?? conversation.agent))
        }
        if let (source, location) = deliveringHost(of: conversation) {
            let request = request ?? makeId()
            let queuing = hubQueue(for: id) != nil
            let message = AgentOutbox.Message(id: request, conversation: id, text: text, images: images, since: since)
            if queuing, !released {
                switch outbox.send(message, state: state(of: id), canSteer: true, keeping: true) {
                case .queue(let reason):
                    return .queued(handle, waitingOn: reason)
                case .needsReview(let reason): return .kept(handle, reason: Self.kept(reason))
                case .disconnected: return .notSent(handle, reason: .hostTakesNoMessages(source.kind.displayName))
                case .handOff, .enterPromptBox: break
                }
            }
            remember(asked: text, for: request, in: id)
            let follows = conversation.connectorLive && features(of: id).contains(AgentBridgeFeature.promptDigest.rawValue) || source.host.reportsTurns(at: location)
            if follows {
                delivering[request] = id
                hostFollows[id, default: []].append(HostFollow(prompt: AgentPromptDigest.of(text), request: request, expires: nil, sentAt: now()))
                if hostFollows[id, default: []].count > Self.hostFollowLimit { hostFollows[id]?.removeFirst() }
            }
            let joins = pluginHolds(id) && pluginFeatures(of: id).contains(AgentBridgeFeature.merge.rawValue)
            let draft = showsDraft(id)
            Log.agents.info(
                "sending to \(handle, privacy: .private) through \(source.kind.displayName, privacy: .public): \(draft ? "text in its box, in front \(inFront)" : "its box empty", privacy: .public), images \(images.count), \(self.pluginState(id), privacy: .public)")
            if inFront, images.isEmpty, showsDraft(id), joins {
                startTrace(request, in: id)
                let joined = await joinDraft(text, in: id)
                let waitEnds = now().addingTimeInterval(Self.hostTurnWait)
                switch joined {
                case .sent:
                    if queuing { outbox.finish(request) }
                    trace(request) {
                        $0.withDraft = true
                        $0.confirmed = now()
                    }
                    settleHostDelivery(request, in: id, expires: waitEnds)
                    if follows, running[id] != nil, let turn = turns[id] { followRunning(turn, of: id, for: request) }
                    return .sentWithDraft(handle)
                case .kept(let reason):
                    if queuing { outbox.finish(request) }
                    stopFollowingHosted(request, in: id)
                    return .kept(handle, reason: reason)
                case .unknown:
                    if queuing { outbox.finish(request) }
                    if follows { uncertainHosted[request] = (handle, id, true) }
                    settleHostDelivery(request, in: id, expires: waitEnds)
                    return .uncertain(handle)
                case .withdrawn(let reason):
                    if queuing { outbox.finish(request) }
                    stopFollowingHosted(request, in: id)
                    return .notSent(handle, reason: reason)
                case .empty:
                    break
                }
            }
            if !stillDelivering() {
                if queuing { outbox.finish(request) }
                stopFollowingHosted(request, in: id)
                return .notSent(handle, reason: .disconnected)
            }
            if source.host.reportsDeliveredTurns, let index = hostFollows[id]?.firstIndex(where: { $0.request == request }) {
                hostFollows[id]?[index].named = true
            }
            let receiptDeadline = ContinuousClock.now + receiptTimeout
            let authority = AgentSendAuthority(deadline: receiptDeadline)
            sendAuthorities[id, default: [:]][ObjectIdentifier(authority)] = authority
            let sending = Task { @MainActor [weak self] in
                defer { self?.dropSendAuthority(authority, of: id) }
                return await AgentSendAuthority.$current.withValue(authority) {
                    await source.host.deliver(
                        text, images: images, request: request, to: location, stillWanted: { authority.isLive && stillDelivering() })
                }
            }
            let timely = await withTaskCancellationHandler {
                await within(receiptTimeout, otherwise: AgentHostDelivery?.none) { await sending.value }
            } onCancel: {
                authority.revoke()
                sending.cancel()
            }
            let answer = timely ?? .uncertain
            if timely == nil {
                let cancelled = Task.isCancelled
                Task { [weak self] in
                    guard await sending.value == .withdrawn, let self, !self.stopped else { return }
                    self.stopFollowingHosted(request, in: id)
                    guard !cancelled else { return }
                    self.notice(.notSent(handle, reason: stillDelivering() ? .expired : .disconnected), request: request, in: id)
                }
            }
            let arrived = matched.remove(request) != nil
            let waitEnds = now().addingTimeInterval(Self.hostTurnWait)
            var gaveUp = false
            if queuing {
                if answer == .queued, stillDelivering() {
                    let turnRunning = state(of: id) == .working
                    let held = outbox.retry(request, at: now(), turnRunning: turnRunning)
                    let left = heldLimit - .seconds(now().timeIntervalSince(held.since))
                    if held.marked {
                        Task { [weak self] in
                            guard let self, !self.stopped else { return }
                            self.releaseHeld()
                        }
                    } else if !turnRunning, left <= .zero {
                        gaveUp = true
                        outbox.finish(request)
                        releaseHeld()
                    } else if !turnRunning {
                        releaseAgain(id, after: left)
                    }
                } else {
                    outbox.finish(request)
                    releaseHeld()
                }
            }
            switch answer {
            case .accepted:
                guard stillDelivering() else {
                    stopFollowingHosted(request, in: id)
                    return .sent(handle)
                }
                settleHostDelivery(request, in: id, expires: waitEnds)
                if follows, !source.host.reportsDeliveredTurns, running[id] != nil, let turn = turns[id] { followRunning(turn, of: id, for: request) }
                return .sent(handle)
            case .queued where queuing:
                stopFollowingHosted(request, in: id)
                if !stillDelivering() { return .notSent(handle, reason: .disconnected) }
                if gaveUp { return .notSent(handle, reason: .expired) }
                return .queued(handle, waitingOn: .working)
            case .queued:
                settleHostDelivery(request, in: id, expires: nil)
                let waiting = (directory.conversations.first { $0.id == id }?.state ?? .working).named(by: waitingPrompts[id])
                if case .queue(let reason) = AgentDeliveryPolicy.decide(AgentDeliveryContext(state: waiting)) { return .queued(handle, waitingOn: reason) }
                return .queued(handle)
            case .uncertain where arrived:
                settleHostDelivery(request, in: id, expires: waitEnds)
                return .sent(handle)
            case .uncertain:
                guard stillDelivering() else {
                    stopFollowingHosted(request, in: id)
                    return .uncertain(handle)
                }
                if follows { uncertainHosted[request] = (handle, id, false) }
                settleHostDelivery(request, in: id, expires: waitEnds)
                confirmLater(request, handle: handle, in: id, through: source, at: location, following: follows, since: since)
                return .uncertain(handle)
            case .refused where answer == .withdrawn:
                stopFollowingHosted(request, in: id)
                return .notSent(handle, reason: stillDelivering() ? .expired : .disconnected)
            case .refused(let why):
                stopFollowingHosted(request, in: id)
                return .notSent(handle, reason: stillDelivering() ? .hostRefused(why) : .disconnected)
            case .unsupported:
                stopFollowingHosted(request, in: id)
                return .notSent(handle, reason: .hostTakesNoMessages(source.kind.displayName))
            }
        }
        let message = AgentOutbox.Message(id: request ?? makeId(), conversation: id, text: text, images: images, since: since)
        let merge = inFront && joinsDrafts(id)
        switch outbox.send(
            message, state: state(of: id), canEnterPromptBox: inFront && takesPromptBox(id, images: images), canSteer: steers(id)
        ) {
        case .handOff:
            return await withCheckedContinuation { continuation in
                waiters[message.id] = continuation
                handOff(message, handle: handle, merge: merge)
            }
        case .enterPromptBox:
            return await withCheckedContinuation { continuation in
                waiters[message.id] = continuation
                handOff(message, handle: handle, box: true, merge: merge)
            }
        case .queue(let reason):
            return .queued(handle, waitingOn: reason)
        case .needsReview(let reason):
            return .kept(handle, reason: Self.kept(reason))
        case .disconnected:
            return .notSent(handle, reason: notRunning(id))
        }
    }

    private func discardRenameOnGap(_ hello: AgentEvent.Hello) {
        guard case .connector(let holder) = queuedRenames[hello.session]?.target else { return }
        if hello.resumesAfterGap || hello.instance != holder.instance || (hello.connection ?? "") != holder.connection {
            queuedRenames[hello.session] = nil
        }
    }

    func prepare(for hello: AgentEvent.Hello) {
        discardRenameOnGap(hello)
        guard !exclusions.excludes(hello.session) else { return }
        if hello.resumesAfterGap { outbox.noteConnectionGap(conversation: hello.session) }
        running[hello.session] = hello.knownIdle ? nil : now()
        turns[hello.session] = hello.reportsTurn && !hello.knownIdle ? hello.turn.flatMap { $0.isEmpty ? nil : $0 } : nil
    }

    func retire(installation: String) {
        let retiring = Set(installations.filter { $0.value == installation }.keys)
        guard !retiring.isEmpty else { return }
        let kept = { (session: String) in !retiring.contains(session) }
        endCues { !kept($0) }
        awaitingResult = awaitingResult.filter { kept($0.key) }
        awaitedRequests = awaitedRequests.filter { kept($0.key) }
        nextTyped = nextTyped.filter { kept($0.key) }
        steersWaiting = steersWaiting.filter { kept($0.key) }
        absorbed = absorbed.filter { kept($0.key) }
        requested = requested.filter(kept)
        nextRequested = nextRequested.filter(kept)
        waitingPrompts = waitingPrompts.filter { kept($0.key) }
        visibleByHost = visibleByHost.mapValues { $0.filter(kept) }
        forgetConnectorState(keeping: kept)
        installations = installations.filter { kept($0.key) }
        for session in retiring.sorted() { onSilence?(session) }
        for (agent, sessions) in Dictionary(grouping: retiring, by: { AgentSessionID.agent(of: $0) ?? "" }) {
            discoveries.first { $0.kind.id == agent }?.retire(sessions: Set(sessions.map(AgentSessionID.native)))
        }
        requestScan(rereadingTitles: false, agents: Set(retiring.compactMap(AgentSessionID.agent(of:))))
    }

    private struct Named {
        var sessions: Set<String> = []
        var newProcess = false
    }

    func handle(_ events: [AgentEvent]) {
        guard !stopped else { return }
        var named = Named()
        for event in events {
            if !named.sessions.isEmpty, Self.readsRoster(event) {
                settle(named)
                named = Named()
            }
            guard let reported = apply(event, reconciling: named.sessions.isEmpty) else { continue }
            named.sessions.formUnion(reported.sessions)
            named.newProcess = named.newProcess || reported.newProcess
        }
        if !named.sessions.isEmpty { settle(named) }
    }

    func handle(_ event: AgentEvent) {
        if let named = apply(event, reconciling: true) { settle(named) }
    }

    private static func readsRoster(_ event: AgentEvent) -> Bool {
        switch event {
        case .hello, .title, .shown, .waiting: false
        case .ack, .submitted, .checked, .refused, .undelivered, .focused, .fronted, .renamed, .typed, .turnStarted, .turnInput, .absorbed, .turnComplete, .notify: true
        }
    }

    private func settle(_ named: Named) {
        let unlisted = named.newProcess ? named.sessions : named.sessions.subtracting(listedFromMemory(named.sessions))
        _ = relist(named.sessions.subtracting(unlisted))
        if unlisted.isEmpty {
            refresh(rows: named.sessions, namesReportedFor: named.sessions)
        } else {
            refresh(namesReportedFor: named.sessions)
        }
        if !unlisted.isEmpty {
            requestScan(rereadingTitles: true, agents: agents(of: unlisted), reusingProcesses: !named.newProcess)
        }
    }

    private func apply(_ event: AgentEvent, reconciling: Bool) -> Named? {
        guard !stopped, let event = local(event) else { return nil }
        var named: Named?
        let passes = attentionPasses
        defer {
            switch event {
            case .shown, .hello:
                if case .hello(let hello) = event, !hosts.contains(where: { $0.kind.id == hello.agent }) { break }
                if let session = event.session, let agent = AgentSessionID.agent(of: session),
                   hosts.contains(where: { $0.kind.id == agent }), let instance = Self.instance(of: session) {
                    heardHostReport(from: Self.slot(agent, instance))
                    if !instance.isEmpty { heardHostReport(from: Self.slot(agent, "")) }
                }
            default: break
            }
        }
        if case .turnComplete(let session, _, _, _, let turn?) = event, lastEndedTurn[session] == turn {
            Log.agents.info("ignored a second end of one turn in \(self.handle(of: session) ?? "a conversation", privacy: .private)")
            return nil
        }
        if let session = event.session, let agent = AgentSessionID.agent(of: session) {
            discoveries.first { $0.kind.id == agent }?.observe(event.renamingSession(AgentSessionID.native))
            if let inner = filed[session]?.session, let (innerAgent, innerNative) = AgentSessionID.split(inner) {
                discoveries.first { $0.kind.id == innerAgent }?.observe(event.renamingSession { _ in innerNative })
            }
        }
        if let session = event.session, exclusions.excludes(session) {
            if case .hello(let hello) = event { installations[session] = hello.installation }
            return nil
        }
        if pending.handle(event) {
            if reconciling, attentionPasses == passes { reconcileAttention(changed: []) }
            return nil
        }
        switch event {
        case .hello(let hello):
            for (request, entry) in requests where entry.message.conversation == hello.session {
                trace(request) { $0.reconnects += 1 }
            }
            disconnectedShownByHost = disconnectedShownByHost.filter { $0.value.reporter != hello.session }
            resume(hello)
            register(hello)
            installations[hello.session] = hello.installation
            environments[hello.session] = hello.environment
            prompts[hello.session] = hello.prompts
            waitingPrompts[hello.session] = hello.waiting
            labels[hello.session] = hello.label
            if let title = hello.title {
                connectorNames[hello.session] = .some(title.isEmpty ? nil : title)
            } else {
                connectorNames[hello.session] = nil
            }
            connectorNamesAt[hello.session] = now()
            expectListing(hello)
            named = Named(sessions: [hello.session], newProcess: processAgents.contains(hello.agent) && !owns(hello.pid, hello.session))
        case .title(let session, let text):
            let name: String? = text.isEmpty ? nil : text
            connectorNamesAt[session] = now()
            if connectorNames[session] != .some(name) {
                connectorNames[session] = .some(name)
                named = Named(sessions: [session])
            }
        case .waiting(let session, let prompt):
            let changed = waitingPrompts[session] != prompt
            waitingPrompts[session] = prompt
            let revision = directory.revision
            let sessions = Set([session] + [filed[session]?.session].compactMap { $0 })
            if relist(sessions) { refresh(rows: sessions) }
            if changed, directory.revision == revision { onChange?() }
        case .notify(let session, let turn, let on):
            _ = notify(session: session, turn: turn, on: on)
        case .shown(let session, let on, let draft, let newConversation, _, _, let visible, let disconnected, _, _, _):
            guard let host = AgentSessionID.split(session)?.agent, hosts.contains(where: { $0.kind.id == host }) else { break }
            let slot = Self.slot(host, Self.instance(of: session))
            if let visible, visibleByHost[slot] != Set(visible) {
                let hiddenBefore = unnameable(onScreen: onScreen)
                visibleByHost[slot] = Set(visible)
                if unnameable(onScreen: onScreen) != hiddenBefore { onChange?() }
            }
            Log.agents.debug(
                "\(host, privacy: .public) shows \(on ? self.handle(of: session) ?? "a conversation not listed yet" : "no conversation", privacy: .private)\(on && draft ? " with text in its box" : "", privacy: .public)")
            shownByHost[slot] = on ? session : nil
            disconnectedShownByHost[slot] = on ? nil : disconnected.flatMap { id in
                AgentSessionID.agent(of: id) == host && Self.instance(of: id) == Self.instance(of: session)
                    ? DisconnectedFront(reporter: session, conversation: id) : nil
            }
            shownWithDraft[slot] = on && draft ? session : nil
            newConversationShown[slot] = !on && newConversation ? session : nil
        case .focused, .fronted, .renamed:
            break
        case .ack:
            break
        case .submitted(let request, let turn, let report):
            confirm(request, turn: turn, report: report)
        case .checked(let request, let check, let report):
            guard let asked = requests[request]?.check, asked.id == check, !asked.answered else { break }
            requests[request]?.check?.answered = true
            trace(request) {
                $0.check = .answered(report.state)
                if report.state != .seen { $0.absorb(report) }
            }
            switch report.state {
            case .seen: confirm(request, turn: report.turn, report: report)
            case .refused: refuse(request, reason: report.reason ?? "")
            case .unknown where asked.vouches:
                fail(request, .notSent(requests[request]?.handle, reason: .connectionDropped))
            default:
                let lost = report.state == .unknown || (asked.lost && !asked.vouches)
                if lost { inDoubt(request, follows: false) } else { keepWaiting(request, follows: false) }
                if asked.vouches, !lost { stillHanded(request) }
                stopFollowing(request)
            }
        case .refused(let request, let reason, _):
            refuse(request, reason: reason)
        case .undelivered(let request, AgentCommandQueue.Undeliverable.instanceGone.rawValue, true, let instance):
            if let instance, askHolder(request, at: instance, lost: false) {
                if requests[request]?.answered == false { keepWaiting(request, follows: true) }
            } else {
                doubt(request, askingConnector: false)
            }
        case .undelivered(let request, AgentCommandQueue.Undeliverable.connectionGap.rawValue, true, let instance),
             .undelivered(let request, AgentCommandQueue.Undeliverable.cut.rawValue, true, let instance):
            if let instance, askHolder(request, at: instance, lost: true) { break }
            doubt(request, lost: true)
        case .undelivered(let request, _, true, _):
            inDoubt(request, follows: true)
        case .undelivered(let request, "expired", false, _):
            fail(request, .notSent(requests[request]?.handle, reason: .expired))
        case .undelivered(let request, AgentCommandQueue.Undeliverable.cut.rawValue, false, _):
            fail(request, .notSent(requests[request]?.handle, reason: .connectionDropped))
        case .undelivered(let request, "connectionGap", false, _):
            fail(request, .kept(requests[request]?.handle ?? "", reason: .connectionGap))
        case .undelivered(let request, _, false, _):
            fail(request, .notSent(requests[request]?.handle, reason: notRunning(requests[request]?.message.conversation)))
        case .absorbed(let session, let turn, let prompt, let wire):
            let stamp = nextStamp()
            if let wire, let request = request(sentAs: wire, to: session) {
                steersWaiting[session]?.removeAll { $0.request == request }
                takenIn = Array((takenIn + [request]).suffix(Self.steeredLimit))
                follow(turn, of: session, for: request, stamp: stamp)
            } else if let pending = takeWaitingSteer(prompt, in: session) {
                follow(turn, of: session, for: pending.request, stamp: stamp)
            } else {
                absorbed[session] = Array((absorbed[session, default: []] + [(turn, prompt, stamp)]).suffix(Self.steeredLimit))
            }
        case .typed(let session, let count):
            typedCounts[session, default: 0] += 1
            if nextTyped[session] != nil, nextTyped[session]?.typedAt == nil { nextTyped[session]?.typedAt = now() } else { nextTyped[session] = nil }
            steersWaiting[session] = nil
            if let count { prompts[session] = count }
            outbox.noteTyped(conversation: session)
            if handle(of: session) != nil { noteUsed(session) }
        case .turnStarted(let session, let turn, let prompt):
            if let awaited = awaitingResult[session], awaited != turn { stopAwaiting(session) }
            if let named = takeNamed(turn, in: session) { follow(turn, of: session, for: named.request, stamp: named.stamp) }
            if nextRequested.remove(session) != nil { waitForReply(turn, of: session, requested: true) }
            if reportsAccepted(session) {
                attendHosted(turn, of: session, prompt: prompt)
            } else if let prompt, !followHosted(turn, of: session, prompt: prompt), let waiting = hostFollows[session]?.filter({ !$0.named }), !waiting.isEmpty {
                Log.agents.info("a turn in \(self.handle(of: session) ?? "a conversation", privacy: .private) matched none of the \(waiting.count) dictations sent to it, so its reply won't be read aloud")
            }
            if let prompt, let pending = takeWaitingSteer(prompt, in: session) {
                if awaitingResult[session] != turn { stopAwaiting(session) }
                follow(turn, of: session, for: pending.request, stamp: Self.opening)
            } else if let pending = nextTyped.removeValue(forKey: session), let typedAt = pending.typedAt,
                      now().timeIntervalSince(typedAt) <= typedTurnWindow {
                if awaitingResult[session] != turn { stopAwaiting(session) }
                follow(turn, of: session, for: pending.request, stamp: Self.opening)
            }
            if let pending = handingOff[session], requests[pending] != nil { requests[pending]?.turnDuringHandOff = .started(turn, prompt: prompt) }
            stopAwaitingInput(in: session, except: turn)
            followAwaiting(turn, of: session, prompt: prompt, awaited: .next)
            handingOff[session] = nil
            running[session] = now()
            turns[session] = turn
            let sessions = Set([session] + [filed[session]?.session].compactMap { $0 })
            if relist(sessions) { refresh(rows: sessions) }
        case .turnInput(let session, let turn, let prompt):
            guard turns[session] == turn else { break }
            for (id, entry) in requests where entry.message.conversation == session {
                if case .started(turn, nil)? = entry.turnDuringHandOff { requests[id]?.turnDuringHandOff = .started(turn, prompt: prompt) }
            }
            followAwaiting(turn, of: session, prompt: prompt, awaited: .inputOf(turn))
            stopAwaitingInput(in: session)
            followAwaiting(turn, of: session, prompt: prompt, awaited: .next)
        case .turnComplete(let session, let reason, let answer, let after, let turn):
            stopAwaitingInput(in: session)
            let hosted = hosts.contains { $0.kind.id == AgentSessionID.agent(of: session) }
            let ended = turn ?? (hosted ? turns[session] : nil)
            if let turn { lastEndedTurn[session] = turn }
            absorbed[session] = nil
            handingOff[session] = nil
            for (id, entry) in requests where entry.message.conversation == session && entry.turnDuringHandOff != nil {
                requests[id]?.turnDuringHandOff = .ended
            }
            let startedAt = running[session] ?? now()
            running[session] = nil
            turns[session] = nil
            let named = ended.flatMap { takeNamed($0, in: session) }?.request
            let awaitedHere = awaitingResult[session].map { awaited in !hosted || ended.map { $0 == awaited } ?? true } ?? false
            let outstanding = hostFollows[session, default: []].filter(\.named).map(\.request)
            let known = named ?? (awaitedHere ? awaitedRequests[session] : nil)
            let contested = hosted && !reportsAccepted(session) && !outstanding.isEmpty && (known != nil || outstanding.count > 1)
            let claimed = known != nil && !contested
            if let ended, !outstanding.isEmpty {
                var record = EndedTurn(turn: ended, at: now(), reason: reason, answer: claimed ? "" : answer, after: after, claimed: claimed)
                record.settling = contested
                remember(record, in: session)
            }
            if contested, let ended {
                let wasRequested = awaitedHere && requested.contains(session)
                if awaitedHere { stopAwaiting(session) }
                settleFromRecord(
                    ended, of: session, candidates: outstanding + [known].compactMap { $0 }, firstKnown: known, reason: reason,
                    answer: answer, after: after, wasRequested: wasRequested)
            } else if let named {
                report(reason: reason, answer: answer, after: after, of: session, origin: named, wasRequested: false)
            } else if hosted, reportsAccepted(session) {
                settleHostedTurn(reason: reason, answer: answer, after: after, of: session, awaited: awaitedHere, startedAt: startedAt)
            } else if awaitedHere {
                let wasRequested = requested.contains(session)
                let origin = awaitedRequests[session]
                stopAwaiting(session)
                report(reason: reason, answer: answer, after: after, of: session, origin: origin, wasRequested: wasRequested)
            } else if hosted, let prompt = after?.prompt, followHosted(ended ?? "", of: session, prompt: prompt) {
                let origin = awaitedRequests[session]
                stopAwaiting(session)
                report(reason: reason, answer: answer, after: after, of: session, origin: origin, wasRequested: false)
            }
            if reason == "aborted" { outbox.noteInterrupted(conversation: session) }
            let sessions = Set([session] + [filed[session]?.session].compactMap { $0 })
            _ = relist(sessions)
            refresh(rows: sessions)
        }
        if named == nil, reconciling, attentionPasses == passes {
            reconcileAttention(changed: Set([event.session, event.session.flatMap { filed[$0]?.session }].compactMap { $0 }))
        }
        return named
    }

    var readAloud: Set<String> { requested }
    var readNextAloud: Set<String> { nextRequested }

    func notify(session: String, turn: String, on: Bool) -> Bool {
        if let holder = heldByItsHost(session) {
            if on, turns[holder] == nil, running[holder] != nil { return false }
            return notify(session: holder, turn: turns[holder] ?? "", on: on)
        }
        guard !stopped, !exclusions.excludes(session) else { return false }
        guard on else {
            cancelReadAloud(session)
            return speaks()
        }
        guard speaks() else { return false }
        let wasRequested = requested.contains(session)
        if turn.isEmpty {
            nextRequested.insert(session)
        } else {
            waitForReply(turn, of: session, requested: true)
        }
        if !wasRequested, requested.contains(session), let current = attention[session] {
            onAttention?(session, handle(of: session) ?? awaitedHandles[session] ?? "", current, true)
        }
        reconcileAttention()
        onChange?()
        return true
    }

    func cancelReadAloud(_ id: String) {
        nextRequested.remove(id)
        stopAwaiting(id)
        onWithdraw?(id)
        reconcileAttention()
        onChange?()
    }

    func speechTurnedOff() {
        guard !requested.isEmpty || !nextRequested.isEmpty else { return }
        for session in requested { stopAwaiting(session) }
        nextRequested = []
        reconcileAttention()
        onChange?()
    }

    static let hostFollowLimit = 16
    static let steeredLimit = 64
    static let hostTurnWait: TimeInterval = 300
    static let continuationWindow: TimeInterval = 600

    private struct HostFollow {
        var prompt: String
        var request: String
        var expires: Date?
        var known: Set<String> = []
        var named = false
        var sentAt: Date = .distantPast
        var answeredAt: Date?

        func carries(_ message: AgentAcceptedMessage) -> Bool {
            guard prompt == message.digest else { return false }
            guard let at = message.at else { return true }
            return at >= sentAt.addingTimeInterval(-AgentHub.sendSlack) && answeredAt.map { at <= $0.addingTimeInterval(AgentHub.sendSlack) } ?? true
        }
    }

    nonisolated static let sendSlack: TimeInterval = 1

    private struct EndedTurn {
        var turn: String
        var at: Date
        var reason: String
        var answer: String
        var after: AgentTurnInput?
        var claimed: Bool
        var settling = false
        var reportedWhileSettling: [String] = []
    }

    static let turnRecordBudget: Duration = .seconds(2)

    static let endedTurnMemory: TimeInterval = 120
    static let endedTurnLimit = 8

    private func takeNamed(_ turn: String, in session: String) -> (request: String, stamp: Int)? {
        guard let index = namedTurns[session]?.firstIndex(where: { $0.turn == turn }) else { return nil }
        guard let named = namedTurns[session]?.remove(at: index) else { return nil }
        return (named.request, named.stamp)
    }

    private func remember(_ ended: EndedTurn, in session: String) {
        let at = now()
        let kept = endedTurns[session, default: []].filter { $0.turn != ended.turn && at.timeIntervalSince($0.at) < Self.endedTurnMemory }
        endedTurns[session] = Array((kept + [ended]).suffix(Self.endedTurnLimit))
    }

    private func report(reason: String, answer: String, after: AgentTurnInput?, of session: String, origin: String?, wasRequested: Bool) {
        let handle = handle(of: session) ?? ""
        let dictated = origin.flatMap(forgetAsked)
        if reason == "answer" || reason == "complete" {
            let cause = SpokenResult.cause(after: after, asked: dictated?.text, named: dictated?.named ?? true)
            announce(result: origin) { [weak self] in self?.onResult?(session, handle, answer, wasRequested, origin, cause) }
        } else if let body = SpokenResult.ending(reason) {
            announce(result: origin) { [weak self] in self?.onEnded?(session, handle, body, wasRequested, origin) }
        }
    }

    private struct Filing {
        var session: String
        var instance: String
    }

    private struct ProcessIdentity {
        var own: [String: String]
        var parent: [String: String]
    }

    private func settleHostDelivery(_ request: String, in conversation: String, expires: Date?) {
        delivering[request] = nil
        if let index = hostFollows[conversation]?.firstIndex(where: { $0.request == request }) {
            hostFollows[conversation]?[index].expires = expires
            if expires != nil { hostFollows[conversation]?[index].answeredAt = now() }
        }
        guard let speak = heldResults.removeValue(forKey: request), !exclusions.excludes(conversation) else { return }
        speak()
    }

    private func stopFollowingHosted(_ request: String, in conversation: String) {
        delivering[request] = nil
        heldResults[request] = nil
        uncertainHosted[request] = nil
        hostFollows[conversation]?.removeAll { $0.request == request }
        if awaitedRequests[conversation] == request { stopAwaiting(conversation) }
    }

    @discardableResult
    private func followHosted(_ turn: String, of session: String, prompt: String) -> Bool {
        let at = now()
        let fits = { (follow: HostFollow) in !follow.named && follow.prompt == prompt && follow.expires.map { $0 > at } ?? true }
        let request: String
        if let match = hostFollows[session]?.firstIndex(where: fits), let found = hostFollows[session]?.remove(at: match) {
            request = found.request
        } else if let host = AgentSessionID.agent(of: session), case let copy = Self.slot(host, Self.instance(of: session)),
                  let match = startFollows[copy]?.firstIndex(where: { fits($0) && !$0.known.contains(session) }),
                  let found = startFollows[copy]?.remove(at: match) {
            request = found.request
        } else {
            return false
        }
        if delivering[request] != nil { matched.insert(request) }
        follow(turn, of: session, for: request, stamp: Self.opening)
        announceSent(request, in: session)
        return true
    }

    private func reportsAccepted(_ session: String) -> Bool { features(of: session).contains(AgentBridgeFeature.accepted.rawValue) }

    private func attendHosted(_ turn: String, of session: String, prompt: String?) {
        let at = now()
        let copy = AgentSessionID.agent(of: session).map { Self.slot($0, Self.instance(of: session)) }
        let starting = copy.flatMap { startFollows[$0] }?.filter { !$0.known.contains(session) } ?? []
        let pending = ((hostFollows[session] ?? []) + starting).filter { !$0.named && $0.expires.map { $0 > at } ?? true }
        if let prompt, let arrived = pending.first(where: { $0.prompt == prompt }) {
            if delivering[arrived.request] != nil { matched.insert(arrived.request) }
            announceSent(arrived.request, in: session)
        }
        if !pending.isEmpty { attend(turn, of: session) }
    }

    private func followRunning(_ turn: String, of session: String, for request: String) {
        if reportsAccepted(session) { attend(turn, of: session) } else { follow(turn, of: session, for: request, stamp: nextStamp()) }
    }

    private func attend(_ turn: String, of session: String) {
        guard awaitingResult[session] == nil else { return }
        waitForReply(turn, of: session, requested: false)
    }

    private func settleHostedTurn(reason: String, answer: String, after: AgentTurnInput?, of session: String, awaited: Bool, startedAt: Date) {
        let copy = AgentSessionID.agent(of: session).map { Self.slot($0, Self.instance(of: session)) }
        let waiting = (hostFollows[session]?.filter { !$0.named }.count ?? 0)
            + (copy.flatMap { startFollows[$0] }?.filter { !$0.named && !$0.known.contains(session) }.count ?? 0)
        let taken = after?.accepted ?? after?.prompt.map { [AgentAcceptedMessage(digest: $0, at: nil)] } ?? []
        var (claimed, lags) = claim(taken, in: session, startedAt: startedAt)
        if after?.accepted == nil { claimed += claimSteered(in: session, startedAt: startedAt) }
        let continued = after?.accepted?.isEmpty == true ? continuing[session].flatMap { now().timeIntervalSince($0.at) <= Self.continuationWindow ? $0.request : nil } : nil
        if let request = claimed.last { continuing[session] = (request, now()) } else if continued == nil { continuing[session] = nil }
        let wasRequested = awaited && requested.contains(session)
        if awaited { stopAwaiting(session) }
        let handle = handle(of: session) ?? "a conversation"
        if let accepted = after?.accepted {
            Log.agents.info(
                "a turn in \(handle, privacy: .private) ended having taken \(accepted.count) messages, \(claimed.count) of the \(waiting) dictations waiting on it, recorded \(lags.map { String(format: "%.2f", $0) }.joined(separator: ", "), privacy: .public) s after each send began")
        } else if waiting > 0 {
            Log.agents.notice(
                "a turn in \(handle, privacy: .private) ended without its host's record of what it took, so \(claimed.count) of the \(waiting) dictations waiting on it were matched by the prompt it started with")
        }
        if continued != nil, claimed.isEmpty {
            Log.agents.info("a turn in \(handle, privacy: .private) that the agent started without a message continues the dictation its last dictated turn took")
        }
        let origin = claimed.last ?? continued
        guard origin != nil || wasRequested else { return }
        report(reason: reason, answer: answer, after: after, of: session, origin: origin, wasRequested: wasRequested)
    }

    private func claim(_ taken: [AgentAcceptedMessage], in session: String, startedAt: Date) -> ([String], [TimeInterval]) {
        var claimed: [HostFollow] = []
        var lags: [TimeInterval] = []
        let copy = AgentSessionID.agent(of: session).map { Self.slot($0, Self.instance(of: session)) }
        for message in taken {
            let fits = { (follow: HostFollow) in !follow.named && follow.carries(message) && follow.expires.map { $0 > startedAt } ?? true }
            var found: HostFollow?
            if let index = hostFollows[session]?.firstIndex(where: fits) {
                found = hostFollows[session]?.remove(at: index)
            } else if let copy, let index = startFollows[copy]?.firstIndex(where: { fits($0) && !$0.known.contains(session) }) {
                found = startFollows[copy]?.remove(at: index)
            }
            guard let found else { continue }
            claimed.append(found)
            if let at = message.at { lags.append(at.timeIntervalSince(found.sentAt)) }
        }
        return (arrived(claimed.map(\.request), in: session), lags)
    }

    private func claimSteered(in session: String, startedAt: Date) -> [String] {
        let steered = (hostFollows[session] ?? []).filter {
            !$0.named && $0.answeredAt != nil && $0.sentAt > startedAt && uncertainHosted[$0.request] == nil
        }.map(\.request)
        hostFollows[session]?.removeAll { steered.contains($0.request) }
        return arrived(steered, in: session)
    }

    private func arrived(_ requests: [String], in session: String) -> [String] {
        for request in requests {
            if delivering[request] != nil { matched.insert(request) }
            announceSent(request, in: session)
        }
        return requests
    }

    private func announceSent(_ request: String, in session: String) {
        recency.dictated(to: session, at: now())
        recencyStore?.save(recency)
        if let doubted = uncertainHosted.removeValue(forKey: request) {
            notice(doubted.withDraft ? .sentWithDraft(doubted.handle) : .sent(doubted.handle), request: request, in: session)
        }
    }

    private func followDelivered(_ request: String, turn: String, position: Int?, in session: String) {
        guard resolveHosted(request, in: session) else { return }
        if let ended = endedTurns[session]?.firstIndex(where: { $0.turn == turn }), let record = endedTurns[session]?[ended] {
            if record.settling { return endedTurns[session]?[ended].reportedWhileSettling.append(request) ?? () }
            guard !record.claimed else { return }
            endedTurns[session]?[ended].claimed = true
            endedTurns[session]?[ended].answer = ""
            return report(reason: record.reason, answer: record.answer, after: record.after, of: session, origin: request, wasRequested: false)
        }
        let stamp = position ?? nextStamp()
        guard let awaited = awaitingResult[session], awaited != turn else { return follow(turn, of: session, for: request, stamp: stamp) }
        if let earlier = namedTurns[session]?.first(where: { $0.turn == turn }), earlier.stamp >= stamp { return }
        namedTurns[session] = Array((namedTurns[session, default: []].filter { $0.turn != turn } + [(turn, request, stamp)]).suffix(Self.hostFollowLimit))
    }

    @discardableResult
    private func resolveHosted(_ request: String, in session: String) -> Bool {
        guard let index = hostFollows[session]?.firstIndex(where: { $0.request == request }) else { return false }
        hostFollows[session]?.remove(at: index)
        if delivering[request] != nil { matched.insert(request) }
        announceSent(request, in: session)
        return true
    }

    private func settleFromRecord(
        _ turn: String, of session: String, candidates: [String], firstKnown: String?, reason: String, answer: String,
        after: AgentTurnInput?, wasRequested: Bool
    ) {
        let agent = AgentSessionID.agent(of: session)
        guard let source = hosts.first(where: { $0.kind.id == agent }),
              let location = (directory.conversations + disconnected).first(where: { $0.id == session })?.host
        else { return decide(turn, of: session, record: nil, candidates: candidates, firstKnown: firstKnown, reason: reason, answer: answer, after: after, wasRequested: wasRequested) }
        Task { [weak self, sleep] in
            let record = await Self.within(Self.turnRecordBudget, otherwise: nil, sleep: sleep) { await source.host.taken(in: turn, at: location) }
            self?.decide(turn, of: session, record: record, candidates: candidates, firstKnown: firstKnown, reason: reason, answer: answer, after: after, wasRequested: wasRequested)
        }
    }

    private func decide(
        _ turn: String, of session: String, record: [String]?, candidates: [String], firstKnown: String?, reason: String, answer: String,
        after: AgentTurnInput?, wasRequested: Bool
    ) {
        guard !stopped, !exclusions.excludes(session),
              let ended = endedTurns[session]?.firstIndex(where: { $0.turn == turn && $0.settling })
        else { return }
        let late = endedTurns[session]?[ended].reportedWhileSettling ?? []
        let ours = record?.filter(candidates.contains) ?? []
        for request in ours { resolveHosted(request, in: session) }
        endedTurns[session]?[ended].settling = false
        guard let origin = ours.last ?? firstKnown ?? late.first else { return }
        endedTurns[session]?[ended].claimed = true
        endedTurns[session]?[ended].answer = ""
        report(reason: reason, answer: answer, after: after, of: session, origin: origin, wasRequested: wasRequested)
    }

    private func announce(result origin: String?, _ speak: @escaping () -> Void) {
        guard let origin, delivering[origin] != nil else { return speak() }
        heldResults[origin] = speak
    }

    func filing(for hello: AgentEvent.Hello) -> String? {
        if isHostsOwn(hello) {
            if filed.removeValue(forKey: hello.session) != nil { transport.rehello(session: hello.session) }
            return nil
        }
        filed = filed.filter { $0.value.session != hello.session }
        guard let claimed = hostedConversation(claimedBy: hello.session) else {
            rehelloAsked.remove(hello.session)
            return nil
        }
        if pluginHolds(claimed) {
            rehelloAsked.insert(hello.session)
            return nil
        }
        if let holder = filed[claimed], holder.instance != hello.instance, liveInstance(holder.instance) {
            rehelloAsked.insert(hello.session)
            return nil
        }
        rehelloAsked.remove(hello.session)
        filed[claimed] = Filing(session: hello.session, instance: hello.instance)
        return claimed
    }

    private func settleFiling() {
        silenceHostsTurnedOff()
        let identities = hosts.filter { $0.isEnabled && !$0.host.identityKeys.isEmpty }
        let hosted = Set(hosts.flatMap { source in
            source.isEnabled ? (lastScan[source.kind.id] ?? []).map { AgentSessionID.make(agent: $0.agent, native: $0.id) } : []
        })
        for (conversation, _) in filed where !hosted.contains(conversation) {
            filed[conversation] = nil
            if liveSession(conversation) { transport.rehello(session: conversation) }
        }
        var released: Set<String> = []
        for conversation in Set(sessionInstances.keys).filter(hasHostPlugin) {
            if pluginHolds(conversation) {
                if filed[conversation] != nil {
                    filed[conversation] = nil
                    transport.rehello(session: conversation)
                }
            } else if filed[conversation] == nil {
                released.insert(conversation)
            }
        }
        var claims: [String: String] = [:]
        var seen: Set<String> = []
        var awaited: Set<String> = []
        if !identities.isEmpty {
            let hostKinds = Set(hosts.map(\.kind.id))
            for discovery in discoveries where !hostKinds.contains(discovery.kind.id) {
                for entry in lastScan[discovery.kind.id] ?? [] {
                    let session = AgentSessionID.make(agent: entry.agent, native: entry.id)
                    if let key = processKey(entry) { seen.insert(key) }
                    guard let conversation = hostedConversation(claimedBy: session, among: hosted, awaiting: { awaited.insert($0) }) else { continue }
                    claims[session] = conversation
                    guard filed[conversation]?.session != session, !rehelloAsked.contains(session) || released.contains(conversation),
                          liveSession(session)
                    else { continue }
                    rehelloAsked.insert(session)
                    transport.rehello(session: session)
                }
            }
        }
        processIdentities = processIdentities.filter { seen.contains($0.key) }
        expected = expected.filter { !hosted.contains($0) && (awaited.contains($0) || liveSession($0)) }
        for (session, conversation) in claims where inHosts[session] != conversation { carry(from: session, to: conversation) }
        for (session, conversation) in inHosts where claims[session] == nil && !hosted.contains(conversation) {
            carry(from: conversation, to: session)
        }
        inHosts = claims
        for (session, conversation) in claims { linked[conversation] = session }
        let scanned = Set(scannedIds.values.joined())
        linked = linked.filter { conversation, session in
            [conversation, session].contains { hosted.contains($0) || scanned.contains($0) || liveSession($0) }
        }
    }

    private func expectListing(_ hello: AgentEvent.Hello) {
        guard AgentSessionID.agent(of: hello.session) == hello.agent, !Self.carriesNewConversations(hello.session),
              let source = hosts.first(where: { $0.kind.id == hello.agent }), source.isEnabled,
              !(scannedIds[source.kind.id] ?? []).contains(hello.session),
              expected.insert(hello.session).inserted
        else { return }
        source.expect()
    }

    private func isHostsOwn(_ hello: AgentEvent.Hello) -> Bool {
        guard AgentSessionID.agent(of: hello.session) == hello.agent,
              let source = hosts.first(where: { $0.kind.id == hello.agent }), source.isEnabled
        else { return false }
        return scannedIds[source.kind.id]?.contains(hello.session) ?? false
    }

    private func counterpart(of id: String) -> String? {
        linked[id] ?? linked.first { $0.value == id }?.key
    }

    private func carry(from old: String, to new: String) {
        if exclusions.isKnown, exclusions.excludes(old), exclusions.insert(new) {
            endSends(to: new)
            saveExclusions()
        }
        if let used = lastUsed[old], used > lastUsed[new] ?? .distantPast { lastUsed[new] = used }
        if recency.carry(from: old, to: new) {
            recency.prune(at: now())
            recencyStore?.save(recency)
        }
        if directory.chosenNames[old] != nil { carriedNames[new] = (old, directory.previousNames(of: old)) }
    }

    private func applyCarriedNames() {
        let carried = carriedNames
        carriedNames = [:]
        guard namesProblem == nil else { return }
        var next = directory
        let moved = carried.filter { next.carryChosenName(from: $0.value.from, to: $0.key, previous: $0.value.previous) }
        guard !moved.isEmpty else { return }
        directory = next
        do {
            try nameStore?.save(directory.chosenNames, remembered: directory.remembered, excluded: exclusions.excluded)
            savedRemembered = directory.remembered
        } catch {
            namesNotSaved = error.localizedDescription
            Log.agents.error("conversation names not saved: \(error.localizedDescription, privacy: .public)")
        }
        sendLabels()
        onChange?()
    }

    private func heldByItsHost(_ session: String) -> String? {
        guard let conversation = hostedConversation(claimedBy: session), conversation != session, pluginHolds(conversation)
        else { return nil }
        return conversation
    }

    private func hostedConversation(
        claimedBy session: String, among hosted: Set<String>? = nil, awaiting: ((String) -> Void)? = nil
    ) -> String? {
        guard let (agent, native) = AgentSessionID.split(session),
              let entry = (lastScan[agent] ?? []).first(where: { $0.id == native }), let key = processKey(entry), let pid = entry.pid
        else { return nil }
        let identities = hosts.filter { $0.isEnabled && !$0.host.identityKeys.isEmpty }
        guard !identities.isEmpty else { return nil }
        let keys = Set(identities.flatMap(\.host.identityKeys))
        let identity = processIdentities[key] ?? ProcessIdentity(
            own: processEnvironment(pid, keys), parent: processParent(pid).map { processEnvironment($0, keys) } ?? [:])
        processIdentities[key] = identity
        let listed = hosted ?? Set(identities.flatMap { source in
            (lastScan[source.kind.id] ?? []).map { AgentSessionID.make(agent: $0.agent, native: $0.id) }
        })
        for source in identities {
            guard let location = source.host.location(in: identity.own), location.host == source.kind.id,
                  source.host.location(in: identity.parent) != location
            else { continue }
            let conversation = AgentSessionID.make(agent: source.kind.id, native: location.conversationKey)
            if listed.contains(conversation) { return conversation }
            awaiting?(conversation)
            if expected.insert(conversation).inserted {
                source.expect()
                let agent = source.kind.id
                requestScan(rereadingTitles: false, agents: [agent])
            }
        }
        return nil
    }

    private func pruneHostFollows(listed: Set<String>?) {
        let at = now()
        let listedNow = { (id: String) in listed?.contains(id) ?? true }
        hostFollows = hostFollows.filter { listedNow($0.key) }.mapValues { follows in
            follows.filter { follow in follow.expires.map { $0 > at } ?? true }
        }
        namedTurns = namedTurns.filter { listedNow($0.key) }
        continuing = continuing.filter { listedNow($0.key) && at.timeIntervalSince($0.value.at) <= Self.continuationWindow }
        endedTurns = endedTurns.filter { listedNow($0.key) }.mapValues { turns in
            turns.filter { at.timeIntervalSince($0.at) < Self.endedTurnMemory }
        }
        let following = Set(hostFollows.values.joined().map(\.request))
        uncertainHosted = uncertainHosted.filter { following.contains($0.key) }
    }

    private func processKey(_ entry: AgentSession) -> String? {
        entry.pid.map { "\($0):\(entry.startedAt ?? 0)" }
    }

    private func waitForReply(_ turn: String, of session: String, requested isRequested: Bool) {
        if awaitingResult[session] != turn { stopAwaiting(session) }
        awaitingResult[session] = turn
        if isRequested { requested.insert(session) } else { cueWhileWorking(turn, of: session) }
    }

    func awaitTypedTurn(of session: String, request: String) {
        nextTyped[session] = PromptBoxTake(request: request)
    }

    func forgetTypedTurn(of session: String, request: String) {
        if nextTyped[session]?.request == request { nextTyped[session] = nil }
    }

    static let stillWorkingFirst: Duration = .seconds(60)
    static let stillWorkingAgain: Duration = .seconds(300)
    var stillWorkingWanted: () -> Bool = { false }
    var onStillWorking: ((_ conversation: String, _ handle: String, _ working: @escaping @MainActor () -> Bool) -> Void)?
    var onStillWorkingEnded: ((_ conversation: String) -> Void)?
    private var stillWorkingCues: [String: Task<Void, Never>] = [:]

    private func cueWhileWorking(_ turn: String, of conversation: String) {
        guard stillWorkingCues[conversation] == nil, stillWorkingWanted() else { return }
        let sleep = sleep
        let working: @MainActor () -> Bool = { [weak self] in
            guard let self, !self.stopped else { return false }
            return self.awaitingResult[conversation] == turn && self.waitingPrompts[conversation] == nil && self.attention[conversation] == nil
        }
        stillWorkingCues[conversation] = Task { [weak self] in
            var wait = Self.stillWorkingFirst
            while true {
                try? await sleep(wait)
                guard !Task.isCancelled, let self, !self.stopped, self.awaitingResult[conversation] == turn else { return }
                if working() { self.onStillWorking?(conversation, self.handle(of: conversation) ?? "", working) }
                wait = Self.stillWorkingAgain
            }
        }
    }

    private func endCues(where ending: (String) -> Bool) {
        for conversation in stillWorkingCues.keys where ending(conversation) {
            stillWorkingCues.removeValue(forKey: conversation)?.cancel()
            onStillWorkingEnded?(conversation)
        }
    }

    private func stopAwaiting(_ session: String) {
        endCues { $0 == session }
        awaitingResult[session] = nil
        awaitedRequests[session] = nil
        awaitedStamp[session] = nil
        if requested.remove(session) != nil { onChange?() }
    }

    private func resume(_ hello: AgentEvent.Hello) {
        let session = hello.session
        let running = hello.reportsTurn ? hello.turn ?? "" : ""
        if let awaited = awaitingResult[session], awaited != running {
            let wasRequested = requested.contains(session)
            let origin = awaitedRequests[session]
            stopAwaiting(session)
            if hello.reportsTurn, running.isEmpty, hello.knownIdle {
                onEnded?(session, handle(of: session) ?? "", SpokenResult.repliedBody, wasRequested, origin)
            }
        }
        guard nextRequested.contains(session) else { return }
        if !running.isEmpty {
            nextRequested.remove(session)
            waitForReply(running, of: session, requested: true)
        } else if !hello.reportsTurn || !hello.knownIdle {
            nextRequested.remove(session)
            onChange?()
        }
    }

    private func state(of id: String) -> AgentLiveState? {
        guard let conversation = directory.listed(id: id) else { return nil }
        if let (source, _) = deliveringHost(of: conversation), source.host.queuesInHub { return conversation.state.named(by: waitingPrompts[id]) }
        guard conversation.connectorLive else { return nil }
        if handingOff[id] != nil { return .working }
        if running[id] != nil, conversation.state == .idle { return .working }
        return conversation.state.named(by: waitingPrompts[id])
    }

    func delivery(of request: String) -> AgentDelivery? { traced[request]?.delivery }

    func deliveryFact(of request: String) -> HistoryEntry.Fact? {
        traced[request].map { AgentHistoryFacts.delivery($0.delivery, agent: agentName(of: $0.conversation)) }
    }

    private func agentName(of conversation: String) -> String {
        let agent = AgentSessionID.agent(of: conversation)
        return discoveries.first { $0.kind.id == agent }?.kind.displayName ?? "the agent"
    }

    private func trace(_ request: String, _ change: (inout AgentDelivery) -> Void) {
        guard var entry = traced[request] else { return }
        change(&entry.delivery)
        guard entry.delivery != traced[request]?.delivery else { return }
        traced[request] = entry
        guard waiters[request] == nil, let fact = deliveryFact(of: request) else { return }
        onDelivery?(request, fact)
    }

    private func remember(asked text: String, for request: String, in conversation: String) {
        let at = now()
        lastAsked = lastAsked.filter { at.timeIntervalSince($0.value) < Self.movedOnAfter }
        lastAsked[conversation] = at
        guard asked[request] == nil else { return }
        asked[request] = (text, at, conversation)
        askedOrder.append(request)
        if askedOrder.count > Self.keptDeliveries { asked[askedOrder.removeFirst()] = nil }
    }

    private func forgetAsked(_ request: String) -> (text: String, named: Bool)? {
        askedOrder.removeAll { $0 == request }
        guard let dictated = asked.removeValue(forKey: request) else { return nil }
        let at = now()
        let spokeElsewhere = lastAsked.contains { $0.key != dictated.conversation && $0.value > dictated.at }
        return (dictated.text, spokeElsewhere || at.timeIntervalSince(dictated.at) >= Self.movedOnAfter)
    }

    private func startTrace(_ request: String, in conversation: String) {
        if traced[request] == nil {
            tracedOrder.append(request)
            if tracedOrder.count > Self.keptDeliveries { traced[tracedOrder.removeFirst()] = nil }
        }
        traced[request] = Traced(conversation: conversation, delivery: AgentDelivery(handedOff: now()))
    }

    private func confirm(_ request: String, turn: String, report: AgentDeliveryReport) {
        let late = requests[request]?.answered == true
        trace(request) {
            $0.absorb(report)
            if $0.confirmed == nil { $0.confirmed = now() }
        }
        if late, let fact = deliveryFact(of: request) {
            Log.agents.notice("delivery confirmed late: \(fact.value, privacy: .public)")
        }
        let conversation = requests[request]?.message.conversation
        let authorized = requests[request].map { holds($0.message) } ?? false
        if let conversation, authorized, turn.isEmpty, features(of: conversation).contains(AgentBridgeFeature.steer.rawValue), !takenIn.contains(request), let entry = requests[request] {
            steered.append(Steered(wire: entry.wire, request: request, handle: entry.handle, conversation: conversation))
            if steered.count > Self.steeredLimit, let oldest = steered.first { forgetSteered { $0.wire == oldest.wire } }
            followSteer(of: conversation, for: request, text: entry.message.text)
        }
        if let conversation, authorized, !turn.isEmpty, (turns[conversation] ?? turn) == turn {
            if awaitingResult[conversation] != turn { stopAwaiting(conversation) }
            follow(turn, of: conversation, for: request, stamp: Self.opening)
        }
        let handle = requests[request]?.handle ?? ""
        settle(request, report.withDraft ? .sentWithDraft(handle) : .sent(handle))
        guard let conversation, handingOff[conversation] == request else { return }
        if features(of: conversation).contains(AgentBridgeFeature.steer.rawValue) {
            handingOff[conversation] = nil
            releaseHeld()
        } else {
            awaitTurn(of: request, in: conversation)
        }
    }

    private func awaitTurn(of request: String, in conversation: String) {
        let (limit, sleep) = (handOffLimit, handOffSleep)
        Task { [weak self] in
            try? await sleep(limit)
            guard let self, self.requests[request] == nil, self.handingOff[conversation] == request else { return }
            self.handingOff[conversation] = nil
            self.releaseHeld()
        }
    }

    private static let opening = 0

    private func nextStamp() -> Int {
        stamps += 1
        return stamps
    }

    private func follow(_ turn: String, of conversation: String, for request: String, stamp: Int) {
        defer { forgetSteered { $0.request == request } }
        if let awaited = awaitingResult[conversation] {
            guard awaited == turn, awaitedRequests[conversation] != request, stamp > awaitedStamp[conversation] ?? 0 else { return }
            if let earlier = awaitedRequests[conversation] {
                _ = forgetAsked(earlier)
                trace(earlier) { $0.followedTurn = nil }
            }
        } else {
            waitForReply(turn, of: conversation, requested: false)
        }
        awaitedRequests[conversation] = request
        awaitedStamp[conversation] = stamp
        trace(request) { $0.followedTurn = now() }
    }

    private func doubt(_ request: String, askingConnector: Bool = true, lost: Bool = false) {
        guard let entry = requests[request], !entry.answered, entry.check == nil else {
            guard lost else { return }
            if requests[request]?.answered == false { requests[request]?.check?.lost = true } else { inDoubt(request, follows: true) }
            return
        }
        let conversation = entry.message.conversation
        guard askingConnector, features(of: conversation).contains(AgentBridgeFeature.check.rawValue) else {
            return lost ? inDoubt(request, follows: true) : keepWaiting(request, follows: true)
        }
        let check = "check-\(request)-\(entry.attempt)"
        requests[request]?.check = Check(id: check, lost: lost)
        trace(request) { $0.check = .asked }
        send(.check(id: check, expectedSession: conversation, request: entry.wire, expiresAt: deadline(after: checkWait)), to: conversation)
        let wait = checkWait
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            self?.checkUnanswered(request, check: check)
        }
    }

    private func askHolder(_ request: String, at instance: String, lost: Bool) -> Bool {
        guard let entry = requests[request],
              entry.keepsRecords.contains(instance) || connectors[instance]?.features.contains(AgentBridgeFeature.checkOnReturn.rawValue) == true else { return false }
        let conversation = entry.message.conversation
        let check = "check-\(request)-\(entry.attempt)-\(instance)"
        requests[request]?.check = Check(id: check, lost: lost, vouches: true)
        trace(request) { $0.check = .asked }
        let (wait, limit) = (checkWait, handOffLimit)
        transport.enqueue(
            .check(id: check, expectedSession: conversation, request: entry.wire, expiresAt: deadline(after: limit)),
            for: conversation, instance: instance, waitsForInstance: true)
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            self?.checkUnanswered(request, check: check)
            try? await Task.sleep(for: limit - wait)
            self?.checkExpired(request, check: check)
        }
        return true
    }

    private func checkUnanswered(_ request: String, check: String) {
        guard let asked = requests[request]?.check, asked.id == check, !asked.answered else { return }
        if !asked.vouches { trace(request) { $0.check = .unanswered } }
        if asked.lost { inDoubt(request, follows: true) } else { keepWaiting(request, follows: true) }
    }

    private func checkExpired(_ request: String, check: String) {
        guard let asked = requests[request]?.check, asked.id == check, !asked.answered else { return }
        trace(request) { $0.check = .unanswered }
    }

    private func refuse(_ request: String, reason: String) {
        if requests[request] == nil, let index = steered.firstIndex(where: { $0.wire == request }) {
            return refuseSteered(steered.remove(at: index), reason: reason)
        }
        clearHandOff(request)
        guard let entry = requests[request] else { return releaseHeld() }
        stopFollowing(request)
        let handle = entry.handle
        switch reason {
        case "working" where !entry.answered && !holds(entry.message), "dialog" where entry.box && !entry.answered && !holds(entry.message):
            settle(request, .notSent(handle, reason: .disconnected))
        case "working" where !entry.answered:
            requests[request] = nil
            retries[request] = entry.retry + 1
            running[entry.message.conversation] = now()
            _ = outbox.send(entry.message, state: .working, ahead: true)
            report(.queued(handle), for: request, in: entry.message.conversation)
            return
        case "typedSince": settle(request, .kept(handle, reason: .typedSince))
        case "draft": settle(request, .kept(handle, reason: .composing))
        case "dialog" where entry.box && !entry.answered:
            requests[request] = nil
            retries[request] = entry.retry + 1
            let held = outbox.send(
                entry.message, state: AgentLiveState.userDialog.named(by: waitingPrompts[entry.message.conversation]), ahead: true)
            report(.queued(handle, waitingOn: { if case .queue(let reason) = held { reason } else { .userDialog } }()), for: request, in: entry.message.conversation)
            return
        case "filled" where entry.box:
            filledWires[request] = entry.wire
            settle(request, .kept(handle, reason: .inPromptBox(.awaitingReturn)))
        case "added": settle(request, .kept(handle, reason: .inPromptBox(.besideText)))
        case "joined", "joinedMidTurn":
            filledWires[request] = entry.wire
            trace(request) { $0.withDraft = true }
            settle(request, .kept(handle, reason: .inPromptBox(reason == "joined" ? .joinedDraft : .joinedDraftMidTurn)))
        case "filled":
            filledWires[request] = entry.wire
            settle(request, Self.filled(handle: handle, features: features(of: entry.message.conversation)))
        case "dialog": settle(request, .kept(handle, reason: .dialog))
        default: settle(request, .notSent(handle, reason: Self.notSent(reason)))
        }
        releaseHeld()
    }

    func settleLeftInPromptBox(_ request: String, in conversation: String, as receipt: AgentReceipt?) {
        guard isLeftInPromptBox(request, in: conversation) else {
            filledWires[request] = nil
            return
        }
        let left = (leftInBox.removeValue(forKey: conversation) ?? []).map(\.request)
        for one in left {
            filledWires[one] = nil
            if let receipt { report(receipt, for: one, in: conversation) } else { onForget?(one) }
        }
    }

    func awaitsLateOutcome(_ request: String) -> Bool {
        steered.contains { $0.request == request }
    }

    private func forgetSteered(_ matches: (Steered) -> Bool) {
        let forgotten = steered.filter(matches)
        steered.removeAll(where: matches)
        for late in forgotten { onForget?(late.request) }
    }

    private func refuseSteered(_ late: Steered, reason: String) {
        if nextTyped[late.conversation]?.request == late.request { nextTyped[late.conversation] = nil }
        steersWaiting[late.conversation]?.removeAll { $0.request == late.request }
        if reason == "filled", let onLeftInPromptBox {
            filledWires[late.request] = late.wire
            guard leftInBox[late.conversation] == nil else {
                leftInBox[late.conversation]?.append(late)
                return
            }
            leftInBox[late.conversation] = [late]
            return onLeftInPromptBox(late.request, late.conversation, late.handle)
        }
        let receipt: AgentReceipt = switch reason {
        case "draft": .kept(late.handle, reason: .composing)
        case "filled": .kept(late.handle, reason: .inPromptBox(.afterStop))
        case "added": .kept(late.handle, reason: .inPromptBox(.besideText))
        default: .notSent(late.handle, reason: Self.notSent(reason))
        }
        report(receipt, for: late.request, in: late.conversation)
    }

    func takesPromptBox(_ id: String, images: [String]) -> Bool {
        images.isEmpty && checksPromptBox(id) && busyAndFree(id)
    }

    private func steers(_ id: String) -> Bool {
        if let conversation = directory.conversations.first(where: { $0.id == id }), let (source, _) = deliveringHost(of: conversation),
           source.host.queuesInHub {
            return true
        }
        return features(of: id).contains(AgentBridgeFeature.steer.rawValue) && busyAndFree(id)
    }

    private func busyAndFree(_ id: String) -> Bool {
        handingOff[id] == nil && runs(id)
    }

    private func runs(_ id: String) -> Bool {
        guard let conversation = directory.listed(id: id), conversation.connectorLive else { return false }
        return conversation.state == .working || (conversation.state == .idle && running[id] != nil)
    }

    func checksPromptBox(_ id: String) -> Bool { features(of: id).contains(AgentBridgeFeature.box.rawValue) }

    func joinsDrafts(_ id: String) -> Bool { features(of: id).contains(AgentBridgeFeature.merge.rawValue) }

    func showsDraft(_ id: String) -> Bool {
        guard let conversation = directory.conversations.first(where: { $0.id == id }), let (source, _) = host(of: conversation) else { return false }
        return shownWithDraft[Self.slot(source.kind.id, conversation.host?.instance)] == id
    }

    private func register(_ hello: AgentEvent.Hello) {
        discardRenameOnGap(hello)
        let isHost = hosts.contains { $0.kind.id == hello.agent }
        if let earlier = connectors[hello.instance]?.session, earlier != hello.session {
            sessionInstances[earlier]?.removeAll { $0 == hello.instance }
        }
        connectors[hello.instance] = Connector(
            session: hello.session, isHost: isHost, features: Set(hello.features), codeVersion: isHost ? nil : hello.codeVersion,
            connection: hello.connection ?? "")
        let replaced = (sessionInstances[hello.session] ?? []).filter { $0 != hello.instance && connectors[$0]?.isHost == isHost }
        for instance in replaced { connectors[instance] = nil }
        sessionInstances[hello.session, default: []].removeAll { $0 == hello.instance || replaced.contains($0) }
        sessionInstances[hello.session, default: []].append(hello.instance)
    }

    private func holder(of session: String) -> String? {
        let known = sessionInstances[session] ?? []
        if let plugin = plugin(of: session), liveInstance(plugin) { return plugin }
        return known.last { connectors[$0]?.isHost == false && liveInstance($0) } ?? known.last
    }

    private func plugin(of session: String) -> String? {
        sessionInstances[session]?.last { connectors[$0]?.isHost == true }
    }

    private func features(of session: String) -> Set<String> {
        holder(of: session).flatMap { connectors[$0]?.features } ?? []
    }

    private func hasHostPlugin(_ session: String) -> Bool { plugin(of: session) != nil }

    private func pluginHolds(_ session: String) -> Bool { plugin(of: session).map { liveInstance($0) } ?? false }

    private func pluginFeatures(of session: String) -> Set<String> {
        plugin(of: session).flatMap { connectors[$0]?.features } ?? []
    }

    private func pluginHeld(_ sessions: some Collection<String>) -> Set<String> {
        let plugins = sessions.reduce(into: [String: String]()) { found, session in found[session] = plugin(of: session) }
        guard !plugins.isEmpty else { return [] }
        let instances = Set(plugins.values)
        let live = if let liveness, instances.isSubset(of: liveness.asked.instances) {
            liveness.live.instances
        } else {
            transport.liveness(sessions: [], instances: instances).instances
        }
        return Set(plugins.filter { live.contains($0.value) }.keys)
    }

    private func pluginState(_ session: String) -> String {
        guard hasHostPlugin(session) else { return "no plugin has said hello for it" }
        guard pluginHolds(session) else { return "its plugin is not connected" }
        return pluginFeatures(of: session).contains(AgentBridgeFeature.merge.rawValue) ? "its plugin holds it and joins drafts" : "its plugin holds it but does not join drafts"
    }

    private func send(_ command: AgentCommand, to session: String, via holder: String? = nil) {
        let holder = holder ?? self.holder(of: session)
        transport.enqueue(command, for: session, instance: holder.flatMap { liveInstance($0) ? $0 : nil })
    }

    private func joinDraft(_ text: String, in id: String) async -> HostJoin {
        let wire = makeId()
        let wait = receiptTimeout
        return await pending.wait(
            for: wire, in: id, timeout: wait, timedOut: HostJoin.unknown,
            cancelled: .ends(uncollected: .withdrawn(.cancelled), collected: .unknown),
            disconnected: .ends(uncollected: .withdrawn(.disconnected), collected: .unknown),
            send: { send(.submit(id: wire, expectedSession: id, text: text, expiresAt: deadline(after: wait), merge: true), to: id) }
        ) { event in
            switch event {
            case .submitted: .sent
            case .refused(_, let reason, _): Self.hostJoin(refusal: reason)
            case .undelivered(_, _, let mayHaveArrived, _): mayHaveArrived ? .unknown : .empty
            default: nil
            }
        }
    }

    private static let unclearRefusal = "unclear"

    private static func hostJoin(refusal: String) -> HostJoin {
        switch refusal {
        case unclearRefusal: .unknown
        case "draft": .kept(.composing)
        case "added": .kept(.inPromptBox(.besideText))
        default: .empty
        }
    }

    func promptBoxReady(_ request: String, in conversation: String) async -> Bool {
        guard let wire = filledWires.removeValue(forKey: request) else { return false }
        let check = makeId()
        let wait = promptBoxCheckWait
        return await pending.wait(
            for: check, in: conversation, timeout: wait, timedOut: false, cancelled: .ends(false), disconnected: .ends(false),
            send: { send(.check(id: check, expectedSession: conversation, request: wire, expiresAt: deadline(after: wait)), to: conversation) }
        ) { event in
            switch event {
            case .checked(_, _, let report): report.promptBox == "ready"
            case .refused, .undelivered: false
            default: nil
            }
        }
    }

    func followSteer(of conversation: String, for request: String, text: String) {
        guard !takenIn.contains(request) else { return }
        let prompt = AgentPromptDigest.of(text)
        if let index = absorbed[conversation]?.firstIndex(where: { $0.prompt == prompt }),
           let early = absorbed[conversation]?.remove(at: index) {
            follow(early.turn, of: conversation, for: request, stamp: early.stamp)
            return
        }
        steersWaiting[conversation] = Array((steersWaiting[conversation, default: []] + [WaitingSteer(request: request, prompt: prompt)]).suffix(Self.steeredLimit))
    }

    private func takeWaitingSteer(_ prompt: String, in conversation: String) -> WaitingSteer? {
        guard let index = steersWaiting[conversation]?.firstIndex(where: { $0.prompt == prompt }) else { return nil }
        return steersWaiting[conversation]?.remove(at: index)
    }

    private func request(sentAs wire: String, to conversation: String) -> String? {
        if let held = steered.first(where: { $0.wire == wire && $0.conversation == conversation }) { return held.request }
        if let (id, _) = requests.first(where: { $0.value.wire == wire && $0.value.message.conversation == conversation }) { return id }
        return filledWires.first { $0.value == wire }?.key
    }

    private func handOff(_ message: AgentOutbox.Message, handle: String, box: Bool = false, merge: Bool = false) {
        attempts += 1
        let attempt = attempts
        var entry = Request(message: message, handle: handle, attempt: attempt, retry: retries.removeValue(forKey: message.id) ?? 0, box: box)
        entry.keepsRecords = Set((sessionInstances[message.conversation] ?? []).filter { connectors[$0]?.features.contains(AgentBridgeFeature.checkOnReturn.rawValue) == true })
        requests[message.id] = entry
        remember(asked: message.text, for: message.id, in: message.conversation)
        startTrace(message.id, in: message.conversation)
        handingOff[message.conversation] = message.id
        send(
            .submit(
                id: entry.wire, expectedSession: message.conversation, text: message.text,
                expectedPrompts: prompts[message.conversation], expiresAt: deadline(after: handOffLimit),
                images: takesImages(message.conversation) ? message.images : [], box: box, merge: merge),
            to: message.conversation)
        let (timeout, limit, sleep) = (receiptTimeout, handOffLimit, handOffSleep)
        scheduleReceiptTimeout { [weak self] in
            try? await sleep(timeout)
            guard self?.requests[message.id]?.attempt == attempt else { return }
            self?.doubt(message.id)
        }
        Task { [weak self] in
            try? await sleep(limit)
            self?.expire(message.id, attempt: attempt)
        }
    }

    private func keepWaiting(_ request: String, follows: Bool) {
        guard let entry = requests[request], entry.phase == .handing else { return }
        requests[request]?.phase = .waiting
        noteUnconfirmed(request, entry, follows: follows)
        report(.waiting(entry.handle, busy: runs(entry.message.conversation)), for: request, in: entry.message.conversation)
    }

    private func stillHanded(_ request: String) {
        guard let entry = requests[request], entry.phase == .inDoubt, handingOff[entry.message.conversation] == request else { return }
        requests[request]?.phase = .waiting
        report(.waiting(entry.handle, busy: runs(entry.message.conversation)), for: request, in: entry.message.conversation)
    }

    private func inDoubt(_ request: String, follows: Bool) {
        guard let entry = requests[request], entry.phase != .inDoubt else { return }
        requests[request]?.phase = .inDoubt
        if entry.phase == .handing { noteUnconfirmed(request, entry, follows: follows) }
        report(.uncertain(entry.handle), for: request, in: entry.message.conversation)
    }

    private func noteUnconfirmed(_ request: String, _ entry: Request, follows: Bool) {
        trace(request) { $0.doubted = now() }
        if let fact = deliveryFact(of: request) { Log.agents.notice("delivery not confirmed: \(fact.value, privacy: .public)") }
        switch entry.turnDuringHandOff {
        case .started(let turn, let prompt)? where follows && Self.carries(prompt, entry):
            follow(turn, of: entry.message.conversation, for: request, stamp: Self.opening)
        case .started(let turn, nil)? where follows: requests[request]?.awaitedTurn = .inputOf(turn)
        case nil where follows: requests[request]?.awaitedTurn = .next
        default: break
        }
    }

    private func followAwaiting(_ turn: String, of session: String, prompt: String?, awaited: AwaitedTurn) {
        guard let (request, _) = requests.first(where: {
            $0.value.message.conversation == session && $0.value.awaitedTurn == awaited && Self.carries(prompt, $0.value)
        }) else { return }
        requests[request]?.awaitedTurn = nil
        follow(turn, of: session, for: request, stamp: Self.opening)
    }

    private func stopAwaitingInput(in session: String, except turn: String? = nil) {
        for (id, entry) in requests where entry.message.conversation == session {
            if case .inputOf(let awaited)? = entry.awaitedTurn, awaited != turn { requests[id]?.awaitedTurn = nil }
        }
    }

    private static func carries(_ prompt: String?, _ entry: Request) -> Bool {
        prompt.map { $0 == AgentPromptDigest.of(entry.message.text) } ?? false
    }

    private func fail(_ request: String, _ receipt: AgentReceipt) {
        clearHandOff(request)
        stopFollowing(request)
        settle(request, receipt)
        releaseHeld()
    }

    private func expire(_ request: String, attempt: Int) {
        guard let entry = requests[request], entry.attempt == attempt else { return }
        if entry.phase != .inDoubt, transport.withdraw(entry.wire) { return fail(request, .notSent(entry.handle, reason: .expired)) }
        inDoubt(request, follows: false)
        clearHandOff(request)
        stopFollowing(request)
        releaseHeld()
        let (limit, sleep) = (handOffLimit, handOffSleep)
        Task { [weak self] in
            try? await sleep(limit)
            guard self?.requests[request]?.attempt == attempt else { return }
            self?.releaseHandOff(request)
        }
    }

    private func releaseHandOff(_ request: String) {
        guard let entry = requests.removeValue(forKey: request) else { return }
        if handingOff[entry.message.conversation] == request { handingOff[entry.message.conversation] = nil }
        onForget?(request)
        releaseHeld()
    }

    private func deadline(after duration: Duration) -> Date {
        now().addingTimeInterval(TimeInterval(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
    }

    private func stopFollowing(_ request: String) {
        guard let entry = requests[request] else { return }
        requests[request]?.awaitedTurn = nil
        let conversation = entry.message.conversation
        guard awaitedRequests[conversation] == request else { return }
        trace(request) { $0.followedTurn = nil }
        if requested.contains(conversation) { awaitedRequests[conversation] = nil } else { stopAwaiting(conversation) }
    }

    private func local(_ event: AgentEvent) -> AgentEvent? {
        func request(_ wire: String) -> String? {
            if let match = requests.first(where: { $0.value.wire == wire }) { return match.key }
            return requests[wire] == nil ? wire : nil
        }
        switch event {
        case .submitted(let wire, let turn, let report):
            return request(wire).map { .submitted(request: $0, turn: turn, report: report) }
        case .checked(let wire, let check, let report):
            return request(wire).map { .checked(request: $0, check: check, report: report) }
        case .refused(let wire, let reason, let detail):
            return request(wire).map { .refused(request: $0, reason: reason, detail: detail) }
        case .undelivered(let wire, let reason, let handedOff, let instance):
            return request(wire).map { .undelivered(request: $0, reason: reason, handedOff: handedOff, instance: instance) }
        default:
            return event
        }
    }

    private func clearHandOff(_ request: String) {
        guard let conversation = requests[request]?.message.conversation, handingOff[conversation] == request else { return }
        handingOff[conversation] = nil
    }

    private func settle(_ request: String, _ receipt: AgentReceipt) {
        guard let entry = requests.removeValue(forKey: request) else { return }
        report(receipt, for: request, in: entry.message.conversation)
    }

    private func report(_ receipt: AgentReceipt, for request: String, in conversation: String) {
        if let waiter = waiters.removeValue(forKey: request) {
            waiter.resume(returning: receipt)
        } else {
            notice(receipt, request: request, in: conversation)
        }
    }

    private func releaseHeld() {
        for release in outbox.release(state: state(of:), canSteer: steers, keeping: { self.hubQueue(for: $0.conversation) != nil }) {
            let handle = handle(of: release.message.conversation)
            if hubQueue(for: release.message.conversation) != nil {
                let message = release.message
                switch release.decision {
                case .handOff, .enterPromptBox:
                    Task { [weak self] in
                        guard let self, !self.stopped else { return }
                        let receipt = await self.deliver(
                            message.text, to: message.conversation, request: message.id, images: message.images, released: true, since: message.since)
                        guard !self.stopped else { return }
                        if case .queued = receipt { return }
                        self.report(receipt, for: message.id, in: message.conversation)
                        self.releaseHeld()
                    }
                case .needsReview(let reason):
                    report(.kept(handle ?? "", reason: Self.kept(reason)), for: message.id, in: message.conversation)
                case .disconnected:
                    report(.notSent(handle, reason: .conversationEnded), for: message.id, in: message.conversation)
                case .queue:
                    break
                }
                continue
            }
            switch release.decision {
            case .handOff where !holds(release.message), .enterPromptBox where !holds(release.message):
                retries[release.message.id] = nil
                report(.notSent(handle, reason: .disconnected), for: release.message.id, in: release.message.conversation)
            case .handOff, .enterPromptBox:
                handOff(release.message, handle: handle ?? "")
            case .needsReview(let reason):
                retries[release.message.id] = nil
                report(.kept(handle ?? "", reason: Self.kept(reason)), for: release.message.id, in: release.message.conversation)
            case .disconnected:
                retries[release.message.id] = nil
                report(.notSent(handle, reason: notRunning(release.message.conversation)), for: release.message.id, in: release.message.conversation)
            case .queue:
                break
            }
        }
    }

    private func releaseAgain(_ conversation: String, after wait: Duration) {
        guard retryWaiting.insert(conversation).inserted else { return }
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self else { return }
            self.retryWaiting.remove(conversation)
            if !self.stopped { self.releaseHeld() }
        }
    }

    private func hubQueue(for conversation: String) -> HostDiscovery? {
        if let known = (directory.conversations + disconnected).first(where: { $0.id == conversation }) {
            guard let location = known.host, let source = hosts.first(where: { $0.kind.id == location.host }),
                  source.host.queuesInHub, source.host.deliveryRoute(at: location) == .host
            else { return nil }
            return source
        }
        let agent = AgentSessionID.agent(of: conversation)
        return hosts.first { $0.kind.id == agent && $0.host.queuesInHub }
    }

    private func confirmLater(
        _ request: String, handle: String, in id: String, through source: HostDiscovery, at location: AgentHostLocation, following: Bool,
        since: Int
    ) {
        let delay = hostConfirmDelay
        let stillUncertain = { [weak self] in
            guard let self, self.holds(id, since: since) else { return false }
            return !following || self.uncertainHosted[request] != nil
        }
        Task { [weak self, weak source] in
            try? await Task.sleep(for: delay)
            guard let source, self?.stopped == false, stillUncertain(), await source.host.confirm(request: request, at: location) == true,
                  let self, !self.stopped, stillUncertain()
            else { return }
            self.uncertainHosted[request] = nil
            self.notice(.sent(handle), request: request, in: id)
        }
    }

    private static func kept(_ reason: AgentDeliveryDecision.ReviewReason) -> AgentReceipt.KeptReason {
        switch reason {
        case .typedSince: .typedSince
        case .interrupted: .interrupted
        case .connectionGap: .connectionGap
        }
    }

    func typedCount(_ session: String) -> Int { typedCounts[session] ?? 0 }

    func takesImages(_ session: String) -> Bool {
        if let conversation = directory.conversations.first(where: { $0.id == session }), let (source, _) = deliveringHost(of: conversation) {
            return source.host.takesImages
        }
        return features(of: session).contains(AgentBridgeFeature.images.rawValue)
    }

    static func filled(handle: String, features: Set<String>?) -> AgentReceipt {
        features?.contains(AgentBridgeFeature.fill.rawValue) == true ? .kept(handle, reason: .inPromptBox(.afterStop)) : .notSent(handle, reason: .stopped)
    }

    private static func notSent(_ reason: String) -> AgentReceipt.NotSentReason {
        if reason == "sessionChanged" { return .conversationChanged }
        if reason == "stopped" { return .stopped }
        if reason == "expired" { return .expired }
        if reason == "disconnected" { return .disconnected }
        return .refused(reason)
    }
}

@MainActor
final class AgentRuntime {
    private final class HubBox: @unchecked Sendable { weak var hub: AgentHub? }

    let hub: AgentHub
    private let server: AgentBridgeServer
    private var pace: Task<Void, Never>?
    private var watcher: FolderWatcher?
    private var exits: ProcessExitWatcher?
    private var stopped = false
    var settingsOpen = false {
        didSet {
            guard settingsOpen != oldValue else { return }
            if settingsOpen {
                Task { @MainActor [weak self] in await self?.look() }
            } else {
                schedule()
            }
        }
    }

    static func pace(settingsOpen: Bool) -> Duration? {
        settingsOpen ? .seconds(1) : nil
    }

    static func places(surfaces: ResolvedSurfaces, sources: [any AgentPlaceReading]) -> CombinedPlaceReader {
        CombinedPlaceReader(readers: sources + [TerminalPlaceReader(surfaces: surfaces)])
    }

    nonisolated static func reports(
        hosts: [AgentHostIntegration], setups: ConnectorSetupRegistry
    ) -> @Sendable (_ agent: String, _ installation: String, _ body: Data) -> AgentBridgeServer.Report {
        let decoders = Dictionary(hosts.compactMap { host in host.report.map { (host.kind.id, $0) } }, uniquingKeysWith: { first, _ in first })
        return { agent, installation, body in
            guard let decode = decoders[agent],
                  let folder = setups.setups?.enrolled(agent: agent).first(where: { $0.installation == installation })?.folder
            else { return .refused }
            return decode(body, folder).map(AgentBridgeServer.Report.events) ?? .malformed
        }
    }

    static func bridgeDirectory(supportDir: URL) -> URL {
        supportDir.appendingPathComponent("agents", isDirectory: true)
    }

    init(
        supportDir: URL, surfaces: ResolvedSurfaces, placeSources: [any AgentPlaceReading], discovery: [any AgentDiscovery],
        setups: ConnectorSetupRegistry, legacyAgent: String, hosts: [AgentHostIntegration] = [], addresses: [AgentNativeAddress] = [],
        hostAllowed: @escaping @MainActor (String) -> Bool
    ) throws {
        let directory = Self.bridgeDirectory(supportDir: supportDir)
        let token = try AgentBridgeToken.loadOrCreate(in: directory)
        let box = HubBox()
        let inbox = AgentEventInbox { box.hub?.handle($0) }
        let exclusions = AgentExclusions(nil)
        server = AgentBridgeServer(
            directory: directory, token: token,
            admits: { setups.admits(agent: $0, installation: $1) },
            excludes: { exclusions.excludes($0) },
            onHello: { hello, done in
                Task { @MainActor in
                    let filed = box.hub?.filing(for: hello)
                    var greeted = hello
                    if let filed { greeted.session = filed }
                    box.hub?.prepare(for: greeted)
                    done(filed)
                }
            },
            onNotify: { event, answer in
                Task { @MainActor in
                    inbox.drain()
                    guard case .notify(let session, let turn, let on) = event else { return answer(false) }
                    answer(box.hub?.notify(session: session, turn: turn, on: on) ?? false)
                }
            },
            onReport: Self.reports(hosts: hosts, setups: setups)
        ) { event in
            inbox.add(event)
        }
        hub = AgentHub(
            transport: server, discovery: discovery,
            names: AgentNameStore(directory: directory, legacyAgent: legacyAgent),
            focus: AgentTerminalFocus(
                plan: AgentTerminalFocus.plan(surfaces), connector: { session, definition in await box.hub?.focusInPlace(session, definition: definition) ?? .notFound },
                noun: AgentTerminalFocus.noun(surfaces)),
            front: AgentFront(surfaces: surfaces), glance: AgentFront.confirmingWithoutAsking(surfaces), exclusions: exclusions,
            places: Self.places(surfaces: surfaces, sources: placeSources),
            hosts: hosts.map { $0.bound(to: setups, surfaces: surfaces) }, addresses: addresses, hostAllowed: hostAllowed,
            processEnvironment: { pid, keys in SystemTerminalFacts.arguments(of: pid, keeping: keys)?.environment ?? [:] },
            processParent: { SystemTerminalFacts.parent(of: $0) })
        box.hub = hub
        hub.drainEvents = { inbox.drain() }
        hub.connectorEnrolled = { !(setups.setups?.enrolled(agent: $0).isEmpty ?? true) }
        let exits = ProcessExitWatcher { [weak hub] in
            Task { @MainActor in
                guard let hub else { return }
                await hub.rescan(rereadingTitles: false, agents: hub.processAgents)
            }
        }
        self.exits = exits
        hub.onProcesses = { [weak exits] in exits?.watch($0) }
        server.onHangUp { agents in Task { @MainActor in await box.hub?.hungUp(agents: agents) } }
        try server.start()
        hub.onScanned = { [weak self] in self?.scanned() }
        Task { @MainActor [weak self] in await self?.hub.rescan() }
    }

    private func scanned() {
        watch(hub.watchedFolders)
        schedule()
    }

    private func schedule() {
        pace?.cancel()
        pace = nil
        guard !stopped, let delay = Self.pace(settingsOpen: settingsOpen) else { return }
        pace = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.look()
        }
    }

    private func look() async {
        hub.tickPlaces(settingsOpen: settingsOpen)
        await hub.rescan(rereadingTitles: false, wantingHosts: settingsOpen)
    }

    private func watch(_ folders: [URL]) {
        guard folders != watcher?.folders ?? [] else { return }
        watcher = FolderWatcher(folders: folders) { [weak hub] in
            Task { @MainActor in
                guard let hub else { return }
                await hub.rescan(rereadingTitles: false, agents: hub.watchingAgents)
            }
        }
    }

    func retire(installation: String) {
        server.retire(installation: installation)
        hub.retire(installation: installation)
    }

    func stop() {
        stopped = true
        pace?.cancel()
        pace = nil
        watcher = nil
        exits = nil
        hub.stop()
        server.stop()
    }
}

