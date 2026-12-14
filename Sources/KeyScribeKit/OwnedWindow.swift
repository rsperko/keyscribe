public enum OwnedWindow: Equatable, Sendable {
    case owned(UInt32)
    case foreign(UInt32)

    public struct OnScreen: Equatable, Sendable {
        public var id: UInt32
        public var owner: Int32?
        public var layer: Int

        public init(id: UInt32, owner: Int32?, layer: Int = 0) {
            self.id = id
            self.owner = owner
            self.layer = layer
        }
    }

    public static func pick(_ window: UInt32, pid: Int32, owner: (UInt32) -> Int32?, frontToBack: () -> [OnScreen]) -> OwnedWindow {
        if owner(window) == pid { return .owned(window) }
        for onScreen in frontToBack() {
            if onScreen.id == window { return .foreign(window) }
            guard onScreen.layer == 0 else { continue }
            return onScreen.owner == pid ? .owned(onScreen.id) : .foreign(window)
        }
        return .foreign(window)
    }

    public var id: UInt32 {
        switch self {
        case .owned(let id), .foreign(let id): id
        }
    }

    public var windowId: String { "cg:\(id)" }

    public var isForeign: Bool {
        if case .foreign = self { return true }
        return false
    }
}
