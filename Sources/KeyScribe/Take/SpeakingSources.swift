import Foundation

enum SpeakingSources {
    static let gone = "This conversation has ended"

    static func conversation(_ result: AgentFocusResult, listed: Bool) -> SpeakingSourceOpen {
        switch result {
        case .exact: .opened
        case .requested(let app): .reported("Asked \(app) to open it")
        case .app(let app, let noun), .unsupported(let app, let noun), .connectorOutdated(let app, let noun):
            .reported("Couldn\u{2019}t select its \(noun) in \(app)")
        case .pane(_, let multiplexer, let uncertain):
            .reported("Couldn\u{2019}t \(uncertain ? "confirm" : "select") its \(multiplexer) pane")
        case .notAllowed(let app, _): .reported("No access to select it in \(app)")
        case .refused(let why): .reported(why)
        case .none: .reported(listed ? "Couldn\u{2019}t confirm it opened" : gone)
        }
    }
}
