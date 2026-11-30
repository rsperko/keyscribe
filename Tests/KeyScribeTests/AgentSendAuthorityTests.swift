import Foundation
import Testing
@testable import KeyScribeApp

struct AgentSendAuthorityTests {
    @Test func aSendCommitsOnlyWhileUnrevokedAndBeforeItsDeadline() {
        #expect(AgentSendAuthority(deadline: .now + .seconds(60)).isLive)
        let revoked = AgentSendAuthority(deadline: .now + .seconds(60))
        revoked.revoke()
        #expect(!revoked.isLive)
        #expect(!AgentSendAuthority(deadline: .now - .milliseconds(1)).isLive)
    }

    @Test func eachSendChecksTheAuthorityAfreshSoARevokeStopsTheNextOne() {
        let authority = AgentSendAuthority(deadline: .now + .seconds(60))
        #expect(authority.isLive)
        authority.revoke()
        #expect(!authority.isLive)
    }

    @Test func aLaunchPicksUpTheAuthorityItsHostBoundForIt() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("ks-bound-\(UUID().uuidString)")
        let revoked = AgentSendAuthority(deadline: .now + .seconds(60))
        revoked.revoke()
        await #expect(throws: HostCLI.Withdrawn.self) {
            try await AgentSendAuthority.$committing.withValue(revoked) {
                try await HostCLI.run(["/usr/bin/touch", marker.path], subcommand: "tell")
            }
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func aRevokedProcessIsNeverStarted() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("ks-withdrawn-\(UUID().uuidString)")
        let authority = AgentSendAuthority(deadline: .now + .seconds(60))
        authority.revoke()
        await #expect(throws: HostCLI.Withdrawn.self) {
            try await HostCLI.run(["/usr/bin/touch", marker.path], subcommand: "tell", authority: authority)
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        let output = try await HostCLI.run(["/usr/bin/touch", marker.path], subcommand: "tell", authority: AgentSendAuthority(deadline: .now + .seconds(60)))
        #expect(output.status == 0)
        #expect(FileManager.default.fileExists(atPath: marker.path))
        try? FileManager.default.removeItem(at: marker)
    }
}
