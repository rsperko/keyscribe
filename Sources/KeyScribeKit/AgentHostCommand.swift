import Foundation

public struct AgentHostCommand: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var words: [String]
    public var native: String?
    public var argument: String?

    public init(id: String, title: String, words: [String], native: String?, argument: String? = nil) {
        self.id = id
        self.title = title
        self.words = words
        self.native = native
        self.argument = argument
    }

    public var shown: String { native ?? title }
}

public enum AgentCommandSpeech {
    public enum Match: Equatable, Sendable {
        case run(AgentHostCommand, argument: String?)
        case extraWords(AgentHostCommand)

        public var command: AgentHostCommand {
            switch self {
            case .run(let command, _), .extraWords(let command): command
            }
        }
    }

    public static let leadWord = "slash"
    static let titleLimit = 60
    static let labelLimit = 40
    static let wordsLimit = 6
    static let idLimit = 40

    public static func spoken(_ command: AgentHostCommand) -> String {
        leadWord + " " + (command.words.first ?? command.id)
    }

    public static func usable(_ declared: [AgentHostCommand]) -> [AgentHostCommand] {
        var ids = Set<String>()
        var claimed = Set<String>()
        var offered: [AgentHostCommand] = []
        let distinct = declared.filter { isId($0.id) && ids.insert($0.id).inserted }.sorted { $0.id < $1.id }
        for var command in distinct {
            guard let title = label(command.title, limit: titleLimit) else { continue }
            let native = command.native.map { label($0, limit: labelLimit) }
            let argument = command.argument.map { label($0, limit: labelLimit) }
            if native == .some(nil) || argument == .some(nil) { continue }
            command.title = title
            command.native = native ?? nil
            command.argument = argument ?? nil
            command.words = command.words.compactMap(phrase).filter { claimed.insert(key($0)).inserted }
            if !command.words.isEmpty { offered.append(command) }
        }
        return offered
    }

    public static func isCommandForm(_ take: TakeText) -> Bool {
        guard take.payload.issuedTokens.isEmpty else { return false }
        var reader = Reader(take.localText)
        guard let first = reader.leadWord() else { return false }
        return first.isEmpty ? reader.next().map { isWord($0.key) } == true : isWord(first)
    }

    public static func match(_ take: TakeText, in commands: [AgentHostCommand]) -> Match? {
        guard !commands.isEmpty, take.payload.issuedTokens.isEmpty else { return nil }
        let text = take.localText
        var reader = Reader(text)
        guard let first = reader.leadWord() else { return nil }
        var phrases: [String: AgentHostCommand] = [:]
        for command in commands {
            for words in command.words { phrases[key(words)] = phrases[key(words)] ?? command }
        }
        let longest = phrases.keys.map(\.count).max() ?? 0
        var found: (command: AgentHostCommand, end: String.Index)?
        var joined = ""
        var pending = first.isEmpty ? reader.next() : Reader.Token(key: first, start: text.startIndex, end: reader.firstEnd)
        while let word = pending, isWord(word.key) {
            joined += key(word.key)
            guard joined.count <= longest else { break }
            if let command = phrases[joined] { found = (command, word.end) }
            pending = reader.next()
        }
        guard let found else { return nil }
        let rest = text[found.end...]
        guard !rest.trimmingCharacters(in: edgePunctuation.union(.whitespacesAndNewlines)).isEmpty else { return .run(found.command, argument: nil) }
        guard found.command.argument != nil else { return .extraWords(found.command) }
        return .run(found.command, argument: argument(rest))
    }

    private struct Reader {
        struct Token {
            let key: String
            let start: String.Index
            let end: String.Index
        }

        let text: String
        var index: String.Index
        private(set) var firstEnd: String.Index

        init(_ text: String) {
            self.text = text
            index = text.startIndex
            firstEnd = text.startIndex
        }

        mutating func leadWord() -> String? {
            guard let first = next(), text[first.start].unicodeScalars.allSatisfy({ !edgePunctuation.contains($0) }) else { return nil }
            firstEnd = first.end
            if first.key == AgentCommandSpeech.leadWord || first.key == "/" { return "" }
            guard first.key.hasPrefix("/") else { return nil }
            return String(first.key.dropFirst())
        }

        mutating func next() -> Token? {
            while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
            guard index < text.endIndex else { return nil }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace { index = text.index(after: index) }
            return Token(key: trimmed(String(text[start..<index])).lowercased(), start: start, end: index)
        }
    }

    private static let edgePunctuation = CharacterSet(charactersIn: ".,;:!?")
    private static let separator = CharacterSet(charactersIn: ",;:").union(.whitespacesAndNewlines)

    private static func argument(_ rest: Substring) -> String {
        var text = rest.drop { $0.unicodeScalars.allSatisfy(separator.contains) }
        if text.first == ".", text.dropFirst().first?.isWhitespace == true {
            text = text.dropFirst().drop { $0.unicodeScalars.allSatisfy(separator.contains) }
        }
        text = trimmedEnd(text)
        if text.hasSuffix("."), !text.hasSuffix("..") { text = trimmedEnd(text.dropLast()) }
        return String(text)
    }

    private static func trimmedEnd(_ text: Substring) -> Substring {
        var text = text
        while let last = text.last, last.isWhitespace { text.removeLast() }
        return text
    }

    private static func trimmed(_ word: String) -> String {
        word.trimmingCharacters(in: edgePunctuation.union(.whitespaces))
    }

    private static func phrase(_ words: String) -> String? {
        let parts = words.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !parts.isEmpty, parts.count <= wordsLimit, parts.allSatisfy(isWord) else { return nil }
        return parts.joined(separator: " ")
    }

    private static func isWord(_ word: String) -> Bool {
        guard let first = word.unicodeScalars.first, CharacterSet.alphanumerics.contains(first) else { return false }
        return word.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
    }

    private static func isId(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= idLimit, let first = id.unicodeScalars.first, CharacterSet.lowercaseLetters.contains(first) || CharacterSet.decimalDigits.contains(first)
        else { return false }
        return id.unicodeScalars.allSatisfy { CharacterSet.lowercaseLetters.contains($0) || CharacterSet.decimalDigits.contains($0) || $0 == "-" || $0 == "_" }
    }

    private static func label(_ text: String, limit: Int) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= limit, !trimmed.contains(where: \.isNewline) else { return nil }
        return trimmed
    }

    private static func key(_ words: String) -> String {
        words.lowercased().filter { $0 != "-" && $0 != "_" && !$0.isWhitespace }
    }
}
