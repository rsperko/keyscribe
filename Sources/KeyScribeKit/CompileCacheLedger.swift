public struct CompileCacheLedger: Codable, Equatable, Sendable {
    public struct Compiled: Hashable, Sendable {
        public let key: String
        public let installDirs: [String]
        public let route: Int

        public init(key: String, installDirs: [String], route: Int) {
            self.key = key
            self.installDirs = Set(installDirs).sorted()
            self.route = route
        }
    }

    public struct Entry: Codable, Equatable, Sendable {
        public let key: String
        public let installDirs: [String]
        public let fingerprint: String
        public let route: Int
        public fileprivate(set) var paths: Set<String>
        public fileprivate(set) var failed: Bool?
    }

    public let osBuild: String
    private enum CodingKeys: String, CodingKey {
        case osBuild, swept, entries
        case storedPending = "pending"
    }

    public private(set) var swept = false
    private var storedPending: Bool?
    public var pending: Bool { storedPending ?? false }
    public private(set) var entries: [Entry] = []

    public init(osBuild: String) { self.osBuild = osBuild }

    public mutating func setPending(_ value: Bool) { storedPending = value ? true : nil }

    public mutating func record(
        key: String, installDirs: [String], fingerprint: String, route: Int, paths: Set<String>, succeeded: Bool = true
    ) {
        let paths = paths.filter(Self.isCachePath)
        guard !fingerprint.isEmpty else { return }
        let installDirs = Set(installDirs).sorted()
        let index = entries.firstIndex {
            $0.key == key && $0.installDirs == installDirs && $0.fingerprint == fingerprint && $0.route == route
        }
        if succeeded, let index { entries[index].failed = nil }
        guard !paths.isEmpty else { return }
        setPending(true)
        if let index {
            entries[index].paths.formUnion(paths)
            if !succeeded { entries[index].failed = true }
        } else {
            entries.append(Entry(
                key: key, installDirs: installDirs, fingerprint: fingerprint, route: route, paths: paths,
                failed: succeeded ? nil : true))
        }
    }

    public func hasFailedEntry(for key: String) -> Bool {
        entries.contains { $0.key == key && $0.failed == true }
    }

    public func reconcile(
        listing: Set<String>, sweep: Bool, isLive: (Entry) -> Bool
    ) -> (delete: Set<String>, ledger: Self) {
        let listing = listing.filter(Self.isCachePath)
        var ledger = self
        ledger.setPending(false)
        var owned: Set<String> = []
        var dead: Set<String> = []
        ledger.entries = entries.compactMap { entry in
            var entry = entry
            entry.paths.formIntersection(listing)
            guard !entry.paths.isEmpty else { return nil }
            guard isLive(entry) else {
                dead.formUnion(entry.paths)
                return nil
            }
            owned.formUnion(entry.paths)
            return entry
        }
        if sweep && !swept {
            dead.formUnion(listing.subtracting(owned))
            ledger.swept = true
        }
        let delete = dead.subtracting(owned)
        ledger.entries = ledger.entries.compactMap { entry in
            var entry = entry
            entry.paths.subtract(delete)
            return entry.paths.isEmpty ? nil : entry
        }
        return (delete, ledger)
    }

    public func compiled(listing: Set<String>, isLive: (Entry) -> Bool) -> Set<Compiled> {
        Set(entries.compactMap { entry in
            guard !entry.paths.isEmpty, entry.failed != true, entry.paths.isSubset(of: listing), isLive(entry) else {
                return nil
            }
            return Compiled(key: entry.key, installDirs: entry.installDirs, route: entry.route)
        })
    }

    public static func isHash(_ name: String) -> Bool {
        name.utf8.count == 64 && name.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
    }

    private static func isCachePath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let top = parts.first, isHash(String(top)), parts.count <= 2 else { return false }
        if parts.count == 1 { return true }
        let child = parts[1]
        return child == "model.milhash" || (child.hasSuffix(".bundle") && isHash(String(child.dropLast(7))))
    }
}
