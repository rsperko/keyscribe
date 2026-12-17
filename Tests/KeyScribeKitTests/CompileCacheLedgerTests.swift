import Foundation
import Testing
@testable import KeyScribeKit

struct CompileCacheLedgerTests {
    private static let hash = String(repeating: "A", count: 64)
    private static let first = "\(hash)/model.milhash"
    private static let second = "\(hash)/\(hash).bundle"
    private static let empty = String(repeating: "B", count: 64)
    private static let untracked = String(repeating: "C", count: 64) + "/model.milhash"

    @Test func recordsAndMergesOnlyIdenticalOwners() {
        var ledger = CompileCacheLedger(osBuild: "26A434")
        for (fingerprint, route, path) in [("old", 1, Self.first), ("old", 1, Self.second),
                                           ("new", 1, Self.first), ("old", 2, Self.first)] {
            ledger.record(key: "model", installDirs: ["/models"], fingerprint: fingerprint, route: route, paths: [path])
        }
        #expect(ledger.entries.count == 3)
        #expect(ledger.entries.first?.paths == [Self.first, Self.second])
    }

    @Test(arguments: ["empty-fingerprint", "empty-paths", "valid", "deferred"])
    func pendingTracksWorkAndEmptyWindowsAreIgnored(scenario: String) throws {
        var ledger = CompileCacheLedger(osBuild: "26A434")
        if scenario == "deferred" {
            ledger.setPending(true)
        } else {
            ledger.record(key: "model", installDirs: ["/models"],
                          fingerprint: scenario == "empty-fingerprint" ? "" : "original", route: 1,
                          paths: scenario == "empty-paths" ? [] : [Self.first])
        }
        let persisted = try JSONDecoder().decode(CompileCacheLedger.self, from: JSONEncoder().encode(ledger))
        #expect(persisted.pending == ["valid", "deferred"].contains(scenario))
        #expect(persisted.entries.count == (scenario == "valid" ? 1 : 0))
        let plan = persisted.reconcile(listing: [Self.first], sweep: false) { _ in true }
        #expect(!plan.ledger.pending)
        #expect(!plan.ledger.swept)
    }

    @Test(arguments: ["live", "fingerprint", "route", "missing", "shared", "sweep", "vanished"])
    func reconcilesOwnership(scenario: String) {
        var ledger = CompileCacheLedger(osBuild: "26A434")
        let invalid = "not-a-hash/model.milhash"
        ledger.record(key: "model", installDirs: ["/models"], fingerprint: "original", route: 1,
                      paths: [Self.first, Self.second, invalid])
        if scenario == "shared" {
            ledger.record(key: "other", installDirs: ["/other"], fingerprint: "current", route: 1, paths: [Self.first, Self.untracked])
        }
        var listing: Set<String> = [Self.first, Self.second, Self.empty, Self.untracked, invalid]
        if scenario == "vanished" { listing.remove(Self.second) }
        let fingerprint = scenario == "missing" ? "" : (["fingerprint", "shared"].contains(scenario) ? "new" : "original")
        let route = scenario == "route" ? 2 : 1
        let plan = ledger.reconcile(listing: listing, sweep: scenario == "sweep") { entry in
            entry.key == "other" || (!fingerprint.isEmpty && entry.fingerprint == fingerprint && entry.route == route)
        }
        let deleted: Set<String>
        let retained: Set<String>
        switch scenario {
        case "fingerprint", "route", "missing": (deleted, retained) = ([Self.first, Self.second], [])
        case "shared": (deleted, retained) = ([Self.second], [Self.first, Self.untracked])
        case "sweep": (deleted, retained) = ([Self.empty, Self.untracked], [Self.first, Self.second])
        case "vanished": (deleted, retained) = ([], [Self.first])
        default: (deleted, retained) = ([], [Self.first, Self.second])
        }
        #expect(plan.delete == deleted)
        #expect(Set(plan.ledger.entries.flatMap(\.paths)) == retained)
        #expect(plan.ledger.entries.count == (retained.isEmpty ? 0 : 1))
        #expect(plan.ledger.swept == (scenario == "sweep"))
        if scenario == "sweep" {
            #expect(plan.ledger.reconcile(listing: listing, sweep: true, isLive: { _ in true }).delete.isEmpty)
        }
    }

    @Test func aModelIsCompiledWhileALiveEntryForItsInstallAndRouteHasAllItsPaths() {
        var ledger = CompileCacheLedger(osBuild: "26A434")
        ledger.record(key: "model", installDirs: ["/b", "/a"], fingerprint: "current", route: 2, paths: [Self.first, Self.second])
        ledger.record(key: "stale", installDirs: ["/s"], fingerprint: "old", route: 1, paths: [Self.first])
        ledger.record(key: "partial", installDirs: ["/p"], fingerprint: "current", route: 1, paths: [Self.untracked])
        let compiled = ledger.compiled(listing: [Self.first, Self.second]) { $0.fingerprint == "current" }
        #expect(compiled == [CompileCacheLedger.Compiled(key: "model", installDirs: ["/a", "/b"], route: 2)])
    }

    @Test func aFailedWindowKeepsItsPathsForCleanupButIsNeverCompiledUntilALaterSuccess() {
        var ledger = CompileCacheLedger(osBuild: "26A434")
        ledger.record(key: "model", installDirs: ["/m"], fingerprint: "current", route: 1, paths: [Self.first], succeeded: false)
        #expect(ledger.entries.map(\.paths) == [[Self.first]])
        #expect(ledger.hasFailedEntry(for: "model"))
        #expect(ledger.compiled(listing: [Self.first]) { _ in true }.isEmpty)
        #expect(ledger.reconcile(listing: [Self.first], sweep: true) { _ in true }.delete.isEmpty)
        ledger.record(key: "model", installDirs: ["/m"], fingerprint: "current", route: 1, paths: [])
        #expect(!ledger.hasFailedEntry(for: "model"))
        #expect(ledger.compiled(listing: [Self.first]) { _ in true }
            == [CompileCacheLedger.Compiled(key: "model", installDirs: ["/m"], route: 1)])
    }

    @Test func aFailedWindowMarksTheEntryItJoins() {
        var ledger = CompileCacheLedger(osBuild: "26A434")
        ledger.record(key: "model", installDirs: ["/m"], fingerprint: "current", route: 1, paths: [Self.first])
        ledger.record(key: "model", installDirs: ["/m"], fingerprint: "current", route: 1, paths: [Self.second], succeeded: false)
        #expect(ledger.entries.count == 1)
        #expect(ledger.hasFailedEntry(for: "model"))
        #expect(ledger.compiled(listing: [Self.first, Self.second]) { _ in true }.isEmpty)
    }
}
