import Foundation
import KeyScribeKit
import Testing
@testable import KeyScribeApp

@MainActor
struct PiDiscoveryTests {
    final class Processes: @unchecked Sendable {
        var running: Set<Int> = [10, 11]
        var starts: [Int: TimeInterval] = [10: 1_700_000_000, 11: 1_700_000_050]
        func isRunning(_ pid: Int) -> Bool { running.contains(pid) }
        func start(_ pid: Int) -> ProcessStart.Reading { starts[pid].map { .started(milliseconds: Int($0 * 1000)) } ?? .gone }
        var found = AgentProcesses.Found()
    }

    final class DuringScan: @unchecked Sendable {
        var deliver: (@MainActor () -> Void)?
    }

    private func make(_ processes: Processes = Processes()) -> ExtensionDiscovery {
        ExtensionDiscovery(kind: .pi, processStart: processes.start, isRunning: processes.isRunning, processes: { _ in processes.found })
    }

    private func hello(_ session: String, pid: Int = 10, cwd: String? = "/src/api", title: String? = nil, idle: Bool = true, features: [String] = ["readiness"]) -> AgentEvent {
        .hello(.init(
            protocolVersion: 2, agent: "pi", agentVersion: "", instance: "i\(pid)", session: session, pid: pid, features: features, title: title,
            idle: idle, gap: false, cwd: cwd))
    }

    @Test func aHelloAnnouncesASessionWithItsProcessStartAsItsStartTime() async {
        let discovery = make()
        discovery.observe(hello("s1", title: "frontend"))
        let found = await discovery.scan(rereadingTitles: false)
        #expect(found == .found([AgentSession(
            agent: "pi", id: "s1", pid: 10, cwd: "/src/api", explicitName: "frontend", state: .idle, startedAt: 1_700_000_000_000)]))
    }

    @Test func anOpenDialogShowsAsADialogUntilItClosesWhateverTheTurnDoes() async {
        let discovery = make()
        func state() async -> AgentLiveState? {
            if case .found(let sessions, _) = await discovery.scan(rereadingTitles: false) { return sessions.first?.state }
            return nil
        }
        discovery.observe(hello("s1", idle: false))
        discovery.observe(.waiting(session: "s1", prompt: AgentPrompt(title: "Allow?")))
        #expect(await state() == .userDialog)
        discovery.observe(.turnStarted(session: "s1", turn: "2"))
        #expect(await state() == .userDialog)
        discovery.observe(.waiting(session: "s1", prompt: nil))
        #expect(await state() == .working)
        discovery.observe(.waiting(session: "s1", prompt: AgentPrompt()))
        discovery.observe(.turnComplete(session: "s1", reason: "complete", answer: ""))
        #expect(await state() == .userDialog)
        discovery.observe(.waiting(session: "s1", prompt: nil))
        #expect(await state() == .idle)
        discovery.observe(.hello(.init(
            protocolVersion: 2, agent: "pi", agentVersion: "", instance: "i10", session: "s1", pid: 10, idle: true,
            waiting: AgentPrompt(title: "Which?"))))
        #expect(await state() == .userDialog)
    }

    @Test func aBusyHelloAndTurnEventsSetTheState() async {
        let discovery = make()
        discovery.observe(hello("s1", idle: false))
        #expect(await discovery.scan(rereadingTitles: false) == .found([AgentSession(agent: "pi", id: "s1", pid: 10, cwd: "/src/api", state: .working, startedAt: 1_700_000_000_000)]))
        discovery.observe(.turnComplete(session: "s1", reason: "complete", answer: ""))
        #expect(sessions(await discovery.scan(rereadingTitles: false)).map(\.state) == [.idle])
        discovery.observe(.turnStarted(session: "s1", turn: "t2"))
        #expect(sessions(await discovery.scan(rereadingTitles: false)).map(\.state) == [.working])
    }

    @Test func aHelloWithoutReadinessIsNotAssumedIdle() async {
        let discovery = make()
        discovery.observe(hello("s1", idle: true, features: []))
        #expect(sessions(await discovery.scan(rereadingTitles: false)).map(\.state) == [.working])
    }

    @Test func aTitleEventRenamesTheSessionAndAnEmptyOneClearsIt() async {
        let discovery = make()
        discovery.observe(hello("s1", title: "frontend"))
        discovery.observe(.title(session: "s1", text: "backend"))
        #expect(sessions(await discovery.scan(rereadingTitles: false)).map(\.explicitName) == ["backend"])
        discovery.observe(.title(session: "s1", text: ""))
        #expect(sessions(await discovery.scan(rereadingTitles: false)).map(\.explicitName) == [nil])
    }

    @Test func aNewSessionOnTheSameProcessReplacesTheOldOne() async {
        let discovery = make()
        discovery.observe(hello("s1"))
        discovery.observe(hello("s2", cwd: "/src/docs"))
        let found = sessions(await discovery.scan(rereadingTitles: false))
        #expect(found.map(\.id) == ["s2"])
        #expect(found.map(\.cwd) == ["/src/docs"])
    }

    @Test func extensionDiscoveryKeepsEveryConnectorInOneProcessUntilEitherProcessExits() async {
        let processes = Processes()
        processes.running = [10, 11, 12]
        let candidate = AgentCandidate(agent: "pi", pid: 10, startedAt: nil, cwd: "/src/api", setup: "/setup")
        processes.found = .init(candidates: [candidate])
        let discovery = make(processes)
        func greet(_ id: String, connector: Int?) {
            discovery.observe(.hello(.init(protocolVersion: 3, agent: "pi", agentVersion: "", instance: id,
                                           session: id, pid: 10, connectorPid: connector)))
        }
        var previous: [AgentSession] = []
        for (running, greetings, listed, unmatched): (Set<Int>, [(String, Int?)], [String], Bool) in [
            ([10, 11, 12], [], [], true),
            ([10, 11, 12], [("s1", 11), ("s2", 12)], ["s1", "s2"], false),
            ([10, 11, 12], [("s3", 11)], ["s2", "s3"], false),
            ([10, 11], [], ["s3"], false),
            ([10], [], [], true),
            ([10, 12], [("s4", 12)], ["s4"], false),
            ([12], [], [], false),
            ([10], [("legacy", nil)], ["legacy"], false),
            ([10], [("legacyNew", nil)], ["legacyNew"], false),
            ([], [], [], false),
        ] {
            processes.running = running
            processes.found = .init(candidates: running.contains(10) ? [candidate] : [])
            for (id, connector) in greetings { greet(id, connector: connector) }
            guard case .found(let sessions, let extras) = await discovery.scan(rereadingTitles: false) else {
                Issue.record("scan not found"); return
            }
            #expect(sessions.map(\.id) == listed)
            #expect(discovery.current(previous).map(\.id) == previous.map(\.id).filter(listed.contains))
            previous = sessions
            #expect(sessions.allSatisfy { $0.pid == 10 && $0.setup == "/setup" })
            #expect(extras.candidates == (unmatched ? [candidate] : []))
            #expect(discovery.watchedProcesses.isSubset(of: running))
        }
    }

    @Test func aSecondHelloForTheSameSessionKeepsItsStartTimeAndUpdatesTheRest() async {
        let processes = Processes()
        let discovery = make(processes)
        discovery.observe(hello("s1", title: "one"))
        processes.starts[10] = 1_700_000_999
        discovery.observe(hello("s1", title: "two", idle: false))
        let found = sessions(await discovery.scan(rereadingTitles: false))
        #expect(found.map(\.startedAt) == [1_700_000_000_000])
        #expect(found.map(\.explicitName) == ["two"])
        #expect(found.map(\.state) == [.working])
    }

    @Test func aSessionWhoseProcessIsGoneLeavesTheList() async {
        let processes = Processes()
        let discovery = make(processes)
        discovery.observe(hello("s1", pid: 10))
        discovery.observe(hello("s2", pid: 11, cwd: "/src/docs"))
        processes.running = [11]
        #expect(sessions(await discovery.scan(rereadingTitles: false)).map(\.id) == ["s2"])
        processes.running = []
        #expect(await discovery.scan(rereadingTitles: false) == .found([]))
    }

    @Test func aHelloArrivingWhileAScanIsCheckingProcessesSurvivesIt() async {
        let during = DuringScan()
        let discovery = ExtensionDiscovery(kind: .pi,
            processStart: Processes().start,
            isRunning: { pid in
                DispatchQueue.main.async { MainActor.assumeIsolated { during.deliver?() } }
                return pid != 99
            }, processes: { _ in AgentProcesses.Found() })
        discovery.observe(hello("s1", pid: 10))
        discovery.observe(hello("gone", pid: 99))
        let late = hello("s2", pid: 11, cwd: "/src/docs")
        during.deliver = { discovery.observe(late) }
        #expect(sessions(await discovery.scan(rereadingTitles: false)).map(\.id) == ["s1", "s2"])
    }

    @Test func aHelloWhoseProcessStartCannotBeReadHasNoStartTimeUntilALaterHelloReadsIt() async {
        let processes = Processes()
        processes.starts = [:]
        let discovery = make(processes)
        discovery.observe(hello("s1", cwd: nil))
        let found = sessions(await discovery.scan(rereadingTitles: false))
        #expect(found.map(\.startedAt) == [nil])
        #expect(found.map(\.cwd) == [""])
        processes.starts[10] = 1_700_000_000
        discovery.observe(hello("s1", cwd: nil))
        #expect(sessions(await discovery.scan(rereadingTitles: false)).map(\.startedAt) == [1_700_000_000_000])
    }

    @Test func aHelloForAKnownSessionFromAnotherProcessTakesThatProcessesStartTime() async {
        let processes = Processes()
        let discovery = make(processes)
        discovery.observe(hello("s1", pid: 10))
        discovery.observe(hello("s1", pid: 11))
        let found = sessions(await discovery.scan(rereadingTitles: false))
        #expect(found.map { ($0.pid, $0.startedAt) }.map { "\($0.0 ?? 0) \($0.1 ?? 0)" } == ["11 1700000050000"])
    }

    @Test func retiringForgetsOnlyTheRetiredSessions() async {
        let discovery = make()
        discovery.observe(hello("s1", pid: 10))
        discovery.observe(hello("s2", pid: 11))
        discovery.retire(sessions: ["s1"])
        #expect(sessions(await discovery.scan(rereadingTitles: false)).map(\.id) == ["s2"])
    }

    private func candidate(_ pid: Int, started seconds: TimeInterval, setup: String = "/u/.pi/agent") -> AgentCandidate {
        AgentCandidate(agent: "pi", pid: pid, startedAt: Int(seconds * 1000), cwd: "/src/atlas", setup: setup, tty: "/dev/ttys001")
    }

    @Test func aRunningPiWithoutAConnectorIsACandidateWithItsOwnSetup() async {
        let processes = Processes()
        processes.found = AgentProcesses.Found(candidates: [candidate(12, started: 1_700_000_100, setup: "/u/pi-work")])
        let discovery = make(processes)
        let scan = await discovery.scan(rereadingTitles: false)
        #expect(scan == .found([], AgentScanExtras(candidates: [candidate(12, started: 1_700_000_100, setup: "/u/pi-work")], setups: ["/u/pi-work"])))
    }

    @Test func aHelloIdentifiesItsCandidateByProcessAndStartAndTakesItsSetup() async {
        let processes = Processes()
        processes.found = AgentProcesses.Found(candidates: [candidate(10, started: 1_700_000_000, setup: "/u/pi-work")])
        let discovery = make(processes)
        discovery.observe(hello("s1", pid: 10))
        guard case .found(let found, let extras) = await discovery.scan(rereadingTitles: false) else { Issue.record("unreadable"); return }
        #expect(found.map(\.setup) == ["/u/pi-work"])
        #expect(extras.candidates.isEmpty)
        #expect(extras.setups == ["/u/pi-work"])
    }

    @Test func aReconnectingHelloKeepsTheSetupItsProcessGaveUntilTheNextScan() async {
        let processes = Processes()
        processes.found = AgentProcesses.Found(candidates: [candidate(10, started: 1_700_000_000, setup: "/u/pi-work")])
        let discovery = make(processes)
        discovery.observe(hello("s1", pid: 10))
        _ = await discovery.scan(rereadingTitles: false)
        discovery.observe(hello("s1", pid: 10))
        #expect(discovery.listed("s1")?.setup == "/u/pi-work")
        discovery.observe(hello("s1", pid: 11))
        #expect(discovery.listed("s1")?.setup == nil)
    }

    @Test func aReusedProcessIdWithAnotherStartIsNotTheSameConversation() async {
        let processes = Processes()
        processes.found = AgentProcesses.Found(candidates: [candidate(10, started: 1_700_009_000)])
        let discovery = make(processes)
        discovery.observe(hello("s1", pid: 10))
        guard case .found(let found, let extras) = await discovery.scan(rereadingTitles: false) else { Issue.record("unreadable"); return }
        #expect(found.map(\.setup) == [nil])
        #expect(extras.candidates.map(\.pid) == [10])
    }

    @Test func processesThatCouldNotBeReadAreAPartialResultNotAnEmptyOne() async {
        let processes = Processes()
        processes.found = AgentProcesses.Found(candidates: [candidate(11, started: 1_700_000_050)], stale: true)
        let discovery = make(processes)
        guard case .found(_, let stale) = await discovery.scan(rereadingTitles: false) else { Issue.record("unreadable"); return }
        #expect(stale.problem == ExtensionDiscovery.partialProblem(.pi))
        #expect(stale.candidates.map(\.pid) == [11])
        processes.found = AgentProcesses.Found(candidates: [candidate(12, started: 1_700_000_060)], unreadable: [11])
        guard case .found(_, let partial) = await discovery.scan(rereadingTitles: false) else { Issue.record("unreadable"); return }
        #expect(partial.problem == ExtensionDiscovery.partialProblem(.pi))
        processes.found = AgentProcesses.Found(candidates: [candidate(12, started: 1_700_000_060)])
        guard case .found(_, let whole) = await discovery.scan(rereadingTitles: false) else { Issue.record("unreadable"); return }
        #expect(whole.problem == nil)
    }

    @Test func aQuietHelloKeepsTheNameTheConversationAlreadyHad() async {
        let discovery = make()
        discovery.observe(hello("s1", pid: 10, title: "frontend"))
        var quiet = AgentEvent.Hello(protocolVersion: 3, agent: "pi", agentVersion: "", instance: "i1", session: "s1", pid: 10, cwd: "/src/atlas")
        quiet.quiet = true
        discovery.observe(.hello(quiet))
        #expect(sessions(await discovery.scan(rereadingTitles: false)).first?.explicitName == "frontend")
    }

    @Test func eventsForUnknownSessionsAndRequestEventsChangeNothing() async {
        let discovery = make()
        discovery.observe(.turnStarted(session: "ghost", turn: "t1"))
        discovery.observe(.title(session: "ghost", text: "x"))
        discovery.observe(.submitted(request: "r1", turn: "t1"))
        #expect(await discovery.scan(rereadingTitles: false) == .found([]))
    }

    @Test func aRememberedNameStaysReservedWhileItsProcessStartMatches() {
        let processes = Processes()
        let discovery = make(processes)
        #expect(discovery.stillRunning(RememberedName(name: "api", pid: 10, startedAt: 1_700_000_000_000, native: nil, agent: "pi")))
        #expect(!discovery.stillRunning(RememberedName(name: "api", pid: 10, startedAt: 1_600_000_000_000, native: nil, agent: "pi")))
        #expect(!discovery.stillRunning(RememberedName(name: "api", pid: 12, startedAt: 1_700_000_000_000, native: nil, agent: "pi")))
    }

    private func sessions(_ scan: AgentScan) -> [AgentSession] {
        if case .found(let sessions, _) = scan { return sessions.sorted { $0.id < $1.id } }
        return []
    }

    @Test func aConnectedPiWhoseProcessCannotBeReadTakesItsFolderFromItsInstallation() async {
        let processes = Processes()
        processes.found = AgentProcesses.Found(candidates: [], unreadable: [10])
        let discovery = ExtensionDiscovery(kind: .pi,
            processStart: processes.start, isRunning: processes.isRunning, processes: { _ in processes.found },
            folder: { $0 == "inst-work" ? "/Users/a/pi-work" : nil })
        discovery.observe(.hello(.init(
            protocolVersion: 2, agent: "pi", agentVersion: "", instance: "i10", session: "s1", pid: 10, idle: true, installation: "inst-work")))
        guard case .found(let sessions, let extras) = await discovery.scan(rereadingTitles: false) else {
            Issue.record("expected sessions")
            return
        }
        #expect(sessions.map(\.setup) == ["/Users/a/pi-work"])
        #expect(extras.setups == ["/Users/a/pi-work"])
        #expect(extras.problem == ExtensionDiscovery.partialProblem(.pi))
    }

    @Test func theInstallationsFolderOutranksWhatTheProcessSeemedToUse() async {
        let processes = Processes()
        processes.found = AgentProcesses.Found(candidates: [
            AgentCandidate(agent: "pi", pid: 10, startedAt: 1_700_000_000_000, cwd: "/src/api", setup: "/Users/a/.pi/agent"),
        ])
        let discovery = ExtensionDiscovery(kind: .pi,
            processStart: processes.start, isRunning: processes.isRunning, processes: { _ in processes.found }, folder: { _ in "/Users/a/pi-work" })
        discovery.observe(.hello(.init(
            protocolVersion: 2, agent: "pi", agentVersion: "", instance: "i10", session: "s1", pid: 10, idle: true, installation: "inst-work")))
        guard case .found(let sessions, _) = await discovery.scan(rereadingTitles: false) else { return }
        #expect(sessions.map(\.setup) == ["/Users/a/pi-work"])
    }

    @Test func aFolderTheLoginShellNamesIsListedWithoutAnyConversation() async {
        let processes = Processes()
        let discovery = ExtensionDiscovery(kind: .pi,
            processStart: processes.start, isRunning: processes.isRunning, processes: { _ in processes.found }, declared: { "/Users/a/pi-shell" })
        guard case .found(_, let extras) = await discovery.scan(rereadingTitles: false) else { return }
        #expect(extras.setups == ["/Users/a/pi-shell"])
    }
}

struct ProcessStartTests {
    @Test func theCurrentProcessHasAStartTimeAndAMissingOneIsGone() {
        guard case .started(let at) = ProcessStart.read(pid: Int(getpid())) else {
            Issue.record("own process not found")
            return
        }
        #expect(at <= Int(Date().timeIntervalSince1970 * 1000))
        #expect(at > Int((Date().timeIntervalSince1970 - 86_400) * 1000))
        #expect(ProcessStart.read(pid: 999_999) == .gone)
        #expect(ProcessStart.isRunning(pid: Int(getpid())))
        #expect(!ProcessStart.isRunning(pid: 999_999))
    }

    @Test func aRememberedProcessStillRunsWhenItsStartTimeIsWithinTheLead() {
        guard case .started(let at) = ProcessStart.read(pid: Int(getpid())) else {
            Issue.record("own process not found")
            return
        }
        let recorded = at
        let name = { (startedAt: Int) in RememberedName(name: "x", pid: Int(getpid()), startedAt: startedAt, native: nil, agent: "") }
        #expect(ProcessStart.stillRunning(name(recorded), lead: 1))
        #expect(ProcessStart.stillRunning(name(recorded + 60_000), lead: 120))
        #expect(!ProcessStart.stillRunning(name(recorded + 60_000), lead: 1))
        #expect(!ProcessStart.stillRunning(name(recorded - 5_000), lead: 120))
        #expect(!ProcessStart.stillRunning(RememberedName(name: "x", pid: 999_999, startedAt: recorded, native: nil, agent: ""), lead: 120))
    }
}
