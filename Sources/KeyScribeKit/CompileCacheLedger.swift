public struct CompileCacheLedger: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let key: String
        public let installDirs: [String]
        public let fingerprint: String
        public let route: Int
        public fileprivate(set) var paths: Set<String>
    }

    public let osBuild: String
    public private(set) var swept = false
    public private(set) var entries: [Entry] = []

    public init(osBuild: String) { self.osBuild = osBuild }

    public mutating func record(key: String, installDirs: [String], fingerprint: String, route: Int, paths: Set<String>) {
        let paths = paths.filter(Self.isCachePath)
        guard !paths.isEmpty else { return }
        let installDirs = Set(installDirs).sorted()
        if let index = entries.firstIndex(where: {
            $0.key == key && $0.installDirs == installDirs && $0.fingerprint == fingerprint && $0.route == route
        }) {
            entries[index].paths.formUnion(paths)
        } else {
            entries.append(Entry(key: key, installDirs: installDirs, fingerprint: fingerprint, route: route, paths: paths))
        }
    }

    public func reconcile(
        listing: Set<String>, sweep: Bool, isLive: (Entry) -> Bool
    ) -> (delete: Set<String>, ledger: Self) {
        let listing = listing.filter(Self.isCachePath)
        var ledger = self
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
            dead = listing
            ledger.swept = true
        }
        return (dead.subtracting(owned), ledger)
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
