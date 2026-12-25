import Foundation

enum SpeakingSources {
    static let gone = "This conversation has ended"

    static func conversation(_ result: AgentFocusResult, listed: Bool) -> SpeakingSourceOpen {
        switch result {
        case .exact: .opened
        case .conversationNotShown:
            .reported(.init(text: "Conversation not shown", app: nil, spoken: "Brought the window forward. Couldn\u{2019}t show the conversation."))
        case .requested(let app): .reported(.init("Asked \(app) to open it"))
        case .app(let app, let noun), .unsupported(let app, let noun), .connectorOutdated(let app, let noun):
            .reported(SpeakingNote(
                text: "\(noun.prefix(1).uppercased())\(noun.dropFirst()) not selected", app: app,
                spoken: "Brought \(app) forward. Couldn\u{2019}t select the \(noun)."))
        case .pane(_, let multiplexer, let uncertain):
            .reported(.init("Couldn\u{2019}t \(uncertain ? "confirm" : "select") its \(multiplexer) pane"))
        case .notAllowed(let app, _): .reported(.init("No access to select it in \(app)"))
        case .refused(let why): .reported(.init(why))
        case .none: .reported(.init(listed ? "Couldn\u{2019}t confirm it opened" : gone))
        }
    }
}
