import Foundation

@main
struct Score {
    static func main() throws {
        struct Pair: Decodable { let reference: String; let hypothesis: String }
        while let line = readLine() {
            let pair = try JSONDecoder().decode(Pair.self, from: Data(line.utf8))
            let counts = BenchmarkScoring.normalizedErrorCounts(reference: pair.reference, hypothesis: pair.hypothesis)
            let row = ["werNormalizedUnbiased": counts.wer, "refWordsNormalized": Double(counts.referenceWords),
                       "subNormalizedUnbiased": Double(counts.substitutions), "delNormalizedUnbiased": Double(counts.deletions),
                       "insNormalizedUnbiased": Double(counts.insertions)]
            print(String(decoding: try JSONEncoder().encode(row), as: UTF8.self))
        }
    }
}
