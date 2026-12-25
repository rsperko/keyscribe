import Foundation
import KeyScribeKit
import Testing
@testable import KeyScribeApp

struct CodexHookScriptTests {
    final class Bridge {
        let root: URL
        let temporary: URL
        let script: URL
        private let requests: URL
        private let listener: Int32

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("ksh-\(UUID().uuidString.prefix(8))", isDirectory: true)
            temporary = root.appendingPathComponent("tmp", isDirectory: true)
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
            try Data("secret".utf8).write(to: root.appendingPathComponent("token"))
            requests = root.appendingPathComponent("requests")
            let curl = root.appendingPathComponent("curl")
            try Data("""
            #!/bin/sh
            printf '%s\\n' "$*" >> \(ShellWord.quoted(requests.path))
            exec /usr/bin/curl "$@"

            """.utf8).write(to: curl)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: curl.path)
            let source = try #require(CodexConnector.script)
            let filled = source.replacingOccurrences(of: "__AGENTS_DIR__", with: ShellWord.quoted(root.path))
                .replacingOccurrences(of: "__APP_NAME__", with: "App")
                .replacingOccurrences(of: "/usr/bin/curl", with: curl.path)
            script = root.appendingPathComponent("keyscribe-codex")
            try Data(filled.utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            listener = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let path = root.appendingPathComponent("bridge.sock").path
            withUnsafeMutableBytes(of: &address.sun_path) { bytes in
                for (index, byte) in path.utf8.enumerated() where index < bytes.count - 1 { bytes[index] = byte }
            }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            try #require(bound == 0)
            try #require(listen(listener, 8) == 0)
        }

        deinit {
            close(listener)
            try? FileManager.default.removeItem(at: root)
        }

        func hook(_ body: String) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [script.path, "hook", "inst-1"]
            process.environment = ["PATH": "/usr/bin:/bin", "TMPDIR": temporary.path]
            let input = Pipe()
            let output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = output
            try process.run()
            input.fileHandleForWriting.write(Data(body.utf8))
            try input.fileHandleForWriting.close()
            _ = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
        }

        func recordedRequests() throws -> [String] {
            try String(contentsOf: requests, encoding: .utf8).split(separator: "\n").map(String.init)
        }
    }

    @Test func aHookWaitsOnlyBrieflyWhenTheAppAcceptsButNeverAnswers() throws {
        let bridge = try Bridge()
        try bridge.hook(#"{"hook_event_name":"Stop","session_id":"s1","turn_id":"t1"}"#)
        let requests = try bridge.recordedRequests()
        #expect(requests.count == 1)
        #expect(requests.allSatisfy { $0.contains("--max-time 0.5 ") && !$0.contains("--retry") })
    }

    @Test func aHookThatCutsALongPayloadLeavesNoTemporaryFilesBehind() throws {
        let bridge = try Bridge()
        let long = String(repeating: "word ", count: 60_000)
        try bridge.hook(#"{"hook_event_name":"Stop","session_id":"s1","turn_id":"t1","last_assistant_message":"\#(long)"}"#)
        #expect(try FileManager.default.contentsOfDirectory(atPath: bridge.temporary.path).isEmpty)
    }
}
