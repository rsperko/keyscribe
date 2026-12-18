import Foundation
import Testing
@testable import KeyScribeApp

@MainActor
private final class Probe {
    var events: [String] = []
    var trusted = false
    var outcome: TCCResetOutcome = .reset
    var pending: CheckedContinuation<TCCResetOutcome, Never>?
    var holdsReset = false

    func makeRecovery(bundleID: String? = "com.example.dictation") -> AccessibilityRecovery {
        AccessibilityRecovery(
            isTrusted: { self.trusted },
            bundleID: bundleID,
            resetService: { service, bundleID in
                self.events.append("reset:\(service):\(bundleID)")
                guard self.holdsReset else { return self.outcome }
                return await withCheckedContinuation { self.pending = $0 }
            },
            requestAccess: { self.events.append("request") })
    }
}

@MainActor
struct AccessibilityRecoveryTests {
    @Test func trustedAtClickTimeNeitherResetsNorRequests() async {
        let probe = Probe()
        probe.trusted = true
        let recovery = probe.makeRecovery()

        await recovery.request()

        #expect(probe.events.isEmpty)
        #expect(!recovery.didAttemptReset)
    }

    @Test func untrustedResetsOnlyItsOwnAccessibilityEntryBeforeRequesting() async {
        let probe = Probe()
        let recovery = probe.makeRecovery()

        await recovery.request()

        #expect(probe.events == ["reset:Accessibility:com.example.dictation", "request"])
        #expect(recovery.didAttemptReset)
        #expect(!recovery.resetFailed)
    }

    @Test func missingBundleIDRequestsWithoutResetting() async {
        let probe = Probe()
        let recovery = probe.makeRecovery(bundleID: nil)

        await recovery.request()

        #expect(probe.events == ["request"])
        #expect(!recovery.didAttemptReset)
    }

    @Test func aLaterClickInTheSameProcessNeverResetsAgain() async {
        let probe = Probe()
        let recovery = probe.makeRecovery()

        await recovery.request()
        await recovery.request()

        #expect(probe.events == ["reset:Accessibility:com.example.dictation", "request", "request"])
    }

    @Test func overlappingClicksRunASingleReset() async {
        let probe = Probe()
        probe.holdsReset = true
        let recovery = probe.makeRecovery()

        let first = Task { await recovery.request() }
        await waitFor { probe.pending != nil }
        #expect(recovery.isResetting)
        await recovery.request()
        probe.pending?.resume(returning: .reset)
        await first.value

        #expect(probe.events == ["reset:Accessibility:com.example.dictation", "request"])
        #expect(!recovery.isResetting)
    }

    @Test(arguments: [TCCResetOutcome.failed(exitCode: 1), .timedOut, .launchFailed])
    func anUnsuccessfulResetIsReportedAndStillRequests(outcome: TCCResetOutcome) async {
        let probe = Probe()
        probe.outcome = outcome
        let recovery = probe.makeRecovery()

        await recovery.request()

        #expect(recovery.resetFailed)
        #expect(probe.events.last == "request")
    }

    @Test func boundedRunnerReportsACleanExitAsReset() async {
        let outcome = await ResetTool.runBounded(URL(fileURLWithPath: "/usr/bin/true"), [], timeoutSeconds: 3600)
        #expect(outcome == .reset)
    }

    @Test func boundedRunnerReportsANonZeroExit() async {
        let outcome = await ResetTool.runBounded(URL(fileURLWithPath: "/usr/bin/false"), [], timeoutSeconds: 3600)
        #expect(outcome == .failed(exitCode: 1))
    }

    @Test func boundedRunnerTerminatesAProcessThatOutlivesItsBudget() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ks-reset-\(UUID().uuidString)")
        defer {
            if let pid = recordedPID(in: file) { _ = kill(pid, SIGKILL) }
            try? FileManager.default.removeItem(at: file)
        }
        let outcome = await finishes {
            await ResetTool.runBounded(
                URL(fileURLWithPath: "/bin/sh"), ["-c", "echo $$ > '\(file.path)'; exec sleep 600"], timeoutSeconds: 0.2)
        }
        let result = try #require(outcome, "Reset tool did not return after its deadline")
        #expect(result == .timedOut)
        if let pid = recordedPID(in: file) {
            #expect(await waitFor { kill(pid, 0) == -1 && errno == ESRCH })
        }
    }

    @Test func boundedRunnerReportsAnExecutableThatCannotLaunch() async {
        let missing = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")
        let outcome = await ResetTool.runBounded(missing, [], timeoutSeconds: 3600)
        #expect(outcome == .launchFailed)
    }
}
