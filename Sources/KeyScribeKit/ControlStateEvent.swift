import Foundation

public enum ControlStateEvent: Equatable, Sendable {
    case recording(Bool)

    public static let protocolVersion = 1

    public var name: String {
        switch self {
        case .recording: "recording"
        }
    }

    public var line: Data {
        let fields: String
        switch self {
        case .recording(let active): fields = "\"recording\":\(active)"
        }
        return Data("{\"protocol\":\(Self.protocolVersion),\"event\":\"\(name)\",\(fields)}\n".utf8)
    }
}
