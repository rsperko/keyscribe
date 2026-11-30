import Foundation
import KeyScribeKit
import Testing
@testable import KeyScribeApp

struct AgentRecencyStoreTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ks-recency-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func whatIsSavedLoadsBackWithItsSchemaVersion() throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AgentRecencyStore(directory: directory)
        let at = Date(timeIntervalSince1970: 1_000)
        let recency = AgentRecency(dictated: ["a": at], used: ["b": at], historySeeded: true)
        store.save(recency)
        store.flush()
        #expect(store.load() == recency)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any]
        #expect(saved?["schema_version"] as? Int == AgentRecencyStore.schemaVersion)
    }

    @Test func aFileANewerVersionSavedIsNeverWrittenOver() throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AgentRecencyStore(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let newer = Data(#"{"schema_version":99,"recency":{"dictated":{},"used":{}},"more":1}"#.utf8)
        try newer.write(to: store.url)
        #expect(store.load() == AgentRecency())
        store.save(AgentRecency(dictated: ["a": Date(timeIntervalSince1970: 1)]))
        store.flush()
        #expect(try Data(contentsOf: store.url) == newer)
    }

    @Test func aFileItCannotReadIsReplacedSinceItHoldsOnlyWhatTheAppSaw() throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AgentRecencyStore(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: store.url)
        #expect(store.load() == AgentRecency())
        let recency = AgentRecency(dictated: ["a": Date(timeIntervalSince1970: 1)])
        store.save(recency)
        store.flush()
        #expect(store.load() == recency)
    }

    @Test func aFileTheFirstSchemaSavedLoadsItsDictationsAndStillNeedsItsHistorySeed() throws {
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AgentRecencyStore(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"schema_version":1,"recency":{"first_seen":{"a":1},"dictated":{"a":2},"gone_since":{"b":3}}}"#.utf8).write(to: store.url)
        let loaded = store.load()
        #expect(loaded.dictated == ["a": Date(timeIntervalSince1970: 2)])
        #expect(!loaded.historySeeded)
    }
}
