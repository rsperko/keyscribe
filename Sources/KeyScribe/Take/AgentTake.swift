import AppKit
import Foundation
import KeyScribeKit

struct AgentSnapshot {
    let names: [String: String]
    let conversations: [AgentConversation]
    let namesAvailable: Bool
    let disconnected: [String: String]
    let former: [String: String]
    let shared: [String: AgentRecipient.SharedName]
    private(set) var natives: AgentNativeRoster
    private(set) var addressable: [String: String] = [:]
    private(set) var sharedNames: [String: AgentRecipient.SharedName] = [:]
    private(set) var spokenNames: [String] = []
    private(set) var afterVerbNames: [String] = []
    var rows: [String] { conversations.map(\.id) }

    init(
        names: [String: String], conversations: [AgentConversation], namesAvailable: Bool = true,
        disconnected: [String: String] = [:], former: [String: String] = [:], shared: [String: AgentRecipient.SharedName] = [:],
        natives: AgentNativeRoster = AgentNativeRoster()
    ) {
        self.names = names
        self.conversations = conversations
        self.namesAvailable = namesAvailable
        self.disconnected = disconnected
        self.former = former
        self.shared = shared
        self.natives = natives
        settle(late: [:], lateShared: [:])
    }

    mutating func addLate(names late: [String: String], shared lateShared: [String: AgentRecipient.SharedName], natives lateNatives: AgentNativeRoster) {
        natives = natives.addingLate(lateNatives)
        settle(late: late, lateShared: lateShared)
    }

    private mutating func settle(late: [String: String], lateShared: [String: AgentRecipient.SharedName]) {
        let frozen = names.merging(disconnected) { kept, _ in kept }.merging(former) { kept, _ in kept }
        (addressable, sharedNames) = AgentRecipient.addingLate(late, sharing: lateShared, to: frozen, sharing: shared)
        spokenNames = AgentRecipient.spokenNames(addressable, shared: sharedNames)
        afterVerbNames = AgentRecipient.afterVerbNames(sharedNames)
    }

    var addresses: AgentAddress.Names { AgentAddress.Names(names: spokenNames, afterVerb: afterVerbNames) }
}

struct AgentFrontReader: Equatable {
    var fresh = false
    var readable = false
    var reading = false
    var again = false
    var copy: String?
    var read: Read = .answered
    var named: String?
    var unfocused = false
    var traces: [FrontReadTrace] = []
    var capturedTrace: Int?

    var shownTrace: FrontReadTrace? {
        traces.last { $0.answeredConversation } ?? traces.last
    }

    enum Read: Equatable {
        case out
        case silent
        case neverAsked(bundle: String, name: String)
        case answered
    }
}

struct CapturedFocus: Equatable {
    enum Source: Equatable {
        case read(again: Bool)
        case report
    }

    let id: String
    let readAt: UInt64
    var app: FrontApp?
    var source: Source = .read(again: false)
}

@MainActor
protocol AgentTakeHost: AnyObject {
    var agents: AgentHub? { get }
    var spokenUpdates: SpokenResultOutput? { get }
    var lastHeardReply: (entry: String?, conversation: String)? { get }
    var agentsEnabled: Bool { get }
    var isBusy: Bool { get }
    var takeIdentity: (any AnyObject & Sendable)? { get }
    var usageTake: UUID? { get }
    func noteAgentDelivery(_ delivery: UsageAgentDelivery, agent: ConfigRef?)
    var takeMode: Mode? { get }
    var eligibleModes: [Mode]? { get }
    var takePlan: ResolvedConfig { get }
    var captureOrigin: VoiceCommandOrigin? { get }
    var captureForeignWindow: String? { get }
    var captureWasLost: Bool { get }
    var stoppedAtLimit: Bool { get }
    var limitPhrase: String { get }
    var voiceCommandStopsAtPress: Int? { get }
    var spokenEdits: String? { get set }
    var agentSnapshot: AgentSnapshot? { get set }
    var agentFocus: CapturedFocus? { get set }
    var agentNewConversation: CapturedFocus? { get set }
    var agentFocusUnconfirmed: Bool { get set }
    var agentHostCopyNotReady: AgentHub.HostCopyNotReady? { get set }
    var agentPaneProblem: String? { get set }
    var takePressedAt: DispatchTime? { get }
    var agentFrontTask: Task<Void, Never>? { get set }
    var agentFrontCutoff: ContinuousClock.Instant? { get }
    var agentFrontReader: AgentFrontReader { get set }
    var takeReleasedAt: DispatchTime? { get }
    func noteAgentDestination(_ id: String, facts: [HistoryEntry.Fact])
    var agentSendSince: Int? { get }
    func redrawRecordingHUD()
    func lease(for feature: Feature?, stopsAtPress: Int?) -> TakeLease
    func rememberResult(_ text: String)
    func dictationPipeline(for mode: Mode?, willRewrite: Bool) -> Pipeline
    func rewriteAndDeliver(_ routed: PhaseBResult, mode: Mode, to id: String, facts: [HistoryEntry.Fact], heard: String) async
    func clearRewriteEscapeHatch()
    func finishError(_ message: String, action: HUDErrorAction?, failure: UsageFailure)
    func finishNoSpeech()
    func finishCommandCaptureLost()
    func finishTruncatedCapture(transcript: String)
    func cancelQuietly()
    func finishAgent(
        state: HUDState, outcome: DictationOutcome, heard: String, body: String, transformed: String?,
        rewrite: RewriteDetails?, transitioned: Bool, hideAfter: Double?, summary: String?,
        recorded: String?, facts: [HistoryEntry.Fact], onRecorded: ((HistoryEntry) -> Void)?
    ) -> Bool
}

@MainActor
final class AgentTake {
    private let hud: HUDChannel
    private let output: AgentOutput
    private let voiceCommands: VoiceCommandRunning
    private let submitKey: (Mode.Submit) async -> Void
    private let snapshotAsync: @MainActor () async -> TargetSnapshot
    private let agentClipboard: AgentClipboard
    weak var host: AgentTakeHost?

    private(set) var receiptCount = 0
    private(set) var lastReceipt: AgentReceipt?
    private(set) var lastRecipient: ScriptedTakeRecipient?

    private func note(_ receipt: AgentReceipt, for conversation: String, agent: String?, request: String) {
        if let host, host.usageTake != nil {
            let kinds = host.agents?.registeredKinds ?? []
            let kind = agent.map { name in ConfigRef(kinds.first { $0.id == name }, among: kinds) }
            host.noteAgentDelivery(UsageAgentDelivery(receipt), agent: kind)
        }
        receiptCount += 1
        lastReceipt = receipt
        lastRecipient = ScriptedTakeRecipient(conversation: conversation, agent: agent, request: request)
    }

    private(set) var actedCount = 0
    private(set) var lastActedOn: ScriptedTakeRecipient?

    private func noteActed(on conversation: String) {
        actedCount += 1
        lastActedOn = ScriptedTakeRecipient(conversation: conversation, agent: runningAgent(of: conversation), request: nil)
    }

    private func runningAgent(of conversation: String) -> String? {
        host?.agents?.directory.conversations.first { $0.id == conversation }?.runningAgent
    }
    struct Timing: Sendable {
        let now: @Sendable () -> ContinuousClock.Instant
        let sleepUntil: @Sendable (ContinuousClock.Instant) async throws -> Void
    }

    private let timing: Timing?
    var now: ContinuousClock.Instant { timing?.now() ?? ContinuousClock.now }

    private func sleep(for duration: Duration) async throws {
        try await Self.sleep(for: duration, timing: timing)
    }

    private static func sleep(for duration: Duration, timing: Timing?) async throws {
        if let timing { try await timing.sleepUntil(timing.now() + duration) }
        else { try await Task.sleep(for: duration) }
    }

    private func waitsFrom(_ start: ContinuousClock.Instant) -> (@Sendable (Duration) async throws -> Void)? {
        guard let timing else { return nil }
        return { try await timing.sleepUntil(start + $0) }
    }

    static let readingGrace: Duration = .seconds(1)
    static let holdLimit: Duration = .seconds(6)
    var frontReadingGrace = AgentTake.readingGrace
    var frontHoldLimit = AgentTake.holdLimit
    var frontAnswerLimit: Duration = .seconds(60)
    var hostRereadInterval: Duration = .milliseconds(250)
    var placeNamesGrace: Duration = .seconds(1)
    var promptBoxConfirmation: Duration = .seconds(2)
    var frontApp: @MainActor () -> FrontApp? = { AgentFront.frontmost() }
    var appName: @MainActor (Int32) -> String? = { NSRunningApplication(processIdentifier: $0)?.localizedName }
    var windowOwner: @MainActor (String) -> Int32? = { AXWindowID.owner(of: $0) }
    var inputAfter: @MainActor (UInt64) -> Bool? = { UserInput.any(after: $0) }

    init(
        hud: HUDChannel, output: AgentOutput, voiceCommands: VoiceCommandRunning,
        submitKey: @escaping (Mode.Submit) async -> Void, snapshotAsync: @escaping @MainActor () async -> TargetSnapshot,
        agentClipboard: AgentClipboard, timing: Timing? = nil
    ) {
        self.timing = timing
        self.hud = hud
        self.output = output
        self.voiceCommands = voiceCommands
        self.submitKey = submitKey
        self.snapshotAsync = snapshotAsync
        self.agentClipboard = agentClipboard
    }

    func freezeConversations() {
        guard let host, let agents = host.agents, host.agentsEnabled,
              host.eligibleModes?.contains(where: { $0.output == .agent }) == true
        else { return }
        agents.drainEvents()
        agents.refresh()
        agents.readPlaces()
        let refresh = agents.startHostRefreshForPress()
        let snapshot = Self.snapshot(of: agents)
        host.agentSnapshot = snapshot
        guard host.takeMode?.output == .agent else { return }
        captureFocus(snapshot: snapshot, through: agents, refresh: refresh)
    }

    private static func snapshot(of agents: AgentHub) -> AgentSnapshot {
        let onScreen = agents.onScreen
        let hidden = agents.unnameable(onScreen: onScreen)
        let nameable = { (names: [String: String]) in hidden.isEmpty ? names : names.filter { !hidden.contains($0.value) } }
        let names = nameable(agents.names)
        let disconnected = nameable(agents.disconnectedNames)
        let former = nameable(agents.formerNames)
        return AgentSnapshot(
            names: names, conversations: agents.seenConversations(onScreen: onScreen),
            namesAvailable: agents.namesProblem == nil, disconnected: disconnected, former: former,
            shared: hidden.isEmpty ? agents.sharedNames : Self.shared(agents.sharedNames, keeping: names.merging(disconnected) { kept, _ in kept }),
            natives: agents.nativeRoster)
    }

    static func shared(_ shared: [String: AgentRecipient.SharedName], keeping names: [String: String]) -> [String: AgentRecipient.SharedName] {
        let kept = Set(names.keys.map(AgentHandles.matchKey))
        return shared.compactMapValues { place in
            var trimmed = place
            trimmed.names = place.names.filter { kept.contains(AgentHandles.matchKey($0)) }
            return trimmed.names.isEmpty ? nil : trimmed
        }
    }

    private func settlePlaceNames(_ agents: AgentHub) async -> Bool {
        if let reading = agents.placeTracker?.reading {
            _ = try? await runWithDeadline(
                seconds: DictationController.seconds(placeNamesGrace), waitToExpire: waitsFrom(now)) { await reading.value }
        }
        let ids = (host?.agentSnapshot?.conversations ?? agents.directory.conversations).map(\.id)
        return agents.placeTracker?.reading == nil && !agents.placesUnread(ids)
    }

    private func captureFocus(snapshot: AgentSnapshot, through agents: AgentHub, refresh: AgentHub.HostRefresh?) {
        guard let host, let identity = host.takeIdentity else { return }
        if host.captureOrigin?.pid == getpid() {
            host.agentPaneProblem = "\(Branding.appName)\u{2019}s own window is in front."
            return
        }
        let pressDeadline = now + frontReadingGrace
        host.agentFrontReader = AgentFrontReader(reading: true, read: .out, named: host.captureOrigin?.pid.flatMap(appName))
        host.agentFrontTask?.cancel()
        host.agentFrontTask = Task { @MainActor [weak self, weak host, weak agents] in
            defer { self?.readingEnded(identity, snapshot: snapshot) }
            guard var mark = agents?.hostReportMark(), let self else { return }
            var glanced = await agents?.terminalAnswerInFrontWithoutAsking() ?? .nothing
            guard let host, host.takeIdentity === identity, !Task.isCancelled, inTime(host) else { return }
            if case .neverAsked(let bundle, _) = glanced, bundle != host.captureOrigin?.bundleId { glanced = .unread }
            var shown = glanced.session
            if case .neverAsked(let bundle, let name) = glanced {
                host.agentFrontReader.read = .neverAsked(bundle: bundle, name: name)
            } else {
                host.agentFrontReader.read = glanced.isUnread ? .silent : .answered
            }
            if case .refused(let problem) = glanced {
                host.agentPaneProblem = problem
                return
            }
            var shownReportedAt: UInt64?
            var starts = false
            var notReady: AgentHub.HostCopyNotReady?
            var copySlot: String?
            var recovery: AgentHub.HostRecovery?
            var rereadEvery = hostRereadInterval
            var nextReread = now
            var shownPort: Int?
            var shownTrace: Int?
            var missedRead = false
            func take(_ check: AgentHub.HostFrontCheck, trace: Int?) {
                missedRead = check.shown == nil && check.notReady == nil && recovery != nil && notReady != nil
                if missedRead { return }
                shown = check.shown
                shownTrace = trace
                shownReportedAt = check.fresh ? nil : check.reportedAt
                shownPort = check.pagePort
                starts = check.starts
                notReady = check.notReady
                copySlot = check.copySlot
                recovery = recovery ?? check.recovery
            }
            @MainActor func readFront(_ agents: AgentHub, fresh: Bool) async -> Bool {
                let asking = DispatchTime.now().uptimeNanoseconds
                var reported: (@MainActor (AgentHub.HostFrontCheck) -> Void)?
                if fresh { host.agentFrontReader.read = .out }
                if fresh {
                    reported = { [weak self] early in
                        self?.takeReport(early, identity: identity, snapshot: snapshot)
                    }
                }
                let check = await agents.checkHostFront(fresh: fresh, answerWithin: frontAnswerLimit, reported: reported)
                guard host.takeIdentity === identity else { return false }
                let trace = noteTrace(check)
                guard !Task.isCancelled else {
                    if check.fresh, check.shown != nil { noteDrop(trace, "accept: the take stopped waiting for the read") }
                    return false
                }
                guard inTime(host) else {
                    if check.fresh, check.shown != nil { noteDrop(trace, "accept: the read landed after the release cutoff") }
                    return true
                }
                noteAnswer(check, terminal: glanced)
                guard check.fresh || inGrace(host) else { return true }
                if check.fresh { host.agentFrontReader.fresh = true }
                if check.fresh, let found = check.shown {
                    recovery = recovery ?? check.recovery
                    if let recovery, !recovery.admits(found.id, onPort: check.pagePort) {
                        noteDrop(trace, "recovery: the restarted copy shows another conversation than its page last named")
                        host.agentHostCopyNotReady = .cameBackUnconfirmed(recovery.name)
                        return true
                    }
                    accept(check, askedAt: asking, snapshot: snapshot, reread: false, trace: trace)
                    return true
                }
                if check.fresh, !check.unanswered, let app = check.app, inOriginWindow(app), answerCounts(askedAt: asking, host) {
                    dropReport(host)
                }
                if check.fresh, check.notReady != nil, let app = check.app, !inOriginWindow(app) { noteWindowChanged(trace) }
                take(check, trace: trace)
                if host.agentFrontReader.fresh, !check.fresh { shown = nil }
                return false
            }
            if shown == nil, let agents, await readFront(agents, fresh: true) { return }
            @MainActor func waitsUntil(_ host: AgentTakeHost) -> ContinuousClock.Instant? {
                host.agentFrontCutoff ?? (recovery == nil ? pressDeadline : nil)
            }
            @MainActor func stillWaiting(_ host: AgentTakeHost) -> Bool {
                waitsUntil(host).map { now < $0 } ?? true
            }
            while shown == nil, !Task.isCancelled, host.takeIdentity === identity, let agents, stillWaiting(host) {
                if host.agentFrontReader.again, mayRereadFront(host) {
                    host.agentFrontReader.again = false
                    if await readFront(agents, fresh: true) { return }
                    continue
                }
                let refreshing = !agents.hostsRefreshed(refresh)
                guard notReady != nil || refreshing || recovery != nil else { break }
                if let notReady { host.agentHostCopyNotReady = notReady }
                let polling = recovery != nil && notReady.map { if case .notAnswering = $0 { true } else { false } } == true
                if let recovery, polling, now >= nextReread {
                    agents.reread(host: recovery.host)
                    nextReread = now + rereadEvery
                    rereadEvery = min(rereadEvery * 2, frontReadingGrace)
                }
                var until = waitsUntil(host) ?? now + frontReadingGrace
                if polling { until = min(until, nextReread) }
                if missedRead { until = min(until, now + hostRereadInterval) }
                let woke = await agents.nextHostReport(
                    since: mark, watching: copySlot, awaitingRefresh: refreshing, wakesOnInput: true, before: until, timing: timing)
                guard woke || (!agents.stopped && !Task.isCancelled && stillWaiting(host)) else { break }
                if polling, agents.copyReported(copySlot, since: mark) { nextReread = now }
                mark = agents.hostReportMark()
                if host.agentFrontReader.again, mayRereadFront(host) { continue }
                if await readFront(agents, fresh: host.agentFrontReader.fresh) { return }
                if shown != nil { host.agentHostCopyNotReady = nil }
            }
            if shown == nil, !Task.isCancelled, host.takeIdentity === identity, inTime(host) {
                if notReady == nil { host.agentHostCopyNotReady = nil }
                if let notReady {
                    host.agentHostCopyNotReady = notReady
                } else if let pane = await agents?.paneProblemWithoutAsking(), !Task.isCancelled, host.takeIdentity === identity {
                    host.agentPaneProblem = pane
                }
                return
            }
            if let recovery, let shown, !recovery.admits(shown.id, onPort: shownPort), !Task.isCancelled, host.takeIdentity === identity {
                noteDrop(shownTrace, "recovery: the restarted copy shows another conversation than its page last named")
                host.agentHostCopyNotReady = .cameBackUnconfirmed(recovery.name)
                return
            }
            guard let shown, let agents, !Task.isCancelled,
                  host.takeIdentity === identity, inGrace(host),
                  let pressed = host.takePressedAt?.uptimeNanoseconds
            else { return }
            if let rejected = rejection(of: shown, starts: starts, snapshot: snapshot, through: agents) {
                noteNotAdmitted(shown, rejected, trace: shownTrace)
                return
            }
            if let reportedAt = shownReportedAt {
                if reportStands(reportedAt, host) { capture(shown, starts: starts, source: .report, readAt: reportedAt) }
                return
            }
            switch inputAfter(pressed) {
            case false?:
                capture(shown, starts: starts, source: .read(again: false), trace: shownTrace)
            case nil:
                noteDrop(shownTrace, "accept: input after the read could not be observed")
                host.agentFocusUnconfirmed = true
            case true?:
                noteDrop(shownTrace, "accept: input after the press")
            }
        }
    }

    private func takeReport(_ check: AgentHub.HostFrontCheck, identity: any AnyObject & Sendable, snapshot: AgentSnapshot) {
        guard let host, host.takeIdentity === identity, let agents = host.agents, host.agentFrontReader.reading else { return }
        if let copy = check.copySlot { host.agentFrontReader.copy = copy }
        if let name = check.copyName { host.agentFrontReader.named = name }
        if check.readsFront { host.agentFrontReader.readable = true }
        if check.pageUnfocused { host.agentFrontReader.unfocused = true }
        guard !host.agentFrontReader.fresh, inGrace(host) else { return }
        guard host.agentFocus == nil, host.agentNewConversation == nil, let shown = check.shown, let reportedAt = check.reportedAt,
              reportStands(reportedAt, host), rejection(of: shown, starts: check.starts, snapshot: snapshot, through: agents) == nil
        else { return }
        capture(shown, starts: check.starts, source: .report, readAt: reportedAt)
    }

    private func noteAnswer(_ check: AgentHub.HostFrontCheck, terminal: FrontAnswer) {
        guard let host else { return }
        if let name = check.copyName { host.agentFrontReader.named = name }
        if check.readsFront { host.agentFrontReader.readable = true }
        let terminalSilent = terminal.isUnread && check.shown == nil && check.notReady == nil && check.copyName == nil
        if case .neverAsked(let bundle, let name) = terminal, terminalSilent, !check.unanswered {
            host.agentFrontReader.read = .neverAsked(bundle: bundle, name: name)
            return
        }
        let unread = check.unanswered || terminalSilent
            || !check.fresh && check.readsFront && host.agentFrontReader.read == .silent
        host.agentFrontReader.read = unread ? .silent : .answered
    }

    private func answerCounts(askedAt: UInt64, _ host: AgentTakeHost) -> Bool {
        guard inTime(host) else { return false }
        if let released = inputBoundary(host), inputAfter(released) == true { return false }
        return inputAfter(askedAt) == false
    }

    private func reportStands(_ reportedAt: UInt64, _ host: AgentTakeHost) -> Bool {
        guard let pressed = host.takePressedAt?.uptimeNanoseconds else { return false }
        return inputAfter(min(reportedAt, pressed)) == false
    }

    private struct Rejection {
        var listed: Bool
        var directory: Bool
        var sameWindow: Bool
    }

    private func rejection(of shown: FrontSession, starts: Bool, snapshot: AgentSnapshot, through agents: AgentHub) -> Rejection? {
        let listed = starts || snapshot.rows.contains(shown.id) || snapshot.disconnected.values.contains(shown.id)
        let directory = agents.directory.conversation(id: shown.id)?.host != nil
        let sameWindow = host?.captureOrigin?.leaving(shown).session == shown.id
        return (listed || directory) && sameWindow ? nil : Rejection(listed: listed, directory: directory, sameWindow: sameWindow)
    }

    private func judgedReader(_ host: AgentTakeHost) -> AgentFrontReader {
        var reader = host.agentFrontReader
        if let pressed = host.takePressedAt?.uptimeNanoseconds {
            reader.traces = reader.traces.filter { ($0.askedAt ?? 0) >= pressed }
            let recorded = Set(reader.traces.compactMap(\.askedAt))
            let pending = (host.agents?.latestFrontReads ?? []).filter { ($0.askedAt ?? 0) >= pressed && !recorded.contains($0.askedAt ?? 0) }
            reader.traces += pending.sorted { ($0.askedAt ?? 0) < ($1.askedAt ?? 0) }.map { unjudged in
                var trace = timed(unjudged, host)
                if trace.dropped == nil { trace.dropped = "accept: the take ended before it judged the read" }
                return trace
            }
        }
        return reader
    }

    private func frontReadFacts(_ host: AgentTakeHost, nothingFocused: Bool) -> [HistoryEntry.Fact] {
        frontReadFacts(judgedReader(host), nothingFocused: nothingFocused)
    }

    private func frontReadFacts(_ reader: AgentFrontReader, nothingFocused: Bool) -> [HistoryEntry.Fact] {
        let dropped = reader.traces.last { $0.dropped != nil && $0.answeredConversation } ?? reader.traces.last { $0.dropped != nil }
        guard let trace = nothingFocused ? reader.shownTrace : dropped else { return [] }
        let count = reader.traces.count
        return trace.facts + (count > 1 ? [.init(label: FrontReadTrace.countLabel, value: "\(count)")] : [])
    }

    private func timed(_ trace: FrontReadTrace, _ host: AgentTakeHost) -> FrontReadTrace {
        var trace = trace
        if let pressed = host.takePressedAt?.uptimeNanoseconds, let asked = trace.askedAt {
            trace.sentAfterPressMs = asked >= pressed ? Int((asked - pressed) / 1_000_000) : -Int((pressed - asked) / 1_000_000)
        }
        return trace
    }

    private func noteTrace(_ check: AgentHub.HostFrontCheck) -> Int? {
        guard let host, let trace = check.trace else { return nil }
        host.agentFrontReader.traces.append(timed(trace, host))
        return host.agentFrontReader.traces.count - 1
    }

    private func noteDrop(_ trace: Int?, _ dropped: String) {
        guard let host, let trace, host.agentFrontReader.traces.indices.contains(trace),
              host.agentFrontReader.traces[trace].dropped == nil
        else { return }
        host.agentFrontReader.traces[trace].dropped = dropped
    }

    private func noteNotAdmitted(_ shown: FrontSession, _ rejected: Rejection, trace: Int?) {
        guard let host else { return }
        let origin = host.captureOrigin.map { "\($0.bundleId)/\($0.pid.map(String.init) ?? "any pid")/\(originWindow($0, host))" } ?? "none"
        let app = "\(shown.app.bundle)/\(shown.app.pid)/\(owned(shown.app.window) ?? "no window")"
        Log.agents.notice(
            "front read dropped: shown=\(shown.id, privacy: .private) app=\(app, privacy: .public) origin=\(origin, privacy: .public) listed=\(rejected.listed, privacy: .public) directory=\(rejected.directory, privacy: .public)")
        let judged = trace.map { host.agentFrontReader.traces.indices.contains($0) && host.agentFrontReader.traces[$0].dropped == nil } ?? false
        noteDrop(trace, "admits: listed \(rejected.listed), directory \(rejected.directory), "
            + (rejected.sameWindow ? "same window" : "leaving: origin \(origin), shown app \(app)"))
        if judged, !rejected.sameWindow { noteWindowChanged(trace) }
    }

    private func originWindow(_ origin: VoiceCommandOrigin, _ host: AgentTakeHost) -> String {
        owned(origin.windowId) ?? owned(host.captureForeignWindow).map { "foreign \($0)" } ?? "any window"
    }

    private func owned(_ window: String?) -> String? {
        window.map { "\($0) (owner \(windowOwner($0).map(String.init) ?? "unknown"))" }
    }

    private func noteWindowChanged(_ trace: Int?) {
        guard let host, host.captureOrigin != nil, let trace, host.agentFrontReader.traces.indices.contains(trace) else { return }
        host.agentFrontReader.traces[trace].windowChanged = true
    }

    private func inOriginWindow(_ app: FrontApp) -> Bool {
        host?.captureOrigin.map { origin in
            app.bundle == origin.bundleId && (origin.pid.map { Int($0) == app.pid } ?? true) && (origin.windowId.map { $0 == app.window } ?? true)
        } == true
    }

    private func inGrace(_ host: AgentTakeHost) -> Bool {
        host.agentFrontCutoff.map { now <= $0 } ?? true
    }

    private func inTime(_ host: AgentTakeHost) -> Bool {
        guard let cutoff = host.agentFrontCutoff else { return true }
        let now = self.now
        return now <= cutoff || now <= cutoff + frontHoldLimit && mayHold(host)
    }

    private func mayHold(_ host: AgentTakeHost) -> Bool {
        guard host.agentFocus == nil, host.agentNewConversation == nil,
              let copy = host.agentFrontReader.copy, host.agents?.copyConnected(copy) == true
        else { return false }
        return inputBoundary(host).map { inputAfter($0) != true } ?? true
    }

    private func inputBoundary(_ host: AgentTakeHost) -> UInt64? {
        host.agentFrontReader.unfocused ? nil : host.takeReleasedAt?.uptimeNanoseconds
    }

    private func waitsOnSlowPage(_ host: AgentTakeHost) -> Bool {
        host.agentFrontReader.reading && host.agentFrontReader.read == .out && mayHold(host)
    }

    private func unansweredLine(_ host: AgentTakeHost) -> (line: String, action: HUDErrorAction?)? {
        guard host.agentFrontReader.read != .answered, host.agentHostCopyNotReady?.isSpecific != true else { return nil }
        if case .neverAsked(let bundle, let terminal) = host.agentFrontReader.read {
            return (AgentHistoryFacts.frontNeverAsked(app: Branding.appName, terminal: terminal).value, .askAutomation(bundle))
        }
        return (AgentHistoryFacts.frontUnanswered(host.agentFrontReader.named ?? "The app in front").value, nil)
    }

    private func dropReport(_ host: AgentTakeHost) {
        var dropped = false
        if host.agentFocus?.source == .report {
            host.agentFocus = nil
            dropped = true
        }
        if host.agentNewConversation?.source == .report {
            host.agentNewConversation = nil
            dropped = true
        }
        if dropped { host.redrawRecordingHUD() }
    }

    private func capture(_ shown: FrontSession, starts: Bool, source: CapturedFocus.Source, readAt: UInt64? = nil, trace: Int? = nil) {
        guard let host else { return }
        host.agentFrontReader.capturedTrace = trace
        let captured = CapturedFocus(id: shown.id, readAt: readAt ?? DispatchTime.now().uptimeNanoseconds, app: shown.app, source: source)
        host.agentFocus = starts ? nil : captured
        host.agentNewConversation = starts ? captured : nil
        host.agentHostCopyNotReady = nil
        host.redrawRecordingHUD()
    }

    private func readingEnded(_ identity: any AnyObject & Sendable, snapshot: AgentSnapshot) {
        guard let host, host.takeIdentity === identity else { return }
        host.agentFrontReader.reading = false
        let silentInHold = !inGrace(host) && host.agentFrontReader.read == .silent && mayHold(host)
        guard !Task.isCancelled, host.agentFrontReader.again || silentInHold, let agents = host.agents else { return }
        rereadFront(snapshot: snapshot, through: agents, afterInput: host.agentFrontReader.again)
    }

    private func mayRereadFront(_ host: AgentTakeHost) -> Bool {
        guard host.takeMode?.output == .agent, host.agentFrontReader.fresh || host.agentFrontReader.readable else { return false }
        guard inTime(host) else { return false }
        return inputBoundary(host).map { inputAfter($0) != true } ?? true
    }

    private func rereadFront(snapshot: AgentSnapshot, through agents: AgentHub, afterInput: Bool = true) {
        guard let host, let identity = host.takeIdentity, mayRereadFront(host) else { return }
        host.agentFrontReader.reading = true
        host.agentFrontReader.again = false
        host.agentFrontReader.read = .out
        host.agentFrontTask?.cancel()
        host.agentFrontTask = Task { @MainActor [weak self, weak host, weak agents] in
            defer { self?.readingEnded(identity, snapshot: snapshot) }
            if !afterInput, let pause = self?.hostRereadInterval { try? await Self.sleep(for: pause, timing: self?.timing) }
            guard let self, let agents, !Task.isCancelled else { return }
            let asking = DispatchTime.now().uptimeNanoseconds
            let check = await agents.checkHostFront(fresh: true, answerWithin: frontAnswerLimit) { [weak self] early in
                self?.takeReport(early, identity: identity, snapshot: snapshot)
            }
            guard let host, host.takeIdentity === identity else { return }
            let trace = noteTrace(check)
            guard !Task.isCancelled else {
                if check.fresh, check.shown != nil { noteDrop(trace, "accept: the take stopped waiting for the read") }
                return
            }
            guard inTime(host) else {
                if check.fresh, check.shown != nil { noteDrop(trace, "accept: the read landed after the release cutoff") }
                return
            }
            noteAnswer(check, terminal: .nothing)
            guard check.fresh else { return }
            accept(check, askedAt: asking, snapshot: snapshot, reread: afterInput, trace: trace)
        }
    }

    private func accept(_ check: AgentHub.HostFrontCheck, askedAt: UInt64, snapshot: AgentSnapshot, reread: Bool, trace: Int?) {
        guard let host, let agents = host.agents else { return }
        guard inTime(host) else {
            if check.shown != nil { noteDrop(trace, "accept: the read landed after the release cutoff") }
            return
        }
        if let released = inputBoundary(host), inputAfter(released) == true {
            if check.shown != nil { noteDrop(trace, "accept: input after the release") }
            return
        }
        let input = inputAfter(askedAt)
        if input == true {
            if check.shown != nil { noteDrop(trace, "accept: input after the read was asked") }
            if mayRereadFront(host) { host.agentFrontReader.again = true }
            return
        }
        if let shown = check.shown {
            if let rejected = rejection(of: shown, starts: check.starts, snapshot: snapshot, through: agents) {
                noteNotAdmitted(shown, rejected, trace: trace)
                if !check.unanswered, inOriginWindow(shown.app) { dropReport(host) }
                return
            }
            if input == nil, !reread {
                noteDrop(trace, "accept: input after the read could not be observed")
                host.agentFocusUnconfirmed = true
                return
            }
            capture(shown, starts: check.starts, source: .read(again: reread), trace: trace)
        } else if !check.unanswered, check.notReady != nil, let app = check.app, !inOriginWindow(app) {
            noteWindowChanged(trace)
        } else if !check.unanswered, let notReady = check.notReady, let app = check.app, inOriginWindow(app) {
            if host.agentFocus != nil || host.agentNewConversation != nil {
                noteDrop(host.agentFrontReader.capturedTrace, "notReady: \(notReady.caseName) on a later read")
                host.agentFrontReader.capturedTrace = nil
            }
            host.agentFocus = nil
            host.agentNewConversation = nil
            host.agentHostCopyNotReady = notReady
            host.redrawRecordingHUD()
        }
    }

    func noteUserInput(at time: UInt64) {
        guard let host, let pressed = host.takePressedAt?.uptimeNanoseconds, time > pressed else { return }
        let duringRecording = host.takeReleasedAt.map { time <= $0.uptimeNanoseconds } ?? true
        if duringRecording { dropReport(host) }
        if !duringRecording, host.agentFocus == nil, host.agentNewConversation == nil, host.agentFrontReader.unfocused {
            if host.agentFrontReader.reading {
                host.agentFrontReader.again = true
            } else if let agents = host.agents, let snapshot = host.agentSnapshot {
                rereadFront(snapshot: snapshot, through: agents)
            }
            return
        }
        if !duringRecording, !inGrace(host), host.agentFocus == nil, host.agentNewConversation == nil, host.agentFrontReader.reading {
            host.agentFrontTask?.cancel()
        }
        if host.takeMode?.output == .agent, duringRecording, host.agentFrontCutoff == nil, host.agentFrontReader.reading {
            host.agentFrontReader.again = true
            host.agents?.heardTakeInput()
        }
        if host.takeMode?.output == .agent, host.agentFrontReader.fresh || host.agentFrontReader.readable {
            guard host.agentFrontCutoff == nil, mayRereadFront(host), let agents = host.agents, let snapshot = host.agentSnapshot else { return }
            if host.agentFrontReader.reading {
                host.agentFrontReader.again = true
            } else {
                rereadFront(snapshot: snapshot, through: agents)
            }
            return
        }
        var cleared = false
        if let focus = host.agentFocus, focus.source != .report, time <= focus.readAt {
            host.agentFocus = nil
            cleared = true
        }
        if let fresh = host.agentNewConversation, fresh.source != .report, time <= fresh.readAt {
            host.agentNewConversation = nil
            cleared = true
        }
        if cleared {
            noteDrop(host.agentFrontReader.capturedTrace, "input: a click or key after the read cleared it")
            host.redrawRecordingHUD()
        }
    }

    @discardableResult
    private func settleAgentInFront(keeping words: String? = nil) async -> Double? {
        let held = await holdForAgentInFront(keeping: words)
        guard let host, !Task.isCancelled, host.agentFocus == nil, host.agentNewConversation == nil,
              host.agentFrontReader.readable, host.agentHostCopyNotReady?.isPageWord ?? true, let agents = host.agents
        else { return held }
        let now = await agents.checkHostFront()
        guard !Task.isCancelled else { return held }
        guard let app = now.shown?.app ?? now.app, inOriginWindow(app) else {
            if case .pageUnfocused = host.agentHostCopyNotReady { host.agentHostCopyNotReady = nil }
            return held
        }
        host.agentHostCopyNotReady = now.shown == nil && now.notReady?.isPageWord == true ? now.notReady : nil
        return held
    }

    private func holdForAgentInFront(keeping words: String?) async -> Double? {
        var heldAt: ContinuousClock.Instant?
        let heldFor = { heldAt.map { DictationController.seconds(self.now - $0) } }
        while let host, let task = host.agentFrontTask {
            let now = self.now
            var until = host.agentFrontCutoff ?? now + frontReadingGrace
            if let cutoff = host.agentFrontCutoff, now >= cutoff, now < cutoff + frontHoldLimit, waitsOnSlowPage(host) {
                until = cutoff + frontHoldLimit
                if heldAt == nil {
                    heldAt = now
                    if let words, !words.isEmpty { host.rememberResult(words) }
                    hud.present(.waitingForFront(
                        mode: host.takeMode?.name ?? Branding.appName, host: host.agentFrontReader.named ?? "the page",
                        click: host.agentFrontReader.unfocused))
                }
            }
            var ended = false
            if until > now {
                ended = (try? await runWithDeadline(
                    seconds: DictationController.seconds(now.duration(to: until)), waitToExpire: waitsFrom(now)) { await task.value; return true }) == true
            }
            if Task.isCancelled { return heldFor() }
            if host.agentFrontTask != task { continue }
            if !ended, heldAt == nil, let cutoff = host.agentFrontCutoff, self.now < cutoff + frontHoldLimit, waitsOnSlowPage(host) {
                continue
            }
            host.agentFrontTask?.cancel()
            return heldFor()
        }
        return heldFor()
    }

    var roster: AgentRoster? {
        guard let host, host.takeMode?.output == .agent, let agents = host.agents, let snapshot = host.agentSnapshot else { return nil }
        return AgentRoster(
            frozen: snapshot.conversations, live: agents.directory.conversations, focused: host.agentFocus?.id,
            namesAvailable: snapshot.namesAvailable, disconnected: snapshot.namesAvailable ? agents.disconnected : [],
            prompts: agents.openPrompts, starting: host.agentNewConversation.flatMap { agents.newConversationName($0.id) },
            agentNames: agents.agentNames, agentSymbols: agents.agentSymbols,
            apps: Dictionary(snapshot.conversations.compactMap { conversation in agents.hostApp(of: conversation).map { (conversation.id, $0) } },
                             uniquingKeysWith: { first, _ in first }))
    }

    func finish(routed: PhaseBResult, heard: String, mode: Mode) async {
        guard let host else { return }
        guard let agents = host.agents, host.agentsEnabled else {
            host.finishError("Talking to agents is turned off", action: nil, failure: .featureOff)
            return
        }
        guard !routed.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            host.finishNoSpeech()
            return
        }
        let pressed = host.agentSnapshot ?? Self.snapshot(of: agents)
        let focused = { host.agentFocus?.id }
        switch VoiceCommandGrammar.parse(routed.transcript) {
        case .goBack:
            host.agentFrontTask?.cancel()
            await builtInFromAgent(
                VoiceCommandGrammar.goBack, heard: heard, facts: AgentHistoryFacts.goBack(focused: focused(), conversations: pressed.conversations))
            return
        case .repeatSummary:
            host.agentFrontTask?.cancel()
            await builtInFromAgent(
                VoiceCommandGrammar.repeatSummary[0], heard: heard,
                facts: AgentHistoryFacts.repeatSummary(focused: focused(), conversations: pressed.conversations))
            return
        case .readReply where host.spokenUpdates?.readsReplies == true && host.spokenUpdates?.hasReplyToRead == true:
            host.agentFrontTask?.cancel()
            await builtInFromAgent(
                VoiceCommandGrammar.readReply[0], heard: heard,
                facts: AgentHistoryFacts.readReply(focused: focused(), conversations: pressed.conversations))
            return
        case .keepReply where host.spokenUpdates?.readsReplies == true && host.lastHeardReply != nil:
            host.agentFrontTask?.cancel()
            await builtInFromAgent(
                VoiceCommandGrammar.keepReply[0], heard: heard,
                facts: AgentHistoryFacts.keepReply(focused: focused(), conversations: pressed.conversations))
            return
        default:
            break
        }
        let namesSettled = await settlePlaceNames(agents)
        if Task.isCancelled { return }
        let snapshot = {
            var frozen = pressed
            if frozen.namesAvailable, agents.namesProblem == nil {
                let hidden = agents.unnameable(onScreen: agents.onScreen)
                let late = agents.names.merging(agents.disconnectedNames) { kept, _ in kept }.merging(agents.formerNames) { kept, _ in kept }
                    .filter { !hidden.contains($0.value) }
                frozen.addLate(
                    names: late,
                    shared: hidden.isEmpty ? agents.sharedNames : Self.shared(agents.sharedNames, keeping: late.merging(frozen.addressable) { kept, _ in kept }),
                    natives: agents.nativeRoster)
            }
            return frozen
        }()
        if let request = AgentRename.request(in: routed.transcript) {
            await renameFromAgent(request, in: routed.transcript, focused: focused, through: agents, heard: heard, mode: mode, snapshot: snapshot)
            return
        }
        let read = host.takePlan.agentAddressReader(for: routed.transcript, mode: mode)
        if let query = AgentStatusQuery.parse(
            routed.transcript, names: snapshot.spokenNames, namesKnown: snapshot.namesAvailable,
            read: read, afterVerb: snapshot.afterVerbNames, natives: snapshot.natives) {
            await answerStatus(query, focused: focused, through: agents, heard: heard, mode: mode, snapshot: snapshot)
            return
        }
        let address = AgentAddress.parse(
            routed.transcript, among: snapshot.addresses, namesKnown: snapshot.namesAvailable, read: read, natives: snapshot.natives)
        var held: Double?
        if AgentRecipient.needsFront(address) {
            held = await settleAgentInFront(keeping: routed.transcript)
            if Task.isCancelled { return }
        } else {
            host.agentFrontTask?.cancel()
        }
        let inFront = focused()
        let onScreen = agents.onScreen
        var resolution = AgentRecipient.resolve(
            address, focused: inFront, rows: snapshot.rows, names: snapshot.addressable, shared: snapshot.sharedNames,
            closeness: { agents.closeness(of: $0, onScreen: onScreen) })
        if case .ask(let body, .nothingFocused) = resolution, let fresh = host.agentNewConversation {
            resolution = .deliver(id: fresh.id, body: body, source: .front)
        }
        var facts = AgentHistoryFacts.facts(
            address: address, resolution: resolution, focused: inFront, conversations: snapshot.conversations + agents.disconnected)
        let reader = judgedReader(host)
        let nothingFocused = if case .ask(_, .nothingFocused) = resolution { true } else { false }
        facts += frontReadFacts(reader, nothingFocused: nothingFocused)
        if case .deliver(let id, _, .front) = resolution, let read = host.agentFocus ?? host.agentNewConversation, read.id == id,
           let pressed = host.takePressedAt?.uptimeNanoseconds {
            switch read.source {
            case .report:
                facts.append(AgentHistoryFacts.frontReport(age: Double(pressed > read.readAt ? pressed - read.readAt : 0) / 1e9))
            case .read(let again) where read.readAt >= pressed:
                facts.append(AgentHistoryFacts.frontRead(afterPress: Double(read.readAt - pressed) / 1e9, rereadAfterInput: again, held: held))
            case .read:
                break
            }
        }
        if let held, !facts.contains(where: { $0.label == AgentHistoryFacts.frontReadLabel }) {
            facts.append(AgentHistoryFacts.frontHeld(held))
        }
        if host.captureWasLost {
            if case .deliver(_, let body, _) = resolution { host.finishTruncatedCapture(transcript: body) } else { host.finishCommandCaptureLost() }
            return
        }
        if !namesSettled, AgentRecipient.usesFocus(address), case .deliver(_, let body, _) = resolution {
            let line = "Couldn\u{2019}t check conversation names yet. Nothing sent. Say it again, or start with \u{201C}tell\u{201D} and a name or conversation number."
            finishAgent(state: .error(message: AgentOutput.kept(line, body: body), action: nil, heard: HeardExcerpt(heard: body)),
                        outcome: .failed, heard: heard, body: body, transformed: nil, rewrite: nil, recorded: line, facts: facts)
            return
        }
        if case .ask(let body, .nothingFocused) = resolution, host.agentFocusUnconfirmed {
            let line = Self.unconfirmedLine
            finishAgent(state: .error(message: AgentOutput.kept(line, body: body), action: .openAccessibilitySettings, heard: HeardExcerpt(heard: body)),
                        outcome: .failed, heard: heard, body: body, transformed: nil, rewrite: nil, recorded: line, facts: facts)
            return
        }
        if case .ask(let body, .nothingFocused) = resolution, let unanswered = unansweredLine(host) {
            let line = "\(unanswered.line) \(AgentOutput.nothingSent)"
            finishAgent(state: .error(message: AgentOutput.kept(line, body: body), action: unanswered.action, heard: HeardExcerpt(heard: body)),
                        outcome: .failed, heard: heard, body: body, transformed: nil, rewrite: nil, recorded: line,
                        facts: facts + [.init(label: AgentHistoryFacts.inFrontLabel, value: unanswered.line)])
            return
        }
        if case .ask(let body, .nothingFocused) = resolution, reader.traces.last?.windowChanged == true {
            let line = Self.windowChangedLine
            finishAgent(state: .error(message: AgentOutput.kept(line, body: body), action: nil, heard: HeardExcerpt(heard: body)),
                        outcome: .failed, heard: heard, body: body, transformed: nil, rewrite: nil, recorded: line,
                        facts: facts + [.init(label: AgentHistoryFacts.inFrontLabel, value: line)])
            return
        }
        if case .ask(let body, .nothingFocused) = resolution, let notReady = host.agentHostCopyNotReady {
            let line = AgentOutput.notReadyLine(notReady)
            let action = Self.action(for: notReady, mode: mode.id)
            finishAgent(state: .error(message: AgentOutput.kept(line, body: body), action: action, heard: HeardExcerpt(heard: body)),
                        outcome: .failed, heard: heard, body: body, transformed: nil, rewrite: nil, recorded: line,
                        facts: facts + [.init(label: "Conversation in front", value: line)] + AgentHistoryFacts.pageView(notReady.pageView))
            return
        }
        if case .ask(let body, .nothingFocused) = resolution, let pane = host.agentPaneProblem {
            let line = "\(AgentRecipient.nothingFocused). \(pane) \(AgentOutput.nothingSent) \(AgentRecipient.nothingFocusedAdvice)"
            finishAgent(state: .error(message: AgentOutput.kept(line, body: body), action: nil, heard: HeardExcerpt(heard: body)),
                        outcome: .failed, heard: heard, body: body, transformed: nil, rewrite: nil, recorded: line,
                        facts: facts + [.init(label: "Conversation in front", value: pane)])
            return
        }
        if let (id, front, body) = Self.target(of: resolution), snapshot.disconnected.values.contains(id) || agents.isExcluded(id) {
            let name = snapshot.disconnected.first { $0.value == id }?.key ?? "That conversation"
            let line = (front ? "The conversation in front is disconnected" : "\(name) is disconnected") + ". " + AgentOutput.nothingSent
            finishAgent(state: .error(message: AgentOutput.kept(line, body: body), action: .openAgents(mode.id, reveal: [id]), heard: HeardExcerpt(heard: body)),
                        outcome: .failed, heard: heard, body: body, transformed: nil, rewrite: nil, recorded: line, facts: facts)
            return
        }
        switch resolution {
        case .open(let id):
            let handle = agents.handle(of: id) ?? "it"
            hud.present(.transcribing(mode: handle, status: "Opening\u{2026}"))
            let lease = host.lease(for: .agents, stopsAtPress: nil)
            let place = host.captureOrigin
            let shown = place == nil ? nil : await agents.sessionInFront { [weak self] app in
                guard !Task.isCancelled else { return }
                self?.hud.present(.transcribing(mode: handle, status: "Allow access to \(app) to remember where you were"))
            }
            let origin = place?.leaving(shown)
            if Task.isCancelled { return }
            let result = await agents.open(id, stillWanted: { lease.stillWanted() }) { [weak self] app in
                guard !Task.isCancelled else { return }
                self?.hud.present(.transcribing(mode: handle, status: "Allow access to \(app) to open its tab"))
            }
            if result == .exact { agents.noteUsed(id) }
            let after = DictationController.origin(of: await snapshotAsync())
            let movedSession = result == .exact && origin?.session != nil && origin?.session != id
            if result != .none, movedSession || after != place, lease.stillWanted(), let origin, origin.session != id {
                voiceCommands.recordReturn(to: origin)
            }
            if Task.isCancelled { return }
            let state = result.hudState(handle: handle, detail: mode.name, agent: agents.kind(of: id))
            let outcome: DictationOutcome = if case .notAllowed = result { .failed } else { .inserted }
            finishAgent(state: state, outcome: outcome, heard: heard, body: "", transformed: nil, rewrite: nil,
                        hideAfter: state.errorAction != nil ? 8 : state.indicator == .advisory ? 5 : 2,
                        summary: result.historySummary(handle: handle, agent: agents.kind(of: id)), facts: facts,
                        actedOn: result.broughtForward ? id : nil)
        case .ask(let body, let reason):
            let retry = AgentOutput.Retry.matching(routed.transcript, address)
            let line = retry == .open ? AgentOutput.openAskLine : AgentOutput.askLine
            let unconnected = Self.spokenName(reason) == nil ? [] : agents.unconnected
            let meant = Self.spokenName(reason).map { spoken in unconnected.filter { Self.names(spoken, $0) } } ?? []
            if !meant.isEmpty {
                let shown = Self.unconnectedLine(meant)
                let action = HUDErrorAction.openAgents(mode.id, reveal: meant.map(\.row))
                finishAgent(state: .error(message: AgentOutput.kept(shown, body: body), action: action, heard: HeardExcerpt(heard: body)),
                            outcome: .failed, heard: heard, body: body, transformed: nil, rewrite: nil, recorded: shown, facts: facts)
                return
            }
            let shown = line(reason, retry, reachable(snapshot, agents, for: retry))
            finishAgent(state: .error(message: AgentOutput.kept(shown, body: body), action: Self.askAction(reason, mode: mode), heard: HeardExcerpt(heard: body)),
                        outcome: .failed, heard: heard, body: body, transformed: nil, rewrite: nil,
                        recorded: line(reason, nil, [:]), facts: facts)
        case .deliver(let id, let body, _):
            host.noteAgentDestination(id, facts: facts)
            await host.rewriteAndDeliver(
                PhaseBResult(routedModeId: routed.routedModeId, transcript: body), mode: mode, to: id, facts: facts, heard: heard)
        }
    }

    static var unconfirmed: String {
        "Couldn\u{2019}t confirm the conversation in front, because \(Branding.appName) can\u{2019}t see key presses and clicks."
    }

    static func action(for notReady: AgentHub.HostCopyNotReady, mode: String) -> HUDErrorAction? {
        switch notReady {
        case .missing, .notConnected, .cannotStart: .openAgents(mode)
        case .needsAccessibility: .openAccessibilitySettings
        case .notSetUp, .windowUnknown, .nothingShown, .pageSilent, .pageUnfocused, .notListed, .unavailable, .notAnswering, .cameBackUnconfirmed: nil
        }
    }

    static let windowChangedLine = "The window changed after the press. \(AgentOutput.nothingSent)"

    static var unconfirmedLine: String {
        "\(unconfirmed) \(AgentOutput.nothingSent) Name a conversation in your instruction, or check that Accessibility is on for \(Branding.appName)."
    }

    static func unchecked(_ address: AgentAddress?) -> Bool {
        switch address {
        case .unresolved?: true
        case .native(_, let handles, _)?: handles.isEmpty
        default: false
        }
    }

    static var unconfirmedCheckLine: String {
        "\(unconfirmed) \(AgentOutput.nothingSent) Say \u{201C}check on\u{201D} and a conversation\u{2019}s name, or check that Accessibility is on for \(Branding.appName)."
    }

    static var unconfirmedRenameLine: String {
        "\(unconfirmed) \(AgentOutput.nothingRenamed) Check that Accessibility is on for \(Branding.appName), then say the rename command again."
    }

    private static func target(of resolution: AgentRecipient.Resolution) -> (id: String, front: Bool, body: String)? {
        switch resolution {
        case .deliver(let id, let body, let source): (id, source == .front, body)
        case .open(let id): (id, false, "")
        case .ask: nil
        }
    }

    private func renameFromAgent(
        _ request: Result<Substring, AgentRename.Problem>, in transcript: String, focused: @escaping () -> String?, through agents: AgentHub, heard: String,
        mode: Mode, snapshot: AgentSnapshot
    ) async {
        guard let host else { return }
        if host.captureWasLost {
            host.finishCommandCaptureLost()
            return
        }
        func edited(_ text: String) -> TakeText {
            TakeText(text, pipeline: host.dictationPipeline(for: mode, willRewrite: false), trimsTrailingPunctuation: false)
        }
        let rename: AgentRename
        switch request {
        case .failure(let problem):
            rename = .invalid(problem)
        case .success(let spoken):
            let edited = edited(String(spoken))
            host.spokenEdits = SpokenEdit.summary(edited.payload.spokenEdits)
            let name = edited.isBlank ? "" : edited.localText
            rename = AgentRename.parse(name) ?? AgentRename.name(from: name)
        }
        guard case .rename(let spoken) = rename else {
            host.agentFrontTask?.cancel()
            if case .invalid(let problem) = rename {
                finishAgent(state: .error(message: Self.renameProblem(problem), action: nil, heard: HeardExcerpt(heard: heard)),
                            outcome: .failed, heard: heard, body: "", transformed: nil, rewrite: nil,
                            facts: AgentHistoryFacts.rename(focused: nil, to: nil, conversations: snapshot.conversations))
            }
            return
        }
        let held = await settleAgentInFront()
        if Task.isCancelled { return }
        let name = AgentHandles.normalize(spoken)
        let target = focused()
        let facts = AgentHistoryFacts.rename(focused: target, to: name, conversations: snapshot.conversations + agents.disconnected)
            + [held.map(AgentHistoryFacts.frontHeld)].compactMap { $0 } + frontReadFacts(host, nothingFocused: target == nil)
        func fail(_ message: String, action: HUDErrorAction? = nil, inFront: String? = nil, pageView: AgentPageView? = nil) {
            finishAgent(state: .error(message: message, action: action, heard: HeardExcerpt(heard: heard)),
                        outcome: .failed, heard: heard, body: "", transformed: nil, rewrite: nil, transitioned: true,
                        facts: facts + [inFront.map { .init(label: AgentHistoryFacts.inFrontLabel, value: $0) }].compactMap { $0 }
                            + AgentHistoryFacts.pageView(pageView))
        }
        let lease = host.lease(for: .agents, stopsAtPress: nil)
        guard lease.keepActing() else {
            host.cancelQuietly()
            return
        }
        guard let id = target else {
            if host.agentFocusUnconfirmed { return fail(Self.unconfirmedRenameLine, action: .openAccessibilitySettings) }
            if let unanswered = unansweredLine(host) {
                return fail("\(unanswered.line) \(AgentOutput.nothingRenamed)", action: unanswered.action, inFront: unanswered.line)
            }
            if let notReady = host.agentHostCopyNotReady {
                let line = AgentOutput.notReadyLine(notReady, outcome: AgentOutput.nothingRenamed)
                return fail(line, action: Self.action(for: notReady, mode: mode.id), inFront: line, pageView: notReady.pageView)
            }
            if let pane = host.agentPaneProblem {
                return fail("\(AgentRecipient.nothingFocused). \(pane) \(AgentOutput.nothingRenamed)", inFront: pane)
            }
            return fail("Switch to a conversation, then say the rename command again", action: .openAgents(mode.id))
        }
        let disconnected = agents.isExcluded(id)
        guard let old = agents.directory.conversation(id: id)?.handle else { return fail("That conversation has ended") }
        do {
            try agents.rename(id, to: name)
        } catch let error as AgentHandles.RenameError {
            return fail(Self.renameProblem(error, name: name))
        } catch {
            return fail("Couldn\u{2019}t save the new name. \(old) is unchanged", action: .openAgents(mode.id))
        }
        agents.noteUsed(id)
        let onlyHere = "\(old) is disconnected, so only \(Branding.appName)\u{2019}s name changed"
        finishAgent(state: .commandDone(summary: "Renamed \(old) to \(name)", detail: disconnected ? onlyHere : mode.name), outcome: .inserted,
                    heard: heard, body: "", transformed: nil, rewrite: nil, transitioned: true, hideAfter: 4,
                    facts: facts + (disconnected ? [.init(label: "App title", value: onlyHere)] : []), actedOn: id)
    }

    private func answerStatus(
        _ query: AgentStatusQuery, focused: () -> String?, through agents: AgentHub, heard: String, mode: Mode,
        snapshot: AgentSnapshot
    ) async {
        guard let host else { return }
        if host.captureWasLost {
            host.agentFrontTask?.cancel()
            host.finishCommandCaptureLost()
            return
        }
        func stopQuietly() {
            host.cancelQuietly()
        }
        let address: AgentAddress?
        switch query {
        case .all:
            host.agentFrontTask?.cancel()
            guard host.lease(for: .agents, stopsAtPress: nil).keepActing() else { return stopQuietly() }
            func report() -> (names: [String], complete: Bool) {
                let stale = agents.lastSeen
                let listed = agents.seenConversations(onScreen: agents.onScreen).filter { !agents.isExcluded($0.id) }
                let names = listed.filter { !stale.contains($0.id) && AgentRoster.isWaitingForInput($0) }.map(\.handle)
                let complete = agents.discoveryProblems.isEmpty
                    && listed.allSatisfy { !stale.contains($0.id) && ($0.reachable || AgentRoster.isWaitingForInput($0)) }
                return (names, complete)
            }
            let reported = report()
            let line = AgentStatusAnswer.all(reported.names, complete: reported.complete)
            return answered(line, shown: line, conversation: "", handle: "All conversations", summary: "Checked all conversations", heard: heard,
                            facts: AgentHistoryFacts.allConversations(), whileTrue: { report() == reported })
        case .check(let named):
            address = named
        }
        let inFront: String?
        let resolution: AgentRecipient.Resolution
        var held: Double?
        if let address {
            if AgentRecipient.needsFront(address) {
                held = await settleAgentInFront(keeping: heard)
                if Task.isCancelled { return }
            } else {
                host.agentFrontTask?.cancel()
            }
            inFront = focused()
            let onScreen = agents.onScreen
            resolution = AgentRecipient.conversation(
                address, focused: inFront, rows: snapshot.rows, names: snapshot.addressable, shared: snapshot.sharedNames,
                closeness: { agents.closeness(of: $0, onScreen: onScreen) })
        } else {
            held = await settleAgentInFront(keeping: heard)
            if Task.isCancelled { return }
            inFront = focused()
            resolution = inFront.map { .deliver(id: $0, body: "", source: .front) } ?? .ask(body: "", reason: .nothingFocused)
        }
        var facts = AgentHistoryFacts.status(address: address, resolution: resolution, focused: inFront, conversations: snapshot.conversations + agents.disconnected)
            + [held.map(AgentHistoryFacts.frontHeld)].compactMap { $0 }
        let nothingFocused = if case .ask(_, .nothingFocused) = resolution { true } else { false }
        facts += frontReadFacts(host, nothingFocused: nothingFocused)
        func fail(_ message: String, action: HUDErrorAction? = nil, keepingWords: Bool = false, pageView: AgentPageView? = nil) {
            let body = keepingWords ? heard : ""
            if keepingWords { host.rememberResult(heard) }
            finishAgent(state: .error(message: AgentOutput.kept(message, body: body), action: action, heard: HeardExcerpt(heard: heard)),
                        outcome: .failed, heard: heard, body: body, transformed: nil, rewrite: nil, transitioned: true,
                        facts: facts + AgentHistoryFacts.pageView(pageView))
        }
        let lease = host.lease(for: .agents, stopsAtPress: nil)
        guard lease.keepActing() else { return stopQuietly() }
        guard let id = resolution.recipient else {
            if case .ask(_, let reason) = resolution, reason != .nothingFocused {
                if !snapshot.namesAvailable, Self.unchecked(address) {
                    return fail("Couldn\u{2019}t check conversation names yet. \(AgentOutput.nothingSent) Say it again, or say \u{201C}check on conversation\u{201D} and its number.",
                                keepingWords: true)
                }
                return fail(AgentOutput.askLine(reason), action: .openAgents(mode.id), keepingWords: true)
            }
            if host.agentFocusUnconfirmed { return fail(Self.unconfirmedCheckLine, action: .openAccessibilitySettings) }
            if let unanswered = unansweredLine(host) {
                return fail("\(unanswered.line) \(AgentOutput.nothingSent)", action: unanswered.action, keepingWords: true)
            }
            if let notReady = host.agentHostCopyNotReady {
                return fail(AgentOutput.notReadyLine(notReady), action: Self.action(for: notReady, mode: mode.id), pageView: notReady.pageView)
            }
            let pane = host.agentPaneProblem.map { " \($0)" } ?? ""
            return fail("\(AgentRecipient.nothingFocused).\(pane) \(AgentOutput.nothingSent) Say \u{201C}check on\u{201D} and a conversation\u{2019}s name.")
        }
        let name = agents.handle(of: id) ?? snapshot.disconnected.first { $0.value == id }?.key ?? "That conversation"
        if snapshot.disconnected.values.contains(id) || agents.isExcluded(id) {
            return fail("\(name) is disconnected. \(AgentOutput.nothingSent)", action: .openAgents(mode.id, reveal: [id]))
        }
        func observed() -> (conversation: AgentConversation, prompt: AgentPrompt?)? {
            guard let conversation = agents.directory.conversations.first(where: { $0.id == id }) else { return nil }
            return (conversation, AgentRoster.isWaitingForInput(conversation) ? agents.openPrompts[id] : nil)
        }
        guard let before = observed() else { return fail("That conversation has ended. \(AgentOutput.nothingSent)") }
        var description: String?
        if let prompt = before.prompt, AgentStatusAnswer.question(in: prompt) == nil, let spoken = host.spokenUpdates {
            hud.present(.transcribing(mode: before.conversation.handle, status: "Checking\u{2026}"))
            description = await spoken.describe(prompt, handle: before.conversation.handle)
            if Task.isCancelled { return }
            guard lease.keepActing() else { return stopQuietly() }
        }
        guard let now = observed() else { return fail("That conversation has ended. \(AgentOutput.nothingSent)") }
        if now.prompt != before.prompt || now.conversation.state != before.conversation.state { description = nil }
        let handle = now.conversation.handle
        let connected = now.conversation.reachable
        let current = !agents.lastSeen.contains(id)
        let line = AgentStatusAnswer.status(
            handle: handle, state: now.conversation.state, connected: connected, current: current, prompt: now.prompt,
            description: description)
        let shown = [line, AgentStatusAnswer.hint(handle: handle, state: now.conversation.state, connected: connected, current: current)]
            .compactMap { $0 }.joined(separator: " ")
        answered(line, shown: shown, conversation: id, handle: handle, summary: "Checked \(handle)", heard: heard, facts: facts,
                 whileTrue: {
                     observed().map {
                         $0.prompt == now.prompt && $0.conversation.state == now.conversation.state && $0.conversation.reachable == connected
                             && agents.lastSeen.contains(id) != current
                     } ?? false
                 })
    }

    private func answered(
        _ line: String, shown: String, conversation: String, handle: String, summary: String, heard: String, facts: [HistoryEntry.Fact],
        whileTrue stillTrue: @escaping () -> Bool
    ) {
        let enabled = { [weak host] in host?.agentsEnabled == true }
        _ = host?.spokenUpdates?.answer(conversation: conversation, handle: handle, line, whileTrue: { enabled() && stillTrue() })
        finishAgent(state: .advisory(message: shown), outcome: .inserted, heard: heard, body: "", transformed: nil, rewrite: nil,
                    transitioned: true, hideAfter: 8, summary: summary, facts: facts, actedOn: conversation.isEmpty ? nil : conversation)
    }

    private static func renameProblem(_ problem: AgentRename.Problem) -> String {
        switch problem {
        case .noName: "No new name was heard. Nothing sent. Say \u{201C}rename this conversation to\u{201D} and the new name."
        case .tooLong: "A name can be up to \(AgentRename.nameWords) words. Nothing sent."
        case .moreAfterName: "More words followed the name. Nothing sent. Say only the new name after \u{201C}rename this conversation to\u{201D}."
        }
    }

    private static func renameProblem(_ error: AgentHandles.RenameError, name: String) -> String {
        switch error {
        case .empty: renameProblem(.noName)
        case .tooLong: "A name can be up to \(AgentHandles.nameLimit) characters"
        case .taken: "Another conversation is already called \u{201C}\(name)\u{201D}"
        case .reserved: "\u{201C}Conversation\u{201D} or \u{201C}session\u{201D} followed by a number is how you say a row, so it cannot be a name"
        }
    }

    private func builtInFromAgent(_ transcript: String, heard: String, facts: [HistoryEntry.Fact]) async {
        guard let host else { return }
        let lease = host.lease(for: .agents, stopsAtPress: host.voiceCommandStopsAtPress)
        guard lease.keepActing() else { return }
        let outcome = await voiceCommands.run(
            transcript: transcript, places: [], scripts: [], origin: host.captureOrigin,
            stillWanted: { lease.keepActing() }, onLateResult: { _ in })
        if Task.isCancelled { return }
        guard let shown = VoiceCommandOutput.presentation(of: outcome, resultPrefix: "") else {
            if host.captureWasLost {
                host.finishCommandCaptureLost()
            } else {
                host.cancelQuietly()
            }
            return
        }
        finishAgent(state: shown.state, outcome: shown.failure == nil ? .inserted : .failed, heard: heard, body: "",
                    transformed: nil, rewrite: nil, transitioned: true, hideAfter: shown.hideAfter, summary: shown.result,
                    facts: facts)
    }

    func deliver(
        _ id: String, text: String, heard: String, transformed: String?, rewrite: RewriteDetails?, facts: [HistoryEntry.Fact]
    ) async {
        guard let host else { return }
        host.clearRewriteEscapeHatch()
        if host.captureWasLost {
            host.finishTruncatedCapture(transcript: text)
            return
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            host.finishNoSpeech()
            return
        }
        guard let agents = host.agents, let mode = host.takeMode, host.agentsEnabled else {
            finishAgent(state: .error(message: "Talking to agents was turned off. Nothing sent.", action: nil, heard: HeardExcerpt(heard: text)),
                        outcome: .failed, heard: heard, body: text, transformed: transformed, rewrite: rewrite, facts: facts)
            return
        }
        if host.stoppedAtLimit {
            finishAgent(
                state: .error(
                    message: "Stopped at the \(host.limitPhrase) limit, so it was not sent. Use \u{201C}Paste last dictation\u{201D} to see what was captured.",
                    action: nil, heard: HeardExcerpt(heard: text)),
                outcome: .failed, heard: heard, body: text, transformed: transformed, rewrite: rewrite, facts: facts)
            return
        }
        let lease = host.lease(for: .agents, stopsAtPress: nil)
        guard lease.keepActing() else { return }
        let disconnectedBefore = host.agentSendSince ?? agents.disconnections(of: id)
        host.rememberResult(text)
        hud.present(.transcribing(mode: agents.handle(of: id) ?? agents.newConversationName(id) ?? mode.name, status: "Sending\u{2026}"))
        let clipboard = agentClipboard.note(for: text, attached: agents.takesImages(id))
        let images = agentClipboard.images(in: text)
        if agents.newConversationName(id) != nil {
            let captured = host.agentNewConversation?.app
            let shown = await agents.newConversationInFront()
            guard lease.keepActing() else { return }
            let inFront = captured != nil && shown?.id == id && shown?.app == captured
            let (request, receipt) = await output.deliver(text, to: id, via: agents, inFront: inFront, since: disconnectedBefore, take: host.usageTake)
            note(receipt, for: id, agent: runningAgent(of: id), request: request)
            finishAgent(state: AgentOutput.receiptState(receipt, mode: mode.name, heard: text, settingsMode: mode.id, clipboard: clipboard),
                        outcome: AgentOutput.dictationOutcome(receipt),
                        heard: heard, body: text, transformed: transformed, rewrite: rewrite, transitioned: true,
                        summary: AgentOutput.receiptSummary(receipt, clipboard: clipboard),
                        facts: facts, awaitingReceipt: (request, receipt))
            speakRefusal(receipt, conversation: id)
            return
        }
        let checksFront = agents.takesPromptBox(id, images: images) || agents.showsDraft(id)
        let inFront = checksFront ? await agents.sessionInFrontWithoutAsking()?.id == id : false
        guard lease.keepActing() else { return }
        var (request, receipt) = await output.deliver(text, to: id, via: agents, images: images, inFront: inFront, since: disconnectedBefore, take: host.usageTake)
        if !checksFront, case .kept(_, .composing) = receipt, agents.joinsDrafts(id), lease.keepActing(),
           await agents.sessionInFrontWithoutAsking()?.id == id, lease.keepActing() {
            output.forgetReceipt(request: request)
            (request, receipt) = await output.deliver(text, to: id, via: agents, images: images, inFront: true, since: disconnectedBefore, take: host.usageTake)
        }
        if case .kept(let handle, .inPromptBox(let cause)) = receipt, cause != .besideText,
           let sent = await sendFromPromptBox(
               id, handle: handle, steering: cause == .awaitingReturn || cause == .joinedDraftMidTurn ? text : nil, through: agents, keepActing: { lease.keepActing() },
               request: request, disconnectedBefore: disconnectedBefore) {
            receipt = sent == .sent(handle) && (cause == .joinedDraft || cause == .joinedDraftMidTurn) ? .sentWithDraft(handle) : sent
        }
        note(receipt, for: id, agent: runningAgent(of: id), request: request)
        finishAgent(state: AgentOutput.receiptState(receipt, mode: mode.name, heard: text, settingsMode: mode.id, conversation: id, clipboard: clipboard),
                    outcome: AgentOutput.dictationOutcome(receipt),
                    heard: heard, body: text, transformed: transformed, rewrite: rewrite, transitioned: true,
                    summary: AgentOutput.receiptSummary(receipt, clipboard: clipboard),
                    facts: facts + [agents.deliveryFact(of: request)].compactMap { $0 }, awaitingReceipt: (request, receipt))
        speakRefusal(receipt, conversation: id)
    }

    // Claude Code takes a prompt mid-turn, or after a Stop, only when the user enters it, so the connector left
    // the message in the empty box. Return goes only to that conversation, only when it is the one in front, and,
    // where the connector can say, only while the box holds just the message and no approval is open.
    private func sendFromPromptBox(
        _ id: String, handle: String, steering: String?, through agents: AgentHub, keepActing: () -> Bool, request: String,
        disconnectedBefore: Int
    ) async -> AgentReceipt? {
        guard keepActing(), let shown = await agents.sessionInFrontWithoutAsking(), shown.id == id, keepActing()
        else { return nil }
        if agents.checksPromptBox(id) {
            guard await agents.promptBoxReady(request, in: id), keepActing(),
                  let still = await agents.sessionInFrontWithoutAsking(), still.id == id, still.app == shown.app, keepActing(),
                  let focused = frontApp(), focused.pid == shown.app.pid, shown.app.window == nil || focused.window == shown.app.window
            else { return nil }
        }
        guard agents.holds(id, since: disconnectedBefore), keepActing() else { return nil }
        let typedBefore = agents.typedCount(id)
        if steering == nil { agents.awaitTypedTurn(of: id, request: request) }
        await submitKey(.return)
        let deadline = now + promptBoxConfirmation
        while agents.typedCount(id) == typedBefore, now < deadline {
            try? await sleep(for: .milliseconds(20))
        }
        guard agents.typedCount(id) > typedBefore else {
            agents.forgetTypedTurn(of: id, request: request)
            return .uncertain(handle)
        }
        if let steering { agents.followSteer(of: id, for: request, text: steering) }
        return .sent(handle)
    }

    func sendLeftInPromptBox(_ request: String, in id: String, handle: String) async {
        guard let host, let agents = host.agents else { return }
        let idle = { [weak host] in host?.isBusy == false && agents.isLeftInPromptBox(request, in: id) }
        let disconnectedBefore = agents.disconnections(of: id)
        let sent = idle()
            ? await sendFromPromptBox(
                id, handle: handle, steering: nil, through: agents, keepActing: idle, request: request, disconnectedBefore: disconnectedBefore)
            : nil
        agents.settleLeftInPromptBox(request, in: id, as: sent == .sent(handle) ? nil : sent ?? .kept(handle, reason: .inPromptBox(.afterStop)))
    }

    private func reachable(_ snapshot: AgentSnapshot, _ agents: AgentHub, for retry: AgentOutput.Retry) -> [String: String] {
        let frozen = Set(snapshot.addressable.values)
        let listed = Set(agents.recordingOrder.filter { retry == .open || AgentRoster.isAvailable($0) }.map(\.id))
        let disconnected = Set(snapshot.disconnected.values)
        return agents.names.filter {
            frozen.contains($0.value) && listed.contains($0.value) && !disconnected.contains($0.value) && !agents.isExcluded($0.value)
        }
    }

    private static func spokenName(_ reason: AgentRecipient.AskReason) -> String? {
        switch reason {
        case .unknownName(let spoken), .soundsLike(let spoken, _): spoken
        default: nil
        }
    }

    static func unconnectedLine(_ meant: [AgentHub.Unconnected]) -> String {
        guard meant.count > 1 else { return "\(meant[0].name) isn\u{2019}t connected yet. Nothing sent." }
        let names = meant.map(\.name).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let groups = names.map { name in
            let same = meant.filter { $0.name == name }
            return same.count == 1 ? name : "\(same.count) \(same[0].agent) conversations in \(same[0].folder)"
        }
        return "\(AgentOutput.either(groups, joining: "and")) aren\u{2019}t connected yet. Nothing sent."
    }

    private static func names(_ spoken: String, _ unconnected: AgentHub.Unconnected) -> Bool {
        let key = AgentHandles.matchKey(spoken)
        return !key.isEmpty && (key == AgentHandles.matchKey(unconnected.folder) || key == AgentHandles.matchKey(unconnected.name))
    }

    private static func askAction(_ reason: AgentRecipient.AskReason, mode: Mode) -> HUDErrorAction? {
        if case .unknownName = reason { .openAgents(mode.id) } else { nil }
    }

    private func finishAgent(
        state: HUDState, outcome: DictationOutcome, heard: String, body: String, transformed: String?,
        rewrite: RewriteDetails?, transitioned: Bool = false, hideAfter: Double? = nil, summary: String? = nil,
        recorded: String? = nil, facts: [HistoryEntry.Fact], awaitingReceipt awaited: (request: String, receipt: AgentReceipt)? = nil,
        actedOn: String? = nil
    ) {
        guard let host else { return }
        let traced = [FrontReadTrace.reportLabel, FrontReadTrace.readLabel, FrontReadTrace.droppedLabel]
        let facts = facts.contains { traced.contains($0.label) } ? facts : facts + frontReadFacts(host, nothingFocused: false)
        guard host.finishAgent(
            state: state, outcome: outcome, heard: heard, body: body, transformed: transformed, rewrite: rewrite,
            transitioned: transitioned, hideAfter: hideAfter, summary: summary, recorded: recorded, facts: facts,
            onRecorded: awaited.map { awaited in { [weak output] entry in
                output?.noteRecorded(entry, request: awaited.request)
            } })
        else { return }
        if let actedOn { noteActed(on: actedOn) }
        if let awaited {
            output.replayEarlyReceipts(
                request: awaited.request, receipt: awaited.receipt,
                mayStillChange: host.agents?.awaitsLateOutcome(awaited.request) == true)
        }
    }

    func speakRefusal(_ receipt: AgentReceipt, conversation: String) {
        guard let line = AgentOutput.spokenRefusal(receipt) else { return }
        host?.spokenUpdates?.refused(conversation: conversation, line)
    }
}
