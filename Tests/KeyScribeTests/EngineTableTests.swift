import KeyScribeKit
import Testing
@testable import KeyScribeApp

struct EngineTableTests {
    private let longest = SpeechModelCatalog.all.map(\.id).max { $0.count < $1.count }!
    private let short = "apple"

    private func row(_ id: String, in lines: [String]) -> [String] {
        lines.filter { $0.hasPrefix(id + " ") }
    }

    private func column(of text: String, in line: String) -> Int {
        line.distance(from: line.startIndex, to: line.range(of: text)!.lowerBound)
    }

    @Test func benchmarkPrintsEveryEngineIdInFullAndAligned() {
        var scored = BenchmarkRunner.EngineResult()
        scored.clips = 3
        var failed = BenchmarkRunner.EngineResult()
        failed.status = "load failed"
        let lines = BenchmarkRunner.tableLines([longest: scored, short: failed], engineOrder: [short, longest])
        #expect(row(longest, in: lines).count == 1)
        #expect(row(short, in: lines) == ["\(short.padding(toLength: longest.count, withPad: " ", startingAt: 0))  load failed"])
        let header = lines.first { $0.contains("clips") }!.trimmingCharacters(in: .newlines)
        #expect(column(of: "clips", in: header) == column(of: "   3", in: row(longest, in: lines)[0]))
    }

    @Test func memProbePrintsEveryEngineIdInFullInEachTable() {
        var failed = MemProbeRunner.Phases()
        failed.status = "load failed"
        let lines = MemProbeRunner.tableLines([longest: MemProbeRunner.Phases(), short: failed], order: [short, longest])
        #expect(row(longest, in: lines).count == 3)
        #expect(row(short, in: lines).count == 2)
        for header in lines where header.hasPrefix("engine ") {
            #expect(header.dropFirst(longest.count).hasPrefix("  "))
            #expect(header.prefix(longest.count).trimmingCharacters(in: .whitespaces) == "engine")
        }
    }

    @Test func commandCheckSummaryPrintsEveryEngineIdInFull() {
        let lines = CommandCheckRunner.summaryLines([(longest, 4, 5, "ok"), (short, 0, 0, "load failed")])
        #expect(row(longest, in: lines) == ["\(longest) 4 / 5"])
        #expect(row(short, in: lines).count == 1)
    }

    @Test func shortIdsKeepTheirUsualWidth() {
        var scored = BenchmarkRunner.EngineResult()
        scored.clips = 1
        let lines = BenchmarkRunner.tableLines([short: scored], engineOrder: [short])
        #expect(row(short, in: lines)[0].hasPrefix(short.padding(toLength: 22, withPad: " ", startingAt: 0) + "  "))
    }
}
