public enum OwnedWindow {
    public static func pick(
        _ window: UInt32, pid: Int32, owner: (UInt32) -> Int32?, focused: () -> UInt32?, ownWindows: () -> [UInt32]
    ) -> UInt32? {
        if owner(window) == pid { return window }
        if let focused = focused(), owner(focused) == pid { return focused }
        let own = ownWindows()
        return own.count == 1 ? own[0] : nil
    }
}
