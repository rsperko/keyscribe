public enum OutputRoute {
    public static func key(uid: String, dataSource: UInt32?) -> String {
        guard let dataSource else { return uid }
        return "\(uid)#\(fourCharacterCode(dataSource) ?? String(dataSource))"
    }

    private static func fourCharacterCode(_ value: UInt32) -> String? {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
        guard bytes.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }
}
