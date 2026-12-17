public struct ModelPreparation: Equatable, Sendable {
    public struct Candidate: Equatable, Sendable {
        public let id: String
        public let ready: Bool
        public let usable: Bool
        public let captureSampleRate: Int
        public let readsSamples: Bool

        public init(id: String, ready: Bool, usable: Bool, captureSampleRate: Int, readsSamples: Bool) {
            self.id = id
            self.ready = ready
            self.usable = usable
            self.captureSampleRate = captureSampleRate
            self.readsSamples = readsSamples
        }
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

    public func engine(
        forTakeOn selected: String, ready: Bool, captureSampleRate: Int, candidates: [Candidate],
        catalog: [SpeechModelInfo] = SpeechModelCatalog.all
    ) -> String {
        guard Self.slowFirstLoad(selected, catalog: catalog), !ready, !failed.contains(selected) else { return selected }
        let fitting = Set(candidates.filter { candidate in
            candidate.id != selected && candidate.ready && candidate.usable
                && (!candidate.readsSamples || candidate.captureSampleRate == captureSampleRate)
        }.map(\.id))
        let ranked = catalog.filter { fitting.contains($0.id) }.enumerated().sorted { lhs, rhs in
            let left = (lhs.element.systemManaged ? 1 : 0, lhs.element.averageWER, lhs.offset)
            let right = (rhs.element.systemManaged ? 1 : 0, rhs.element.averageWER, rhs.offset)
            return left < right
        }
        return ranked.first?.element.id ?? selected
    }
}
