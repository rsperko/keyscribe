import Darwin
import Foundation
import KeyScribeKit
import Synchronization

actor CoreMLCompileCache {
    static let defaultRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName)
    static let shared = CoreMLCompileCache(root: defaultRoot, osBuild: currentOSBuild())

    private let root: URL?
    private let osBuild: String
    private let lockWait: Duration
    private let launchTask = Mutex<Task<Void, Never>?>(nil)
    private let compiled = Mutex<Set<CompileCacheLedger.Compiled>?>(nil)

    init(root: URL?, osBuild: String, lockWait: Duration = .seconds(10)) {
        self.root = root
        self.osBuild = osBuild
        self.lockWait = lockWait
    }

    nonisolated func startLaunchCleanup() {
        launchTask.withLock { task in
            guard task == nil else { return }
            task = Task.detached(priority: .utility) {
                await self.launchCleanup()
            }
        }
    }

    nonisolated func isCompiled(key: String, installDirs: [URL], route: Int) -> Bool? {
        let model = CompileCacheLedger.Compiled(key: key, installDirs: installDirs.map(\.path), route: route)
        return compiled.withLock { $0?.contains(model) }
    }

    func settleCompiled() async {
        await launchTask.withLock { $0 }?.value
        if compiled.withLock({ $0 }) == nil { refreshCompiled() }
    }

    private func refreshCompiled() {
        guard root != nil, let listing = listPaths() else { return }
        let current = readLedger().compiled(listing: listing, isLive: isLive)
        compiled.withLock { $0 = current }
    }

    private func isLive(_ entry: CompileCacheLedger.Entry) -> Bool {
        guard !entry.fingerprint.isEmpty, entry.route == CompileRoutes.current(for: entry.key) else { return false }
        return Self.fingerprint(entry.installDirs.map { URL(fileURLWithPath: $0) }) == entry.fingerprint
    }

    func window<T>(
        key: String, installDirs: [URL], route: Int, _ body: @Sendable () async throws -> sending T
    ) async rethrows -> sending T {
        await launchTask.withLock { $0 }?.value
        guard let windowLock = await acquireLock("compiled-models.lock", operation: LOCK_SH) else {
            return try await body()
        }
        let before = listPaths()
        do {
            let result = try await body()
            await closeWindow(windowLock, before: before, key: key, installDirs: installDirs, route: route, succeeded: true)
            return result
        } catch {
            await closeWindow(windowLock, before: before, key: key, installDirs: installDirs, route: route, succeeded: false)
            throw error
        }
    }

    private func closeWindow(
        _ windowLock: Int32, before: Set<String>?, key: String, installDirs: [URL], route: Int, succeeded: Bool
    ) async {
        let paths = before.flatMap { before in listPaths()?.subtracting(before) } ?? []
        let clearsFailure = succeeded && readLedger().hasFailedEntry(for: key)
        let fingerprint = paths.isEmpty && !clearsFailure ? "" : Self.fingerprint(installDirs)
        guard let ledgerLock = await acquireLock("compiled-models-ledger.lock", operation: LOCK_EX) else {
            close(windowLock)
            return
        }
        let original = readLedger()
        var ledger = original
        ledger.record(
            key: key, installDirs: installDirs.map(\.path), fingerprint: fingerprint, route: route, paths: paths,
            succeeded: succeeded)
        if ledger != original { writeLedger(ledger) }
        refreshCompiled()
        close(windowLock)
        close(ledgerLock)
        if ledger.pending {
            Task.detached(priority: .utility) { await self.reconcile() }
        }
    }

    func reconcile() async { await reconcile(sweep: false) }

    private func launchCleanup() async { await reconcile(sweep: true) }

    private func openLock(_ name: String) -> Int32? {
        guard let root else { return nil }
        if !Self.isDirectory(root) { try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        guard Self.isDirectory(root) else { return nil }
        let fd = open(root.appendingPathComponent(name).path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        return fd >= 0 ? fd : nil
    }

    private static func tryLock(_ fd: Int32, operation: Int32) -> Int32 {
        while flock(fd, operation | LOCK_NB) != 0 {
            let error = errno
            if error != EINTR { return error }
        }
        return 0
    }

    private func acquireLock(_ name: String, operation: Int32) async -> Int32? {
        guard let fd = openLock(name) else { return nil }
        let deadline = ContinuousClock.now + lockWait
        repeat {
            switch Self.tryLock(fd, operation: operation) {
            case 0: return fd
            case EWOULDBLOCK:
                let remaining = ContinuousClock.now.duration(to: deadline)
                if remaining > .zero {
                    await Task.detached { try? await Task.sleep(for: min(remaining, .milliseconds(5))) }.value
                }
            default:
                close(fd)
                return nil
            }
        } while ContinuousClock.now < deadline
        close(fd)
        return nil
    }

    private func beginReconcile() async -> (Int32, CompileCacheLedger)? {
        guard let ledgerLock = await acquireLock("compiled-models-ledger.lock", operation: LOCK_EX) else { return nil }
        defer { close(ledgerLock) }
        guard let cacheLock = openLock("compiled-models.lock") else { return nil }
        var ledger = readLedger()
        let error = Self.tryLock(cacheLock, operation: LOCK_EX)
        if error != 0 {
            if error == EWOULDBLOCK && !ledger.pending {
                ledger.setPending(true)
                writeLedger(ledger)
            }
            close(cacheLock)
            return nil
        }
        if ledger.pending {
            ledger.setPending(false)
            writeLedger(ledger)
        }
        return (cacheLock, ledger)
    }

    private func reconcile(sweep: Bool) async {
        await reconcileLedger(sweep: sweep)
        refreshCompiled()
    }

    private func reconcileLedger(sweep: Bool) async {
        while let (cacheLock, ledger) = await beginReconcile() {
            let result = reconcileNow(ledger, sweep: sweep)
            guard let ledgerLock = await acquireLock("compiled-models-ledger.lock", operation: LOCK_EX) else {
                close(cacheLock)
                return
            }
            let pending = readLedger().pending
            var updated = result ?? ledger
            updated.setPending(pending || result == nil)
            if updated != ledger || pending { writeLedger(updated) }
            close(cacheLock)
            close(ledgerLock)
            guard pending, result != nil else { return }
        }
    }

    private var cacheDir: URL? { root?.appendingPathComponent("com.apple.e5rt.e5bundlecache") }
    private var buildDir: URL? {
        guard let root, Self.isDirectory(root), let cacheDir, Self.isDirectory(cacheDir), Self.isOSBuild(osBuild) else {
            return nil
        }
        let dir = cacheDir.appendingPathComponent(osBuild)
        return Self.isDirectory(dir) ? dir : nil
    }
    private var ledgerFile: URL? { root?.appendingPathComponent("compiled-models.json") }

    private func reconcileNow(_ ledger: CompileCacheLedger, sweep: Bool) -> CompileCacheLedger? {
        guard let dir = buildDir else { return ledger }
        if sweep, let cacheDir, let builds = try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path) {
            for build in builds where build != osBuild && Self.isOSBuild(build) {
                let older = cacheDir.appendingPathComponent(build)
                if Self.isDirectory(older) { try? FileManager.default.removeItem(at: older) }
            }
        }
        guard let listing = listPaths() else { return nil }
        let plan = ledger.reconcile(listing: listing, sweep: sweep, isLive: isLive)
        var deleted = true
        for path in plan.delete {
            let components = path.split(separator: "/")
            let parent = dir.appendingPathComponent(String(components[0]))
            guard Self.isDirectory(parent) else { continue }
            do {
                if components.count == 2 {
                    let child = parent.appendingPathComponent(String(components[1]))
                    if Self.isCacheChild(child) { try FileManager.default.removeItem(at: child) }
                }
                if rmdir(parent.path) != 0 {
                    switch errno {
                    case ENOENT, ENOTEMPTY, EEXIST: break
                    default: deleted = false
                    }
                }
            } catch {
                deleted = false
            }
        }
        return deleted ? plan.ledger : nil
    }

    private func listPaths() -> Set<String>? {
        guard let dir = buildDir else { return [] }
        guard let hashes = Self.children(of: dir) else { return nil }
        var paths: Set<String> = []
        for (hash, type) in hashes where type == DT_DIR && CompileCacheLedger.isHash(hash) {
            guard let children = Self.children(of: dir.appendingPathComponent(hash)) else { return nil }
            if children.isEmpty { paths.insert(hash) }
            for (name, type) in children {
                if (type == DT_REG && name == "model.milhash") ||
                    (type == DT_DIR && name.hasSuffix(".bundle") && CompileCacheLedger.isHash(String(name.dropLast(7)))) {
                    paths.insert("\(hash)/\(name)")
                }
            }
        }
        return paths
    }

    private static func children(of url: URL) -> [(String, Int32)]? {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        guard let directory = fdopendir(fd) else {
            close(fd)
            return nil
        }
        defer { closedir(directory) }
        var children: [(String, Int32)] = []
        while true {
            errno = 0
            guard let entry = readdir(directory) else { return errno == 0 ? children : nil }
            let capacity = Int(entry.pointee.d_namlen) + 1
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: capacity) { String(cString: $0) }
            }
            guard name != ".", name != ".." else { continue }
            var type = Int32(entry.pointee.d_type)
            if type == DT_UNKNOWN {
                switch fileType(url.appendingPathComponent(name)) {
                case S_IFDIR: type = DT_DIR
                case S_IFREG: type = DT_REG
                default: break
                }
            }
            children.append((name, type))
        }
    }

    private func readLedger() -> CompileCacheLedger {
        if let root, Self.isDirectory(root), let ledgerFile, Self.fileType(ledgerFile) == S_IFREG,
           let data = try? Data(contentsOf: ledgerFile),
           let ledger = try? JSONDecoder().decode(CompileCacheLedger.self, from: data), ledger.osBuild == osBuild {
            return ledger
        }
        return CompileCacheLedger(osBuild: osBuild)
    }

    private func writeLedger(_ ledger: CompileCacheLedger) {
        guard let root, Self.isDirectory(root), let ledgerFile else { return }
        try? JSONEncoder().encode(ledger).write(to: ledgerFile, options: .atomic)
    }

    private static func fingerprint(_ dirs: [URL]) -> String {
        var models: Set<String> = []
        for dir in dirs where isDirectory(dir) {
            if dir.pathExtension == "mlmodelc" {
                models.insert(modelFingerprint(dir))
                continue
            }
            guard let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in files where file.pathExtension == "mlmodelc" && isDirectory(file) {
                models.insert(modelFingerprint(file))
                files.skipDescendants()
            }
        }
        return models.sorted().joined(separator: "\n")
    }

    private static func modelFingerprint(_ model: URL) -> String {
        var inodes: [String] = []
        if let files = FileManager.default.enumerator(at: model, includingPropertiesForKeys: nil) {
            for case let file as URL in files {
                if let info = metadata(file), info.st_mode & S_IFMT == S_IFREG {
                    inodes.append("\(file.path.dropFirst(model.path.count)):\(info.st_ino)")
                }
            }
        }
        return ([model.path] + inodes.sorted()).joined(separator: "\n")
    }

    private static func metadata(_ url: URL) -> stat? {
        var buffer = stat()
        guard lstat(url.path, &buffer) == 0 else { return nil }
        return buffer
    }

    private static func fileType(_ url: URL) -> mode_t? { metadata(url).map { $0.st_mode & S_IFMT } }
    private static func isDirectory(_ url: URL) -> Bool { fileType(url) == S_IFDIR }
    private static func isCacheChild(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name == "model.milhash" { return fileType(url) == S_IFREG }
        return url.pathExtension == "bundle" && CompileCacheLedger.isHash(url.deletingPathExtension().lastPathComponent)
            && isDirectory(url)
    }

    private static func isOSBuild(_ value: String) -> Bool {
        value.wholeMatch(of: /[0-9]{2}[A-Z][0-9]{1,5}[a-z]?/) != nil
    }

    nonisolated static func currentOSBuild() -> String {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 1 else { return "" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &bytes, &size, nil, 0) == 0, size <= bytes.count else { return "" }
        return String(decoding: bytes.prefix(size - 1), as: UTF8.self)
    }
}
