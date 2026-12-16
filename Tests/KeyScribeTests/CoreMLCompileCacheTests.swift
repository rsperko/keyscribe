import Darwin
import Foundation
import Testing
import KeyScribeKit
@testable import KeyScribeApp

struct CoreMLCompileCacheTests {
    enum ReconcileOrder: CaseIterable, Sendable { case before, during, after }
    enum Windows: CaseIterable, Sendable { case one, overlapping, separateInstances }
    enum ContendedLock: String, CaseIterable, Sendable {
        case window = "compiled-models.lock"
        case ledger = "compiled-models-ledger.lock"
    }

    @Test(arguments: ContendedLock.allCases)
    func aHeldLockDoesNotPreventTheLoadFromReturning(lock: ContendedLock) async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let dir = fixture.model("a")
        try fixture.makeModel(dir)
        let fd = try fixture.lock(lock, operation: LOCK_EX)
        defer { close(fd) }
        let cache = fixture.otherCache(lockWait: .milliseconds(20))
        let returned = Signal("untracked load returns")
        let load = Task {
            let result = try await cache.window(key: "a", installDirs: [dir], route: 1) {
                try fixture.makeBundle("A")
                return true
            }
            returned.fire()
            return result
        }
        guard await waitFor({ returned.hasFired }) else {
            Issue.record("Load did not return while another file descriptor held the lock")
            return
        }
        #expect(try await load.value)
        #expect(try fixture.hashes() == [Fixture.hash("A")])
        #expect(!FileManager.default.fileExists(atPath: fixture.model("compiled-models.json").path))
    }

    @Test func concurrentClosesOnTwoInstancesKeepBothLedgerEntries() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let a = fixture.model("a")
        let b = fixture.model("b")
        try fixture.makeModel(a)
        try fixture.makeModel(b)
        let enteredA = Signal("first window opens")
        let enteredB = Signal("second window opens")
        let closeBoth = Signal("close both windows")
        let other = fixture.otherCache()
        async let first: Void = fixture.cache.window(key: "a", installDirs: [a], route: 1) {
            enteredA.fire()
            await closeBoth.wait()
            try fixture.makeBundle("A")
        }
        async let second: Void = other.window(key: "b", installDirs: [b], route: 1) {
            enteredB.fire()
            await closeBoth.wait()
            try fixture.makeBundle("B")
        }
        await enteredA.wait()
        await enteredB.wait()
        closeBoth.fire()
        _ = try await (first, second)

        let entries = try fixture.ledger().entries
        #expect(Set(entries.map(\.key)) == ["a", "b"])
        #expect(entries.first { $0.key == "a" }?.paths.contains(Fixture.bundlePath("A")) == true)
        #expect(entries.first { $0.key == "b" }?.paths.contains(Fixture.bundlePath("B")) == true)
        try #require(await waitFor { fixture.isReconciled() })
    }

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

    @Test(arguments: ReconcileOrder.allCases, Windows.allCases)
    func reconcileOrdering(order: ReconcileOrder, windows: Windows) async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let old = fixture.model("old")
        try await fixture.install(old, hash: "A")
        try FileManager.default.removeItem(at: old)
        let staleHash = Fixture.hash("A")
        if order == .before { await fixture.cache.reconcile() }
        let expectedWhenOpen: Set<String> = order == .before ? [] : [staleHash]
        var tasks: [(Task<Bool, Never>, Gate)] = []
        let count = windows == .overlapping ? 2 : 1
        let owner = windows == .separateInstances ? fixture.otherCache() : fixture.cache
        for index in 0..<count {
            let gate = Gate()
            let task = Task {
                await owner.window(key: "model-\(index)", installDirs: [], route: 1) {
                    await gate.hold()
                }
            }
            tasks.append((task, gate))
            try #require(await waitFor { await gate.entered })
        }
        if order == .during { await fixture.cache.reconcile() }
        #expect(try fixture.hashes() == expectedWhenOpen)
        #expect(try fixture.ledger().pending == (order == .during))
        for (index, (task, gate)) in tasks.enumerated() {
            await gate.release()
            #expect(await task.value)
            if index < count - 1 { #expect(try fixture.hashes() == expectedWhenOpen) }
        }
        if order == .after {
            #expect(try fixture.hashes() == [staleHash])
            await fixture.cache.reconcile()
        }
        try #require(await waitFor { fixture.isReconciled() })
        #expect(try fixture.hashes().isEmpty)
    }

    @Test(arguments: [false, true])
    func reinstallReclaimsPathsSharedByOverlappingLoadsEvenWhenOneThrows(separateInstances: Bool) async throws {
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
        let other = separateInstances ? fixture.otherCache() : fixture.cache
        await #expect(throws: Failed.load) {
            try await other.window(key: "b", installDirs: [b], route: 1) {
                try fixture.makeBundle("A")
                throw Failed.load
            }
        }
        await gate.release()
        #expect(await first.value)
        #expect(try fixture.ledger().entries.count == 2)
        let file = b.appendingPathComponent("component.mlmodelc/weights")
        try Data([1]).write(to: file, options: .atomic)
        try await fixture.install(b, hash: "B")
        #expect(try fixture.hashes() == [Fixture.hash("B")])
        #expect(try fixture.ledger().entries.map(\.key) == ["b"])
    }

    @Test func routeChangeReclaimsOnlyOldRoute() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let model = fixture.model("a")
        try fixture.makeModel(model)
        let gate = Gate()
        let task = Task {
            await fixture.cache.window(key: "hold", installDirs: [], route: 1) { await gate.hold() }
        }
        try #require(await waitFor { await gate.entered })
        try await fixture.cache.window(key: "a", installDirs: [model], route: 99) {
            try fixture.makeBundle("A")
        }
        #expect(try fixture.ledger().entries.map(\.route) == [99])
        try await fixture.cache.window(key: "a", installDirs: [model], route: 1) {
            try fixture.makeBundle("B")
        }
        #expect(try fixture.hashes() == [Fixture.hash("A"), Fixture.hash("B")])
        await gate.release()
        #expect(await task.value)
        try #require(await waitFor { fixture.isReconciled() })
        #expect(try fixture.ledger().entries.map(\.route) == [1])
        #expect(try fixture.hashes() == [Fixture.hash("B")])
    }

    @Test func launchSweepBlockedByAnotherInstanceLeavesSweepForNextLaunch() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        try await fixture.install(fixture.model("a"), hash: "A")
        try fixture.makeBundle("B")
        let gate = Gate()
        let task = Task {
            await fixture.cache.window(key: "empty", installDirs: [], route: 1) { await gate.hold() }
        }
        try #require(await waitFor { await gate.entered })
        let next = fixture.otherCache()
        next.startLaunchCleanup()
        await next.window(key: "empty", installDirs: [], route: 1) {}
        #expect(try fixture.ledger().pending)
        #expect(try !fixture.ledger().swept)
        #expect(try fixture.hashes() == [Fixture.hash("A"), Fixture.hash("B")])
        await gate.release()
        #expect(await task.value)
        try #require(await waitFor { fixture.isReconciled() })
        #expect(try !fixture.ledger().pending)
        #expect(try !fixture.ledger().swept)
        let relaunch = fixture.otherCache()
        relaunch.startLaunchCleanup()
        await relaunch.window(key: "empty", installDirs: [], route: 1) {}
        #expect(try fixture.ledger().swept)
        #expect(try fixture.hashes() == [Fixture.hash("A")])
    }

    @Test func launchSweepsBeforeTheNextWindow() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let fm = FileManager.default
        try fixture.makeBundle("A")
        try await fixture.install(fixture.model("c"), hash: "C")
        let older = fixture.build.deletingLastPathComponent().appendingPathComponent("25Z100a")
        let foreign = older.deletingLastPathComponent().appendingPathComponent("not-an-os-build")
        let symlink = fixture.build.appendingPathComponent(Fixture.hash("B"))
        try fm.createDirectory(at: older, withIntermediateDirectories: false)
        try fm.createDirectory(at: foreign, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: symlink, withDestinationURL: foreign)
        fixture.cache.startLaunchCleanup()
        try await fixture.cache.window(key: "a", installDirs: [], route: 1) {
            let hashes = try fixture.hashes()
            #expect(hashes == [Fixture.hash("B"), Fixture.hash("C")])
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

    struct Fixture {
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
        static func bundlePath(_ digit: String) -> String { "\(hash(digit))/\(hash(digit)).bundle" }
        func model(_ name: String) -> URL { root.appendingPathComponent(name) }
        func clean() { try? FileManager.default.removeItem(at: root) }
        func hashes() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: build.path)) }

        func otherCache(lockWait: Duration = .seconds(10)) -> CoreMLCompileCache {
            CoreMLCompileCache(root: root, osBuild: "26A434", lockWait: lockWait)
        }

        func lock(_ name: ContendedLock, operation: Int32) throws -> Int32 {
            let fd = open(root.appendingPathComponent(name.rawValue).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if flock(fd, operation | LOCK_NB) != 0 {
                let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                close(fd)
                throw error
            }
            return fd
        }

        func isReconciled() -> Bool {
            guard (try? ledger().pending) == false,
                  let fd = try? lock(.window, operation: LOCK_SH) else { return false }
            defer { close(fd) }
            return (try? ledger().pending) == false
        }

        func ledger() throws -> CompileCacheLedger {
            try JSONDecoder().decode(CompileCacheLedger.self, from: Data(contentsOf: root.appendingPathComponent("compiled-models.json")))
        }

        func makeModel(_ dir: URL) throws {
            let component = dir.appendingPathComponent("component.mlmodelc")
            try FileManager.default.createDirectory(at: component, withIntermediateDirectories: true)
            let weights = component.appendingPathComponent("weights")
            if !FileManager.default.fileExists(atPath: weights.path) { try Data([0]).write(to: weights) }
        }

        func makeBundle(_ digit: String) throws {
            let bundle = build.appendingPathComponent(Self.bundlePath(digit))
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        }

        func install(_ dir: URL, hash: String) async throws {
            try await cache.window(key: dir.lastPathComponent, installDirs: [dir], route: 1) {
                try makeModel(dir)
                try makeBundle(hash)
            }
            try #require(await waitFor { isReconciled() })
        }
    }
}
