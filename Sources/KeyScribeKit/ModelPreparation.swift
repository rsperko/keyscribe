public struct ModelPreparation: Equatable, Sendable {
    public struct Candidate: Equatable, Sendable {
        public let id: String
        public let usable: Bool
        public let ready: Bool
        public let loaded: Bool
        public let readsCapture: Bool
        public let heavy: Bool

        public init(id: String, usable: Bool, ready: Bool, loaded: Bool, readsCapture: Bool, heavy: Bool) {
            self.id = id
            self.usable = usable
            self.ready = ready
            self.loaded = loaded
            self.readsCapture = readsCapture
            self.heavy = heavy
        }
    }

    public enum CommitLoad: Equatable, Sendable {
        case standIn(String)
        case awaitPreparation
        case load
    }

    public private(set) var running: String?
    public private(set) var failed: Set<String> = []

    public init() {}

    public static func slowFirstLoad(_ id: String, catalog: [SpeechModelInfo] = SpeechModelCatalog.all) -> Bool {
        catalog.first { $0.id == id }?.slowFirstLoadPerOSBuild ?? false
    }

    public func shouldPrepare(_ id: String, ready: Bool, catalog: [SpeechModelInfo] = SpeechModelCatalog.all) -> Bool {
        Self.slowFirstLoad(id, catalog: catalog) && !ready && running == nil && !failed.contains(id)
    }

    public mutating func start(_ id: String) {
        running = id
    }

    public mutating func finish(_ id: String, succeeded: Bool) {
        if running == id { running = nil }
        if succeeded { failed.remove(id) } else { failed.insert(id) }
    }

    public static func standIn(
        for selected: String, ready: Bool, candidates: [Candidate], catalog: [SpeechModelInfo] = SpeechModelCatalog.all
    ) -> String? {
        guard slowFirstLoad(selected, catalog: catalog), !ready,
              let selectedInfo = catalog.first(where: { $0.id == selected }) else { return nil }
        let multilingual = (selectedInfo.languageCount ?? 0) > 1
        let eligible: [(info: SpeechModelInfo, loaded: Bool, order: Int)] = candidates.compactMap { candidate in
            guard candidate.id != selected, candidate.usable, candidate.ready, candidate.readsCapture, !candidate.heavy,
                  let order = catalog.firstIndex(where: { $0.id == candidate.id }) else { return nil }
            let info = catalog[order]
            guard !multilingual || (info.languageCount ?? 0) > 1 else { return nil }
            return (info, candidate.loaded, order)
        }
        return eligible.min { lhs, rhs in
            let left = (lhs.info.systemManaged ? 1 : 0, lhs.loaded ? 0 : 1, lhs.info.averageWER, lhs.order)
            let right = (rhs.info.systemManaged ? 1 : 0, rhs.loaded ? 0 : 1, rhs.info.averageWER, rhs.order)
            return left < right
        }?.info.id
    }

    public func commitLoad(selected: String, standIn: String?, standInFailed: Bool) -> CommitLoad {
        if let standIn, !standInFailed { return .standIn(standIn) }
        return running == selected ? .awaitPreparation : .load
    }
}
