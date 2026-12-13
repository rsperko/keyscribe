import Foundation
@testable import KeyScribeKit
import Testing

struct SpokenStepCheckTests {
    private func synthesis(_ check: SpokenStepCheck?) -> SpokenAttempt.Synthesis {
        .init(
            normalizedText: nil, phonemes: "dˈʌn", predictedDurations: [1], stageMilliseconds: [], sampleRate: 24000,
            measurements: .init(seconds: 1, peak: 0.5, rms: 0.1, clippedSamples: 0), stepCheck: check)
    }

    private let notNeeded = SpokenStepCheck(outcome: .notNeeded, step: nil, outputs: [], zeroShare: 0.003)
    private let rerun = SpokenStepCheck(outcome: .fixedByRerun, step: .alignment, outputs: [.en, .asr], zeroShare: 1)
    private let fellBack = SpokenStepCheck(outcome: .fellBack, step: .alignment, outputs: [.asr], zeroShare: 0.9999)

    @Test func eachOutcomeReadsAsWhatWasChecked() {
        #expect(notNeeded.reportLine == "Empty step result check: not needed, highest zero share 0.0030")
        #expect(
            SpokenStepCheck(outcome: .fixedByReread, step: .postAlbert, outputs: [.tEn, .d], zeroShare: 1).reportLine
                == "Empty step result check: fixed by re-read, postAlbert d and t_en empty (shape A), zero share 1.0000")
        #expect(rerun.reportLine == "Empty step result check: fixed by rerun, alignment en and asr empty (shape A), zero share 1.0000")
        #expect(
            fellBack.reportLine
                == "Empty step result check: fell back, still empty after a rerun, alignment asr empty (shape B), zero share 0.9999")
        #expect(
            SpokenStepCheck(outcome: .fixedByRerun, step: .alignment, outputs: [.en], zeroShare: 1).reportLine
                == "Empty step result check: fixed by rerun, alignment en empty (first output only), zero share 1.0000")
    }

    @Test func theReportCarriesEachSentencesCheckAndTheOneThatFellBack() {
        var attempt = SpokenAttempt(at: Date(timeIntervalSince1970: 0), text: "Done. Next.", voice: "af_heart")
        attempt.segments = [.init(text: "Done.", synthesis: synthesis(rerun)), .init(text: "Next.", synthesis: synthesis(notNeeded))]
        attempt.fallbackStepCheck = fellBack
        let lines = attempt.report(appName: "KeyScribe").split(separator: "\n").map(String.init)
        #expect(lines.filter { $0.hasPrefix("Empty step result check") } == [fellBack.reportLine, rerun.reportLine, notNeeded.reportLine])
        let sentence = lines.firstIndex(of: "Sentence 1 of 2: Done.") ?? 0
        let check = lines.firstIndex(of: rerun.reportLine) ?? 0
        #expect(sentence < check && check < (lines.firstIndex(of: "Sentence 2 of 2: Next.") ?? 0))
    }

    @Test func aRenderWithoutACheckReportsNone() {
        var attempt = SpokenAttempt(at: Date(timeIntervalSince1970: 0), text: "Done.", voice: "af_heart")
        attempt.segments = [.init(text: "Done.", synthesis: synthesis(nil))]
        #expect(!attempt.report(appName: "KeyScribe").contains("Empty step result check"))
        #expect(attempt.stepCheck == nil)
    }

    @Test func shapesFollowWhichOfTheStepsOutputsCameBackEmpty() {
        func shape(_ step: SpokenStepCheck.Step, _ outputs: Set<SpokenStepCheck.Output>) -> SpokenStepCheck.Shape? {
            SpokenStepCheck(outcome: .fixedByRerun, step: step, outputs: outputs, zeroShare: 1).shape
        }
        #expect(shape(.alignment, [.en, .asr]) == .a)
        #expect(shape(.postAlbert, [.d, .tEn]) == .a)
        #expect(shape(.alignment, [.asr]) == .b)
        #expect(shape(.postAlbert, [.tEn]) == .b)
        #expect(shape(.alignment, [.en]) == .firstOutputOnly)
        #expect(notNeeded.shape == nil)
    }

    @Test func checksThatWereNotNeededCombineToTheHighestZeroShare() {
        let first = SpokenStepCheck(outcome: .notNeeded, step: nil, outputs: [], zeroShare: 0.001)
        #expect(SpokenStepCheck.combined([first, notNeeded]) == notNeeded)
        var attempt = SpokenAttempt(at: Date(timeIntervalSince1970: 0), text: "Done.", voice: "af_heart")
        attempt.segments = [first, notNeeded].map { .init(text: "Done.", synthesis: synthesis($0)) }
        #expect(attempt.stepCheck == notNeeded)
    }

    @Test func theAttemptsCheckIsTheFirstMostSevere() {
        let reread = SpokenStepCheck(outcome: .fixedByReread, step: .postAlbert, outputs: [.d], zeroShare: 1)
        var attempt = SpokenAttempt(at: Date(timeIntervalSince1970: 0), text: "Done.", voice: "af_heart")
        attempt.segments = [notNeeded, reread, rerun, rerun].map { .init(text: "Done.", synthesis: synthesis($0)) }
        #expect(attempt.stepCheck == rerun)
        attempt.fallbackStepCheck = fellBack
        #expect(attempt.stepCheck == fellBack)
        attempt.segments = []
        attempt.fallbackStepCheck = nil
        #expect(attempt.stepCheck == nil)
    }
}
