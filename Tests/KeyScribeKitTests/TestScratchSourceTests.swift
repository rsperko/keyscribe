import Foundation
import Testing

struct TestScratchSourceTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static let rule = SourceRule(
        pattern: ##"\bconfstr\s*\(|\bURL\s*\.\s*temporaryDirectory\b|\.\s*itemReplacementDirectory\b|(?:[=(,\[]|\breturn\b|\b(?:fileURLWithPath|filePath|atPath|toFile|ofPath):)\s*#*"/(?:private/)?tmp/[^"\n]*\\#*\("##,
        allowed: [:],
        reason: "Tests create scratch files in the per-run FileManager.default.temporaryDirectory.",
        exempt: { $0.hasSuffix("/TestScratch.swift") },
        spansLines: true)

    @Test func testsUseTheRunsOwnScratchFolder() throws {
        var sources: [String: String] = [:]
        for directory in ["KeyScribeKitTests", "KeyScribeTests", "DownstreamSeamTests"] {
            let files = try SourceInvariants.swiftFiles(under: Self.repoRoot, in: "Tests/\(directory)")
            #expect(!files.isEmpty)
            sources.merge(files) { first, _ in first }
        }
        let found = Self.rule.violations(in: sources)
        #expect(found.isEmpty, "\(Self.rule.reason)\n\(found.joined(separator: "\n"))")
    }

    @Test func theScratchRuleCatchesSystemTempLookupsAndInterpolatedPaths() {
        let path = "Tests/KeyScribeTests/X.swift"
        for line in [
            "let path = " + #""/tmp/socket-\(pid)""#,
            "let url = URL(fileURLWithPath: " + #""/private/tmp/\(name)")"#,
            "let root = " + "URL." + "temporaryDirectory",
            "let root = try manager.url(for: " + "." + "itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)",
            "let length = " + "confstr" + "(_CS_DARWIN_USER_TEMP_DIR, nil, 0)",
        ] {
            #expect(Self.rule.violations(in: [path: line]) == ["\(path):1: \(line)"])
        }
        #expect(Self.rule.violations(in: [path: #"AgentConversation(cwd: "/tmp/\(name)")"#]).isEmpty)
    }
}
