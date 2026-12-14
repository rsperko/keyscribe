public enum OwnedWindow: Equatable, Sendable {
    case owned(UInt32)
    case foreign(UInt32)

    public static func pick(_ window: UInt32, pid: Int32, owner: (UInt32) -> Int32?, frontmost: () -> UInt32?) -> OwnedWindow {
        if owner(window) == pid { return .owned(window) }
        if let front = frontmost(), owner(front) == pid { return .owned(front) }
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
