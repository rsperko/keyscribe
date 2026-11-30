import Foundation

public enum AgentHostCommand {
    public enum Match: Equatable, Sendable {
        case run(String)
        case extraWords(String)

        public var name: String {
            switch self {
            case .run(let name), .extraWords(let name): name
            }
        }
    }

    public static let featurePrefix = "command:"

    public static func listed(in features: some Sequence<String>) -> [String] {
        listed(names: features.compactMap { $0.hasPrefix(featurePrefix) ? String($0.dropFirst(featurePrefix.count)) : nil })
    }

    public static func listed(names: some Sequence<String>) -> [String] {
        var seen = Set<String>()
        return names.filter(isName).sorted().filter { seen.insert(key($0)).inserted }
    }

    public static func spoken(_ name: String) -> String {
        "slash " + name.split(whereSeparator: { $0 == "-" || $0 == "_" }).joined(separator: " ")
    }

    public static func typed(_ name: String) -> String { "/" + name }

    public static func isSlashForm(_ take: TakeText) -> Bool {
        nameWords(take)?.first.map(isName) == true
    }

    public static func match(_ take: TakeText, listed: [String]) -> Match? {
        guard !listed.isEmpty, let words = nameWords(take) else { return nil }
        let keys = Dictionary(listed.map { (key($0), $0) }, uniquingKeysWith: { kept, _ in kept })
        var found: (name: String, length: Int)?
        var joined = ""
        for (index, word) in words.enumerated() {
            guard isName(word) else { break }
            joined += key(word)
            if let name = keys[joined] { found = (name, index + 1) }
        }
        guard let found else { return nil }
        return found.length == words.count ? .run(found.name) : .extraWords(found.name)
    }

    private static func nameWords(_ take: TakeText) -> [String]? {
        guard take.payload.issuedTokens.isEmpty else { return nil }
        var words = take.localText.split(whereSeparator: \.isWhitespace).map { trimmed(String($0)) }.filter { !$0.isEmpty }
        guard let first = words.first else { return nil }
        if first.lowercased() == "slash" || first == "/" {
            words.removeFirst()
        } else if first.hasPrefix("/") {
            words[0] = String(first.dropFirst())
        } else {
            return nil
        }
        return words
    }

    private static let edgePunctuation = CharacterSet(charactersIn: ".,;:!?")

    private static func trimmed(_ word: String) -> String {
        word.trimmingCharacters(in: edgePunctuation.union(.whitespaces))
    }

    private static func isName(_ word: String) -> Bool {
        guard let first = word.unicodeScalars.first, CharacterSet.alphanumerics.contains(first) else { return false }
        return word.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
    }

    private static func key(_ word: String) -> String {
        word.lowercased().filter { $0 != "-" && $0 != "_" }
    }
}
