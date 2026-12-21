import Foundation
import Testing
@testable import KeyScribeKit

// Guards the committed eval corpus against channel rot (evals/rewrite/README.md "authoring gotcha"):
// a term-recall case whose screen term can never reach the prompt — FuzzyCorrector pairs 2-token
// windows only on an exact normalized split and fuzzes single tokens only — measures nothing. Cases
// documenting that limit on purpose opt out by carrying "unpairable" in their id.
struct RewriteEvalCorpusTests {
    private struct CorpusCase {
        let tags: [String]
        let evalCase: RewriteEvalCase
    }

    private static let corpusDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // KeyScribeKitTests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // repo root
        .appendingPathComponent("evals/rewrite")

    private static func corpus() throws -> [CorpusCase] {
        let folders = try FileManager.default.contentsOfDirectory(at: corpusDir, includingPropertiesForKeys: nil)
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("case.yaml").path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try folders.map { folder in
            let yaml = try CaseYAML.parse(String(contentsOf: folder.appendingPathComponent("case.yaml"), encoding: .utf8))
            guard yaml["name"] as? String == folder.lastPathComponent, let tags = (yaml["tags"] ?? [String]()) as? [String] else {
                throw CaseYAML.Unsupported(description: "\(folder.lastPathComponent): name must be the folder's name and tags a list")
            }
            var payload: [String: Any] = ["case": folder.lastPathComponent, "inputs": yaml["inputs"] ?? [:]]
            payload["checks"] = yaml["checks"]
            let evalCase = try PromptRunner.decodeCase(JSONSerialization.data(withJSONObject: payload))
            return CorpusCase(tags: tags, evalCase: evalCase)
        }
    }

    @Test func committedCorpusDecodes() throws {
        let corpus = try Self.corpus()
        #expect(corpus.count >= 20)
        #expect(Set(corpus.map(\.evalCase.id)).count == corpus.count)
    }

    @Test func committedAnswerCasesDecodeWithTheirSpokenRequests() throws {
        let corpus = try Self.corpus()
        let answers = corpus.filter { $0.evalCase.id.hasPrefix("answer-") }
        #expect(answers.count >= 16)
        for entry in answers {
            #expect(entry.tags.contains("answer"))
            #expect(entry.evalCase.request?.isEmpty == false)
            #expect(entry.evalCase.modePrompt == Mode.answerPrompt)
            #expect(entry.evalCase.checks.maxSentences != nil)
        }
    }

    @Test func recallCasesAreDeliverableByTheScreenTermsChannel() throws {
        for entry in try Self.corpus() where entry.tags.contains("term-recall") && !entry.evalCase.id.contains("unpairable") {
            let c = entry.evalCase
            let built = try #require(RewriteEvalVariants.build(c, variant: "screen-terms"))
            let delivered = built.inputs.validTerms + built.inputs.fuzzyCandidates.map(\.canonical)
            let screenSet = Set(c.screenTerms)
            for expected in c.checks.mustContain where screenSet.contains(expected) {
                #expect(delivered.contains(expected),
                        "\(c.id): screen term \(expected) never reaches the prompt — see the corpus README gotcha")
            }
        }
    }

    @Test func everyCheckedRegexCompiles() throws {
        for c in try Self.corpus().map(\.evalCase) {
            for pattern in c.checks.regexAbsent + c.checks.regexPresent {
                #expect(RegexCache.regex(pattern) != nil, "\(c.id): bad regex \(pattern)")
            }
        }
    }

    @Test func cjkCasesDoNotRelyOnWordErrorRate() throws {
        for c in try Self.corpus().map(\.evalCase) where Self.containsCJK(c.transcript) {
            #expect(c.checks.maxWer == nil,
                    "\(c.id): maxWer is meaningless for CJK — BenchmarkScoring.tokens sees one token")
        }
    }

    @Test func caseYAMLFoldsQuotedAndPlainScalars() throws {
        let yaml = try CaseYAML.parse("""
            name: sample
            tags:
            - one
            inputs:
              transcript: a plain line
                that wraps
              precedingText: 'Hi Maria,

                it''s done.'
              field:
                singleLine: true
            checks:
              maxWer: 0.3
              regexAbsent:
              - '2026'

            """)
        let inputs = try #require(yaml["inputs"] as? [String: Any])
        #expect(yaml["tags"] as? [String] == ["one"])
        #expect(inputs["transcript"] as? String == "a plain line that wraps")
        #expect(inputs["precedingText"] as? String == "Hi Maria,\nit's done.")
        #expect((inputs["field"] as? [String: Any])?["singleLine"] as? Bool == true)
        let checks = try #require(yaml["checks"] as? [String: Any])
        #expect(checks["maxWer"] as? Double == 0.3)
        #expect(checks["regexAbsent"] as? [String] == ["2026"])
    }

    @Test func caseYAMLRefusesWhatItDoesNotRead() {
        let refused = [
            "text: |\n  block\n", "text: \"double\"\n", "list:\n- key: value\n", "a: 1\na: 2\n",
            "time: 9:00\n", "flag: yes\n", "flag: True\n", "none: ~\n", "day: 2026-07-10\n", "n: 010\n", "n: 1e3\n",
        ]
        for text in refused {
            #expect(throws: CaseYAML.Unsupported.self) { try CaseYAML.parse(text) }
        }
    }

    private static func containsCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { scalar in
            (0x3040...0x30FF).contains(scalar.value)      // hiragana + katakana
                || (0x4E00...0x9FFF).contains(scalar.value)   // CJK unified ideographs
        }
    }
}

private struct CaseYAML {
    struct Unsupported: Error, CustomStringConvertible {
        let description: String
    }

    private let lines: [String]
    private var i = 0

    static func parse(_ text: String) throws -> [String: Any] {
        var reader = CaseYAML(lines: text.components(separatedBy: "\n"))
        let map = try reader.map(indent: 0)
        reader.skipBlank()
        guard reader.i == reader.lines.count else { throw reader.unsupported("unexpected line") }
        return map
    }

    private init(lines: [String]) {
        self.lines = lines
    }

    private mutating func map(indent: Int) throws -> [String: Any] {
        var out: [String: Any] = [:]
        while true {
            skipBlank()
            guard i < lines.count, Self.indent(lines[i]) == indent, !content(i).hasPrefix("- ") else { return out }
            let line = content(i)
            guard let colon = line.firstIndex(of: ":"),
                  line[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
                throw unsupported("expected a key")
            }
            let key = String(line[..<colon])
            let rest = line[line.index(after: colon)...]
            i += 1
            guard out[key] == nil else { throw unsupported("duplicate key \(key)") }
            if rest.isEmpty {
                skipBlank()
                guard i < lines.count else { throw unsupported("\(key) has no value") }
                let next = Self.indent(lines[i])
                if content(i).hasPrefix("- "), next >= indent {
                    out[key] = try sequence(indent: next)
                } else if next > indent {
                    out[key] = try map(indent: next)
                } else {
                    throw unsupported("\(key) has no value")
                }
            } else {
                guard rest.hasPrefix(" ") else { throw unsupported("expected a space after \(key):") }
                out[key] = try scalar(String(rest.dropFirst()), parentIndent: indent)
            }
        }
    }

    private mutating func sequence(indent: Int) throws -> [Any] {
        var out: [Any] = []
        while true {
            skipBlank()
            guard i < lines.count, Self.indent(lines[i]) == indent, content(i).hasPrefix("- ") else { return out }
            let first = String(content(i).dropFirst(2))
            i += 1
            out.append(try scalar(first, parentIndent: indent))
        }
    }

    private mutating func scalar(_ first: String, parentIndent: Int) throws -> Any {
        var text = first
        var blankLines = 0
        while i < lines.count {
            let line = lines[i]
            if line.allSatisfy({ $0 == " " }) {
                guard let next = lines[i...].firstIndex(where: { !$0.allSatisfy { $0 == " " } }),
                      Self.indent(lines[next]) > parentIndent else { break }
                blankLines += 1
                i += 1
                continue
            }
            guard Self.indent(line) > parentIndent else { break }
            text += blankLines > 0 ? String(repeating: "\n", count: blankLines) : " "
            text += line.trimmingCharacters(in: .whitespaces)
            blankLines = 0
            i += 1
        }
        if text.hasPrefix("'") {
            guard text.count >= 2, text.hasSuffix("'") else { throw unsupported("unterminated quoted scalar") }
            return String(text.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        guard let lead = text.first, !"\"|>[]{}&*!%@`#?,".contains(lead), !text.contains(": "), !text.contains(" #") else {
            throw unsupported("unsupported scalar \(text)")
        }
        if text == "true" || text == "false" { return text == "true" }
        if text.wholeMatch(of: /-?(0|[1-9][0-9]*)(\.[0-9]+)?/) != nil, let number = Double(text) { return number }
        if Self.isYAML11Typed(text) { throw unsupported("\(text) is not a string in YAML 1.1; quote it") }
        return text
    }

    private static func isYAML11Typed(_ text: String) -> Bool {
        text.wholeMatch(of: #/
            y|Y|yes|Yes|YES|n|N|no|No|NO|True|TRUE|False|FALSE|on|On|ON|off|Off|OFF|~|null|Null|NULL|=|<<
            | [-+]?(0b[01_]+ | 0[0-7_]+ | [0-9][0-9_]* | 0x[0-9a-fA-F_]+ | [0-9][0-9_]*(:[0-5]?[0-9])+)
            | [-+]?([0-9][0-9_]*)?\.[0-9_]*([eE][-+]?[0-9]+)? | [-+]?[0-9][0-9_]*(:[0-5]?[0-9])+\.[0-9_]*
            | [-+]?[0-9][0-9_]*[eE][-+]?[0-9]+ | [-+]?\.(inf|Inf|INF) | \.(nan|NaN|NAN)
            | [0-9]{4}-[0-9]{1,2}-[0-9]{1,2}.*
            /#) != nil
    }

    private mutating func skipBlank() {
        while i < lines.count, lines[i].allSatisfy({ $0 == " " }) { i += 1 }
    }

    private func content(_ index: Int) -> String {
        String(lines[index].drop { $0 == " " })
    }

    private static func indent(_ line: String) -> Int {
        line.prefix { $0 == " " }.count
    }

    private func unsupported(_ detail: String) -> Unsupported {
        Unsupported(description: "case.yaml line \(i + 1): \(detail)")
    }
}
