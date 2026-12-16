import Foundation
import Testing
@testable import KeyScribeApp

struct CoreMLCompileCacheTests {
    enum ReconcileOrder: CaseIterable, Sendable { case before, during, after }

    @Test func reinstallAndRemoveTwoModels() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let a = fixture.model("a")
        let b = fixture.model("b")
        try await fixture.install(a, hash: "A")
        #expect(try fixture.hashes() == [Fixture.hash("A")])
        try await fixture.install(b, hash: "B")
        #expect(try fixture.hashes() == [Fixture.hash("A"), Fixture.hash("B")])

        let oldInstall = fixture.root.appendingPathComponent("old-install")
        try FileManager.default.moveItem(at: a, to: oldInstall)
        try FileManager.default.copyItem(at: oldInstall, to: a)
        try await fixture.install(a, hash: "C")
        #expect(try fixture.hashes() == [Fixture.hash("C"), Fixture.hash("B")])

        try FileManager.default.removeItem(at: a)
        await fixture.cache.reconcile()
        #expect(try fixture.hashes() == [Fixture.hash("B")])
        try FileManager.default.removeItem(at: b)
        await fixture.cache.reconcile()
        #expect(try fixture.hashes().isEmpty)
    }

    @Test(arguments: ReconcileOrder.allCases, [1, 2])
    func reconcileOrdering(order: ReconcileOrder, count: Int) async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let old = fixture.model("old")
        try await fixture.install(old, hash: "A")
        try FileManager.default.removeItem(at: old)
        let staleHash = Fixture.hash("A")
        if order == .before { await fixture.cache.reconcile() }
        let expectedWhenOpen: Set<String> = order == .before ? [] : [staleHash]
        var tasks: [(Task<Bool, Never>, Gate)] = []
        for index in 0..<count {
            let gate = Gate()
            let task = Task {
                await fixture.cache.window(key: "model-\(index)", installDirs: [], route: 1) {
                    await gate.hold()
                }
            }
            tasks.append((task, gate))
            try #require(await waitFor { await gate.entered })
        }
        if order == .during { await fixture.cache.reconcile() }
        #expect(try fixture.hashes() == expectedWhenOpen)
        for (index, (task, gate)) in tasks.enumerated() {
            await gate.release()
            #expect(await task.value)
            if index < count - 1 { #expect(try fixture.hashes() == expectedWhenOpen) }
        }
        if order == .after {
            #expect(try fixture.hashes() == [staleHash])
            await fixture.cache.reconcile()
        }
        #expect(try fixture.hashes().isEmpty)
    }

    @Test func overlappingLoadsSharePathsEvenWhenOneThrows() async throws {
        enum Failed: Error, Equatable { case load }
        let fixture = try Fixture()
        defer { fixture.clean() }
        let a = fixture.model("a")
        let b = fixture.model("b")
        try fixture.makeModel(a)
        try fixture.makeModel(b)
        let gate = Gate()
        let first = Task {
            await fixture.cache.window(key: "a", installDirs: [a], route: 1) { await gate.hold() }
        }
        try #require(await waitFor { await gate.entered })
        await #expect(throws: Failed.load) {
            try await fixture.cache.window(key: "b", installDirs: [b], route: 1) {
                try fixture.makeBundle("A")
                throw Failed.load
            }
        }
        await gate.release()
        #expect(await first.value)
        try FileManager.default.removeItem(at: b)
        await fixture.cache.reconcile()
        #expect(try fixture.hashes() == [Fixture.hash("A")])
        try FileManager.default.removeItem(at: a)
        await fixture.cache.reconcile()
        #expect(try fixture.hashes().isEmpty)
    }

    @Test func launchSweepsBeforeTheNextWindow() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let fm = FileManager.default
        try fixture.makeBundle("A")
        let older = fixture.build.deletingLastPathComponent().appendingPathComponent("25Z100a")
        let foreign = older.deletingLastPathComponent().appendingPathComponent("not-an-os-build")
        let symlink = fixture.build.appendingPathComponent(Fixture.hash("B"))
        try fm.createDirectory(at: older, withIntermediateDirectories: false)
        try fm.createDirectory(at: foreign, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: symlink, withDestinationURL: foreign)
        fixture.cache.startLaunchCleanup()
        try await fixture.cache.window(key: "a", installDirs: [], route: 1) {
            let hashes = try fixture.hashes()
            #expect(hashes == [Fixture.hash("B")])
            #expect(!FileManager.default.fileExists(atPath: older.path))
            #expect(FileManager.default.fileExists(atPath: foreign.path))
        }
    }

    private actor Gate {
        private(set) var entered = false
        private var released = false

        func hold() async -> Bool {
            entered = true
            return await waitFor { released }
        }

        func release() { released = true }
    }

    private struct Fixture {
        let root: URL
        let build: URL
        let cache: CoreMLCompileCache

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            build = root.appendingPathComponent("com.apple.e5rt.e5bundlecache/26A434")
            cache = CoreMLCompileCache(root: root, osBuild: "26A434")
            try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        }

        static func hash(_ digit: String) -> String { String(repeating: digit, count: 64) }
        func model(_ name: String) -> URL { root.appendingPathComponent(name) }
        func clean() { try? FileManager.default.removeItem(at: root) }
        func hashes() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: build.path)) }

        func makeModel(_ dir: URL) throws {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("component.mlmodelc"),
                                                    withIntermediateDirectories: true)
        }

        func makeBundle(_ digit: String) throws {
            let hash = Self.hash(digit)
            let bundle = build.appendingPathComponent("\(hash)/\(hash).bundle")
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        }

        func install(_ dir: URL, hash: String) async throws {
            try await cache.window(key: dir.lastPathComponent, installDirs: [dir], route: 1) {
                try makeModel(dir)
                try makeBundle(hash)
            }
        }
    }
}
