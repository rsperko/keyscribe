import Darwin
import Foundation
import KeyScribeKit
import Synchronization

actor CoreMLCompileCache {
    static let shared = CoreMLCompileCache(
        root: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName),
        osBuild: currentOSBuild())

    private let root: URL?
    private let osBuild: String
    private let launchTask = Mutex<Task<Void, Never>?>(nil)
    private var openPaths: [UUID: Set<String>] = [:]
    private var lastListing: Set<String>?
    private var reconcilePending = false

    init(root: URL?, osBuild: String) {
        self.root = root
        self.osBuild = osBuild
    }

    nonisolated func startLaunchCleanup() {
        launchTask.withLock { task in
            guard task == nil else { return }
            task = Task.detached(priority: .utility) {
                await self.launchCleanup()
            }
        }
    }

    func window<T>(
        key: String, installDirs: [URL], route: Int, _ body: @Sendable () async throws -> sending T
    ) async rethrows -> sending T {
        await launchTask.withLock { $0 }?.value
        observePaths()
        let id = UUID()
        openPaths[id] = []
        defer {
            observePaths()
            if let paths = openPaths.removeValue(forKey: id), !paths.isEmpty {
                var ledger = readLedger()
                ledger.record(key: key, installDirs: installDirs.map(\.path),
                              fingerprint: Self.fingerprint(installDirs), route: route, paths: paths)
                writeLedger(ledger)
                reconcilePending = true
            }
            if openPaths.isEmpty && reconcilePending {
                reconcilePending = false
                reconcileNow()
            }
        }
        return try await body()
    }

    func reconcile() {
        guard openPaths.isEmpty else {
            reconcilePending = true
            return
        }
        reconcileNow()
    }

    private func observePaths() {
        let listing = listPaths()
        if let listing, let lastListing, !openPaths.isEmpty {
            let added = listing.subtracting(lastListing)
            for id in openPaths.keys { openPaths[id]?.formUnion(added) }
        }
        if listing != nil || openPaths.isEmpty { lastListing = listing }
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

    private func launchCleanup() {
        guard openPaths.isEmpty, buildDir != nil, let cacheDir,
              let builds = try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path) else { return }
        for build in builds where build != osBuild && Self.isOSBuild(build) {
            let dir = cacheDir.appendingPathComponent(build)
            if Self.isDirectory(dir) { try? FileManager.default.removeItem(at: dir) }
        }
        reconcileNow(sweep: true)
    }

    private func reconcileNow(sweep: Bool = false) {
        guard let dir = buildDir, let listing = listPaths() else { return }
        let ledger = readLedger()
        let plan = ledger.reconcile(listing: listing, sweep: sweep) { entry in
            guard !entry.fingerprint.isEmpty,
                  entry.route == (SpeechModelCatalog.entry(for: entry.key)?.computeRoute ?? 1) else { return false }
            return Self.fingerprint(entry.installDirs.map { URL(fileURLWithPath: $0) }) == entry.fingerprint
        }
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
                if try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty {
                    try FileManager.default.removeItem(at: parent)
                }
            } catch {
                deleted = false
            }
        }
        if deleted && plan.ledger != ledger { writeLedger(plan.ledger) }
    }

    private func listPaths() -> Set<String>? {
        guard let dir = buildDir else { return [] }
        do {
            var paths: Set<String> = []
            for hash in try FileManager.default.contentsOfDirectory(atPath: dir.path) where CompileCacheLedger.isHash(hash) {
                let parent = dir.appendingPathComponent(hash)
                guard Self.isDirectory(parent) else { continue }
                let children = try FileManager.default.contentsOfDirectory(atPath: parent.path)
                if children.isEmpty { paths.insert(hash) }
                for child in children where Self.isCacheChild(parent.appendingPathComponent(child)) {
                    paths.insert("\(hash)/\(child)")
                }
            }
            return paths
        } catch {
            return nil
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
            if dir.pathExtension == "mlmodelc", let inode = metadata(dir)?.st_ino {
                models.insert("\(dir.path):\(inode)")
                continue
            }
            guard let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in files where file.pathExtension == "mlmodelc" {
                guard let info = metadata(file), info.st_mode & S_IFMT == S_IFDIR else { continue }
                models.insert("\(file.path):\(info.st_ino)")
                files.skipDescendants()
            }
        }
        return models.sorted().joined(separator: "\n")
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

    private static func currentOSBuild() -> String {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 1 else { return "" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &bytes, &size, nil, 0) == 0, size <= bytes.count else { return "" }
        return String(decoding: bytes.prefix(size - 1), as: UTF8.self)
    }
}
