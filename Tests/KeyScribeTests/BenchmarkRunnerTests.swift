import Foundation
import Testing
@testable import KeyScribeApp

struct BenchmarkRunnerTests {
    @Test func unbuiltEngineReplacesStaleScoresWithClipFailures() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = "unknown-test-engine"
        let manifest = """
        {"schemaVersion": 1, "clips": [{"id": "a", "text": "first"}, {"id": "b", "text": "second"}]}
        """
        try Data(manifest.utf8).write(to: dir.appendingPathComponent("manifest.json"))
        let resultURL = dir.appendingPathComponent("results.json")
        let scored = """
        {
          "engines": {"\(engine)": {"clips": 1}, "other": {"clips": 1}},
          "clips": {"\(engine)": {"a": {"werBiased": 0}}, "other": {"a": {"werBiased": 0}}},
          "transcripts": {"\(engine)": {"a": {"biased": "first"}}, "other": {"a": {"biased": "first"}}}
        }
        """
        try Data(scored.utf8).write(to: resultURL)

        let ok = await BenchmarkRunner.run(dir: dir, only: [engine])

        #expect(!ok)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: resultURL)) as? [String: Any])
        for section in ["engines", "clips", "transcripts"] {
            let rows = try #require(json[section] as? [String: Any])
            #expect(rows.keys.sorted() == ["other"])
        }
        #expect(json["failures"] as? [String: [String: String]] == [
            engine: ["a": "not installed or unknown engine", "b": "not installed or unknown engine"]
        ])
    }
}
