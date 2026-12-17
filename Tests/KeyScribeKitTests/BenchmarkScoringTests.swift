import Testing
@testable import KeyScribeKit

struct BenchmarkScoringTests {
    @Test func identicalIsZeroWER() {
        #expect(BenchmarkScoring.wer(reference: "the quick brown fox", hypothesis: "the quick brown fox") == 0)
    }

    @Test func oneSubstitutionOfFiveIsPointTwo() {
        let w = BenchmarkScoring.wer(reference: "one two three four five", hypothesis: "one two THREEX four five")
        #expect(abs(w - 0.2) < 1e-9)
    }

    @Test func werIgnoresCaseAndPunctuation() {
        #expect(BenchmarkScoring.wer(reference: "Hello, world!", hypothesis: "hello world") == 0)
    }

    @Test func deletionAndInsertionCount() {
        let w = BenchmarkScoring.wer(reference: "alpha beta gamma", hypothesis: "alpha gamma delta")
        #expect(abs(w - (2.0 / 3.0)) < 1e-9)
    }

    @Test func emptyReferenceWithOutputIsFullError() {
        #expect(BenchmarkScoring.wer(reference: "", hypothesis: "stuff") == 1)
        #expect(BenchmarkScoring.wer(reference: "", hypothesis: "") == 0)
    }

    @Test func termRecallCaseInsensitivePresence() {
        #expect(BenchmarkScoring.termRecall(terms: ["KeyScribe"], in: "I use keyscribe daily") == 1)
        #expect(BenchmarkScoring.termRecall(terms: ["KeyScribe"], in: "I use Stan word daily") == 0)
    }

    @Test func termRecallIsFractionOfTermsHit() {
        let r = BenchmarkScoring.termRecall(terms: ["KeyScribe", "Kubernetes"], in: "KeyScribe runs locally")
        #expect(abs(r - 0.5) < 1e-9)
    }

    @Test func termRecallOnlyExpectsTermsThatWereSpoken() {
        let r = BenchmarkScoring.termRecall(
            terms: ["TextField", "Redis"], reference: "Click the text field", in: "Click the TextField")
        #expect(r == 1)
    }

    @Test func falseFireWhenTermInHypButNotReference() {
        let n = BenchmarkScoring.termFalseFires(
            terms: ["GitHub"], reference: "I need to get up early", hypothesis: "I need to GitHub early")
        #expect(n == 1)
    }

    @Test func noFalseFireWhenTermLegitimatelySpoken() {
        let n = BenchmarkScoring.termFalseFires(
            terms: ["GitHub"], reference: "I pushed to GitHub", hypothesis: "I pushed to GitHub")
        #expect(n == 0)
    }

    @Test func noFalseFireWhenTermAbsentFromBoth() {
        let n = BenchmarkScoring.termFalseFires(
            terms: ["GitHub"], reference: "I need to get up early", hypothesis: "I need to get up early")
        #expect(n == 0)
    }

    @Test func falseFiresCountsEachOffendingTerm() {
        let n = BenchmarkScoring.termFalseFires(
            terms: ["GitHub", "Kubernetes", "TypeScript"],
            reference: "our local communities use that type of script",
            hypothesis: "our local Kubernetes use that TypeScript")
        #expect(n == 2)
    }

    @Test func falseFiresIsCaseInsensitiveAndIgnoresBlankTerms() {
        let n = BenchmarkScoring.termFalseFires(
            terms: ["GitHub", "  "], reference: "get up now", hypothesis: "github now")
        #expect(n == 1)
    }

    @Test func breakdownCountsOrthographicSnapWhenWordsMatchReference() {
        // "text field" spoken, "TextField" emitted — the collapsed reference contains "textfield", so the
        // fire is the dictionary snapping spacing, not putting in a different word.
        let b = BenchmarkScoring.termFalseFireBreakdown(
            terms: ["TextField"],
            reference: "click the text field above the button",
            hypothesis: "click the TextField above the button")
        #expect(b == (orthographic: 1, substitution: 0))
    }

    @Test func breakdownCountsSubstitutionWhenWordsDiffer() {
        let b = BenchmarkScoring.termFalseFireBreakdown(
            terms: ["Redis"],
            reference: "review the whole code base before merging",
            hypothesis: "Redis the whole code base before merging")
        #expect(b == (orthographic: 0, substitution: 1))
    }

    @Test func breakdownSplitsAMixedUtteranceAndSumsToTotalFalseFires() {
        let terms = ["CodeBase", "Redis"]
        let reference = "review the whole code base before merging"
        let hypothesis = "Redis the whole CodeBase before merging"
        let b = BenchmarkScoring.termFalseFireBreakdown(
            terms: terms, reference: reference, hypothesis: hypothesis)
        #expect(b == (orthographic: 1, substitution: 1))
        #expect(b.orthographic + b.substitution
            == BenchmarkScoring.termFalseFires(terms: terms, reference: reference, hypothesis: hypothesis))
    }

    @Test func breakdownIgnoresTermsThatDidNotFire() {
        let b = BenchmarkScoring.termFalseFireBreakdown(
            terms: ["Kubernetes"],
            reference: "we deploy on Kubernetes", hypothesis: "we deploy on Kubernetes")
        #expect(b == (orthographic: 0, substitution: 0))
    }
}

struct NormalizedWerTests {
    @Test(arguments: [
        ("Colour twenty one fox jumps over a lazy cat", "Color 21 wolf jumps over lazy cat today", 1, 1, 1, 8),
        ("Colour twenty one", "color 21", 0, 0, 0, 2),
        ("", "hello world", 0, 0, 2, 0),
        ("", "", 0, 0, 0, 0),
        ("Twenty one cats", "", 0, 2, 0, 2),
    ]) func normalizedCountsAgreeWithWer(
        reference: String, hypothesis: String, substitutions: Int, deletions: Int, insertions: Int, referenceWords: Int
    ) {
        let counts = BenchmarkScoring.normalizedErrorCounts(reference: reference, hypothesis: hypothesis)
        #expect(counts.substitutions == substitutions)
        #expect(counts.deletions == deletions)
        #expect(counts.insertions == insertions)
        #expect(counts.referenceWords == referenceWords)
        let errors = counts.substitutions + counts.deletions + counts.insertions
        let rate = counts.referenceWords > 0 ? Double(errors) / Double(counts.referenceWords) : (errors == 0 ? 0 : 1)
        #expect(rate == BenchmarkScoring.normalizedWer(reference: reference, hypothesis: hypothesis))
    }

    @Test(arguments: [
        ("4:15", "four fifteen"),
        ("3:30 p.m.", "three thirty pm"),
        ("at 4:15 p.m. sharp", "at four fifteen PM sharp"),
        ("10:30", "ten thirty"),
        ("15%", "15 percent"),
        ("fifteen percent", "15%"),
        ("$185", "185 dollars"),
        ("$185", "one hundred eighty five dollars"),
        ("$1,200", "one thousand two hundred dollars"),
        ("2.8.1", "two point eight point one"),
        ("3.14", "three point one four"),
        ("30-minute", "thirty minute"),
        ("double-check", "double check"),
        ("3rd", "third"),
        ("21st", "twenty first"),
        ("47291", "four seven two nine one"),
        ("2027", "twenty twenty seven"),
        ("2027", "two thousand twenty seven"),
        ("neighbour", "neighbor"),
        ("my favourite colour", "my favorite color"),
        ("organised", "organized"),
        ("the centre", "the center"),
        ("25", "twenty five"),
    ])
    func formattingDifferencesScoreZero(reference: String, hypothesis: String) {
        #expect(BenchmarkScoring.normalizedWer(reference: reference, hypothesis: hypothesis) == 0)
        #expect(BenchmarkScoring.normalizedWer(reference: hypothesis, hypothesis: reference) == 0)
    }

    @Test(arguments: [
        ("bat", "bad"),
        ("call", "cult"),
        ("4:15", "four sixteen"),
        ("15%", "16 percent"),
        ("$185", "185 euros"),
        ("2.8.1", "two point eight point two"),
        ("3rd", "fourth"),
        ("47291", "four seven two nine two"),
        ("neighbour", "neighbors"),
        ("three trees", "3 3s"),
        ("color", "collar"),
        ("25", "twenty six"),
    ])
    func realDifferencesStayErrors(reference: String, hypothesis: String) {
        #expect(BenchmarkScoring.normalizedWer(reference: reference, hypothesis: hypothesis) > 0)
    }

    @Test func plainWerIsUnchangedByFormatting() {
        #expect(BenchmarkScoring.wer(reference: "4:15", hypothesis: "four fifteen") > 0)
        #expect(BenchmarkScoring.wer(reference: "neighbour", hypothesis: "neighbor") == 1)
    }

    @Test func normalizedWerCountsRemainingErrors() {
        let w = BenchmarkScoring.normalizedWer(reference: "meet at 4:15 in the neighbourhood", hypothesis: "meet at four fifteen in a neighborhood")
        #expect(abs(w - 1.0 / 6.0) < 1e-9)
    }

    @Test func emptyReferenceBehavesLikePlainWer() {
        #expect(BenchmarkScoring.normalizedWer(reference: "", hypothesis: "stuff") == 1)
        #expect(BenchmarkScoring.normalizedWer(reference: "", hypothesis: "") == 0)
    }
}
