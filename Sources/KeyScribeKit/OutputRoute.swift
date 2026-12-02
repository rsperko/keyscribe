public enum OutputRoute {
    public static func key(uid: String, dataSource: UInt32?) -> String {
        guard let dataSource else { return uid }
        return "\(uid)#\(fourCharacterCode(dataSource) ?? String(dataSource))"
    }

    public static func markableKey(uid: String, transport: UInt32?, dataSource: UInt32?) -> String? {
        if transport == builtInTransport, dataSource == speakerSource { return nil }
        return key(uid: uid, dataSource: dataSource)
    }

    private static let builtInTransport: UInt32 = 0x626C_746E
    private static let speakerSource: UInt32 = 0x6973_706B

    private static func fourCharacterCode(_ value: UInt32) -> String? {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
        guard bytes.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }
}
