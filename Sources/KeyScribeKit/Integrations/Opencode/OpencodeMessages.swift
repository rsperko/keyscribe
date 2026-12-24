import Foundation

public enum OpencodeMessages {
    static let messagePrefix = "msg_keyscribe_"

    public static func messageId(request: String) -> String {
        messagePrefix + request.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    public static func isMessage(_ data: Data, id: String) -> Bool {
        (OpencodeJSON.object(data)?["data"] as? [String: Any])?["id"] as? String == id
    }

    public static func stillRunning(_ data: Data, since: Int) -> Bool {
        guard let messages = OpencodeJSON.object(data)?["data"] as? [[String: Any]] else { return false }
        guard let latest = messages.first else { return true }
        guard latest["type"] as? String == "idle", let time = latest["time"] as? [String: Any],
              let created = OpencodeJSON.int(time["created"]) else { return false }
        return created <= since
    }
}
