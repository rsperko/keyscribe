public struct HeardExcerpt: Equatable, Sendable {
    public static let characterBudget = 80

    public let text: String

    public init?(heard: String) {
        guard heard.contains(where: { !$0.isWhitespace }) else { return nil }
        text = "Heard " + Self.quoted(heard)
    }

    public static func quoted(_ words: String) -> String {
        let folded = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard folded.count > characterBudget else { return "\u{201C}\(folded)\u{201D}" }
        var kept = Substring(folded.prefix(characterBudget))
        while let last = kept.last, last.isWhitespace || last.isPunctuation { kept.removeLast() }
        return "\u{201C}\(kept)\u{2026}"
    }
}
