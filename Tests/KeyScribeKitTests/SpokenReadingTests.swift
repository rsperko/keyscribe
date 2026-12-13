import Foundation
@testable import KeyScribeKit
import Testing

struct SpokenReadingTests {
    enum Step: Equatable {
        case natural, check, fallback, end
    }

    static let check = SpokenStepCheck(outcome: .fixedByRerun, step: .alignment, outputs: [.en, .asr], zeroShare: 1)

    static func event(_ step: Step, end: SpokenReading.End) -> SpokenReading.Event {
        switch step {
        case .natural: .naturalStarted(renderMillis: 120)
        case .check: .checked(check)
        case .fallback: .fellBack(.tooSlow)
        case .end: .ended(end)
        }
    }

    static func orderings(_ steps: [Step]) -> [[Step]] {
        guard !steps.isEmpty else { return [[]] }
        return steps.indices.flatMap { index in
            var rest = steps
            let first = rest.remove(at: index)
            return orderings(rest).map { [first] + $0 }
        }
    }

    static var grid: [([Step], SpokenReading.End)] {
        let subsets = (0..<16).map { mask in [Step.natural, .check, .fallback, .end].enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element) }
        return subsets.flatMap(orderings).flatMap { order in SpokenReading.End.allCases.map { (order, $0) } }
    }

    @Test(arguments: grid)
    func eachEventCountsOnlyBeforeTheEndAndTheFirstReaderAndFallbackStay(order: [Step], end: SpokenReading.End) {
        var reading = SpokenReading()
        for step in order { reading.apply(Self.event(step, end: end)) }
        let before = Array(order.prefix { $0 != .end })
        let natural = before.firstIndex(of: .natural)
        let fallback = before.firstIndex(of: .fallback)
        let naturalFirst = natural.map { at in fallback.map { at < $0 } ?? true } ?? false
        #expect(reading.reader == (naturalFirst ? .natural : fallback == nil ? nil : .macOS))
        #expect(reading.renderMillis == (naturalFirst ? 120 : nil))
        #expect(reading.fallback == (fallback == nil ? nil : .tooSlow))
        #expect(reading.stepCheck == (before.contains(.check) ? Self.check : nil))
        #expect(reading.end == (order.contains(.end) ? end : nil))
    }

    @Test func aSecondFallbackOrReaderKeepsTheFirst() {
        var reading = SpokenReading()
        reading.apply(.fellBack(.notInstalled))
        reading.apply(.fellBack(.failed))
        reading.apply(.naturalStarted(renderMillis: 80))
        #expect(reading.reader == .macOS)
        #expect(reading.fallback == .notInstalled)
        #expect(reading.renderMillis == nil)
    }

    @Test func aReadingThatFellBackPartwayKeepsTheNaturalReaderAndEveryCheck() {
        let rerun = SpokenStepCheck(outcome: .fellBack, step: .postAlbert, outputs: [.d], zeroShare: 0.98)
        var reading = SpokenReading()
        reading.apply(.checked(SpokenStepCheck(outcome: .notNeeded, step: nil, outputs: [], zeroShare: 0.01)))
        reading.apply(.naturalStarted(renderMillis: 300))
        reading.apply(.checked(rerun))
        reading.apply(.fellBack(.emptyStep))
        reading.apply(.ended(.finished))
        #expect(reading.reader == .natural)
        #expect(reading.fallback == .emptyStep)
        #expect(reading.stepCheck == rerun)
        #expect(reading.end == .finished)
    }

    @Test func eachFallbackReadsAsItsReason() {
        #expect(SpokenFallback.allCases.map(\.reason) == [
            "the natural voice isn\u{2019}t installed",
            "the natural voice was still finishing earlier replies",
            "the natural voice made no audio",
            "the natural voice made invalid samples",
            "the natural voice made silent audio",
            "the natural voice returned an empty step result",
            "the natural voice was still busy with earlier audio",
            "the natural voice took too long",
            "the natural voice failed",
            "the audio couldn\u{2019}t be played",
        ])
    }
}
