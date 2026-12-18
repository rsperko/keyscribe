import Foundation

public enum LoggedError {
    public static func kind(_ error: any Error) -> String {
        let bridged = error as NSError
        return "\(bridged.domain) \(bridged.code)"
    }
}
