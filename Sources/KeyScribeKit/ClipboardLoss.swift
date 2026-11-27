public enum ClipboardLoss: Equatable, Sendable {
    case textOnly, cleared

    public var message: String {
        switch self {
        case .textOnly: "Your clipboard was too large or too slow to read in time, so only its text could be kept."
        case .cleared: "Your clipboard was too large or too slow to read in time, so it could not be kept."
        }
    }

    public var historyFact: HistoryEntry.Fact { HistoryEntry.Fact(label: "Clipboard", value: message) }
}
