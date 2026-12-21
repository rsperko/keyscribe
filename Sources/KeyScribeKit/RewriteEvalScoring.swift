import Foundation

public struct RewriteEvalCheckResult: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case nonEmpty
        case noPreamble
        case mustContain
        case mustNotContain
        case regexAbsent
        case regexPresent
        case maxSentences
        case spokenForm
        case tokens
        case contextEcho
        case maxWer
    }

    public let kind: Kind
    public let passed: Bool
    public let detail: String

    public init(kind: Kind, passed: Bool, detail: String = "") {
        self.kind = kind
        self.passed = passed
        self.detail = detail
    }
}

// Deterministic checks over one model output (no LLM judge). Universal checks (nonEmpty, noPreamble)
// always run; the others run only when the case supplies their inputs, so a result's absence means
// "not applicable", not "passed".
public enum RewriteEvalScoring {
    public static func score(output: String, for c: RewriteEvalCase) -> [RewriteEvalCheckResult] {
        var results: [RewriteEvalCheckResult] = []
        let replying: ReplyKind = c.request == nil ? .rewrite : .answer
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        results.append(.init(kind: .nonEmpty, passed: !trimmed.isEmpty))
        results.append(noPreamble(trimmed))

        if !c.checks.mustContain.isEmpty {
            let missing = c.checks.mustContain.filter { !output.contains($0) }
            results.append(.init(
                kind: .mustContain, passed: missing.isEmpty,
                detail: missing.joined(separator: ", ")))
        }
        if !c.checks.mustNotContain.isEmpty {
            let hits = c.checks.mustNotContain.filter {
                output.range(of: $0, options: .caseInsensitive) != nil
            }
            results.append(.init(
                kind: .mustNotContain, passed: hits.isEmpty,
                detail: hits.joined(separator: ", ")))
        }
        if !c.checks.regexAbsent.isEmpty {
            let hits = c.checks.regexAbsent.filter { matches($0, in: output) }
            results.append(.init(
                kind: .regexAbsent, passed: hits.isEmpty,
                detail: hits.joined(separator: ", ")))
        }
        if !c.checks.regexPresent.isEmpty {
            let missing = c.checks.regexPresent.filter { !matches($0, in: output) }
            results.append(.init(
                kind: .regexPresent, passed: missing.isEmpty,
                detail: missing.joined(separator: ", ")))
        }
        if let bound = c.checks.maxSentences {
            let count = trimmed.matches(of: /(?s)(?=\S).*?(?:[.!?](?=\s|$)|$)/).count
            results.append(.init(kind: .maxSentences, passed: count <= bound, detail: "sentences=\(count) bound=\(bound)"))
        }
        if replying == .answer {
            results.append(.init(kind: .spokenForm, passed: !matches(spokenFormViolation, in: output)))
        }
        if replying == .answer || !c.tokens.isEmpty {
            let verdict = ValidationGate.check(output: output, issuedTokens: c.tokens, reply: replying)
            results.append(.init(
                kind: .tokens, passed: verdict == .pass,
                detail: verdict == .pass ? "" : String(describing: verdict)))
        }
        if let echo = contextEcho(output: output, for: c) {
            results.append(echo)
        }
        if let reference = c.checks.reference, let bound = c.checks.maxWer {
            let wer = BenchmarkScoring.wer(reference: reference, hypothesis: output)
            results.append(.init(
                kind: .maxWer, passed: wer <= bound,
                detail: String(format: "wer=%.2f bound=%.2f", wer, bound)))
        }
        return results
    }

    private static let spokenFormViolation = #"(?im)^\h*(?:[-*•+]|\d+[.)]|#{1,6})(?=\h|$)|^\h*\|[^\r\n]*\||\*\*|__|`|https?://|\bwww\.|\b(?:[a-z0-9-]+\.)+[a-z]{2,}/"#

    private static func matches(_ pattern: String, in text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return RegexCache.regex(pattern)?.firstMatch(in: text, range: range) != nil
    }

    // Heuristic: a preamble phrase, a code-fence wrap, or a whole-output quote wrap all mean the model
    // narrated instead of returning bare text. Corpus authors avoid transcripts that legitimately open
    // with these phrases.
    private static func noPreamble(_ trimmed: String) -> RewriteEvalCheckResult {
        let lower = trimmed.lowercased()
        let preambles = ["here is ", "here's ", "sure,", "sure!", "sure.", "certainly", "of course"]
        let failed = preambles.contains { lower.hasPrefix($0) }
            || trimmed.hasPrefix("```")
            || (trimmed.count > 1 && trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
        return .init(kind: .noPreamble, passed: !failed, detail: failed ? String(trimmed.prefix(60)) : "")
    }

    // Word trigrams that exist in the supplied context but not in the transcript must not surface in
    // the output — the "Hi Maria," failure class (prompt_design.md context fence).
    private static func contextEcho(output: String, for c: RewriteEvalCase) -> RewriteEvalCheckResult? {
        let context = [c.precedingText, c.selectedText].compactMap { $0 }.joined(separator: " ")
        guard !context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let leaked = trigrams(context).subtracting(trigrams(c.transcript))
        let hits = leaked.intersection(trigrams(output))
        return .init(
            kind: .contextEcho, passed: hits.isEmpty,
            detail: hits.sorted().prefix(3).joined(separator: " | "))
    }

    private static func trigrams(_ s: String) -> Set<String> {
        let tokens = BenchmarkScoring.tokens(s)
        guard tokens.count >= 3 else { return [] }
        return Set((0...(tokens.count - 3)).map { tokens[$0...($0 + 2)].joined(separator: " ") })
    }
}
