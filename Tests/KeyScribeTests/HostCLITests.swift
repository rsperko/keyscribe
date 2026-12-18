import Foundation
import Testing
@testable import KeyScribeApp

struct HostCLITests {
    private static func scratch() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hostcli-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func gone(_ pid: Int32) async -> Bool {
        await waitFor { kill(pid, 0) != 0 && errno == ESRCH }
    }

    private static func grandchildPid(in file: URL) async -> Int32? {
        await waitFor { recordedPID(in: file) != nil }
        return recordedPID(in: file)
    }

    @Test func standardOutputAndStandardErrorStaySeparate() async throws {
        let output = try await HostCLI.run(["/bin/sh", "-c", "echo '{\"ok\":true}'; echo warning >&2; exit 3"], subcommand: "list")
        #expect(output.status == 3)
        #expect(String(decoding: output.stdout, as: UTF8.self) == "{\"ok\":true}\n")
        #expect(output.stderr == "warning\n")
        #expect(!output.truncated)
    }

    @Test func contentGoesThroughStandardInputNotTheArguments() async throws {
        let text = String(repeating: "dictated words; $(rm -rf ~) \"quoted\"\n", count: 5000)
        let output = try await HostCLI.run(["/bin/cat"], subcommand: "tell", input: Data(text.utf8))
        #expect(String(decoding: output.stdout, as: UTF8.self) == text)
    }

    @Test func withoutInputTheProgramReadsNothing() async throws {
        let output = try await HostCLI.run(["/bin/cat"], subcommand: "list", timeout: .seconds(60))
        #expect(output.stdout.isEmpty)
        #expect(output.status == 0)
    }

    @Test func outputPastTheLimitIsDroppedAndMarked() async throws {
        let output = try await HostCLI.run(["/bin/sh", "-c", "head -c 200000 /dev/zero"], subcommand: "show", limit: 1000)
        #expect(output.stdout.count == 1000)
        #expect(output.truncated)
        #expect(output.status == 0)
    }

    @Test func aProgramPastItsDeadlineIsKilledWithEverythingItStarted() async throws {
        let file = Self.scratch().appendingPathComponent("pid")
        defer {
            if let pid = recordedPID(in: file) { _ = kill(pid, SIGKILL) }
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        let outcome = await finishes {
            await #expect(throws: HostCLI.Failure.timedOut("wait")) {
                try await HostCLI.run(
                    ["/bin/sh", "-c", "sleep 600 & echo $! > '\(file.path)'; wait"], subcommand: "wait", timeout: .milliseconds(500),
                    grace: .milliseconds(200))
            }
            return true
        }
        _ = try #require(outcome, "HostCLI did not return after the program's deadline")
        let grandchild = try #require(recordedPID(in: file))
        #expect(await Self.gone(grandchild))
    }

    @Test func cancellingTheCallKillsTheProgramAndEverythingItStarted() async throws {
        let file = Self.scratch().appendingPathComponent("pid")
        let task = Task {
            try await HostCLI.run(["/bin/sh", "-c", "sleep 30 & echo $! > '\(file.path)'; wait"], subcommand: "events", timeout: .seconds(30))
        }
        let grandchild = try #require(await Self.grandchildPid(in: file))
        task.cancel()
        await #expect(throws: HostCLI.Failure.cancelled("events")) { try await task.value }
        #expect(await Self.gone(grandchild))
    }

    @Test func aGrandchildHoldingTheOutputOpenDoesNotHoldTheCallPastItsGrace() async throws {
        let file = Self.scratch().appendingPathComponent("pid")
        defer {
            if let pid = recordedPID(in: file) { _ = kill(pid, SIGKILL) }
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        let outcome = await finishes {
            try? await HostCLI.run(
                ["/bin/sh", "-c", "echo done; sleep 600 & echo $! > '\(file.path)'; exit 0"],
                subcommand: "open", timeout: .seconds(600), grace: .milliseconds(300))
        }
        let completed = try #require(outcome, "HostCLI waited for the background child's pipes to close")
        let output = try #require(completed)
        #expect(String(decoding: output.stdout, as: UTF8.self) == "done\n")
        #expect(output.status == 0)
        let grandchild = try #require(recordedPID(in: file))
        #expect(await Self.gone(grandchild))
    }

    @Test func failuresNameTheSubcommandAndNeverTheArguments() async {
        await #expect(throws: HostCLI.Failure.couldNotStart("thread tell")) {
            try await HostCLI.run(["/nonexistent/bb", "thread", "tell", "secret dictation"], subcommand: "thread tell")
        }
        await #expect(throws: HostCLI.Failure.couldNotStart("ls")) {
            try await HostCLI.run(["relative/rex", "ls"], subcommand: "ls")
        }
        #expect(!HostCLI.Failure.timedOut("thread tell").description.contains("secret"))
        #expect(HostCLI.Failure.timedOut("thread tell").description == "thread tell did not finish in time")
    }

    @Test func onlyTheGivenEnvironmentReachesTheProgram() async throws {
        let output = try await HostCLI.run(["/usr/bin/env"], subcommand: "env", environment: ["ONLY": "this"])
        #expect(String(decoding: output.stdout, as: UTF8.self) == "ONLY=this\n")
    }
}
