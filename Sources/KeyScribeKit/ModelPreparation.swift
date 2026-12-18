public struct ModelPreparation: Equatable, Sendable {
    public enum CommitLoad: Equatable, Sendable {
        case standIn
        case awaitPreparation
        case preparationFailed
        case load
    }

    public enum AfterPreparation: Equatable, Sendable {
        case load
        case standIn
        case notReady
    }

    public private(set) var running: String?
    public private(set) var failed: Set<String> = []

    public init() {}

    public static func slowFirstLoad(_ id: String, catalog: [SpeechModelInfo] = SpeechModelCatalog.all) -> Bool {
        catalog.first { $0.id == id }?.slowFirstLoadPerOSBuild ?? false
    }

    public static func downloadsStandIn(
        selected: String, standInUsable: Bool, standInInstalled: Bool, alreadyAsked: Bool,
        catalog: [SpeechModelInfo] = SpeechModelCatalog.all
    ) -> Bool {
        slowFirstLoad(selected, catalog: catalog) && standInUsable && !standInInstalled && !alreadyAsked
    }

    public static func borrowsStandIn(
        selected: String, ready: Bool?, standInUsable: Bool, catalog: [SpeechModelInfo] = SpeechModelCatalog.all
    ) -> Bool {
        slowFirstLoad(selected, catalog: catalog) && ready != true && standInUsable
    }

    public static func afterPreparation(succeeded: Bool, standInUsable: Bool) -> AfterPreparation {
        if succeeded { return .load }
        return standInUsable ? .standIn : .notReady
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

    public func commitLoad(selected: String, standIn: Bool, ready: Bool) -> CommitLoad {
        if standIn { return .standIn }
        if running == selected { return .awaitPreparation }
        return failed.contains(selected) && !ready ? .preparationFailed : .load
    }
}
