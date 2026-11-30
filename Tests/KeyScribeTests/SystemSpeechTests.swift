import AVFoundation
import KeyScribeKit
import Testing
@testable import KeyScribeApp

@MainActor
struct SystemSpeechTests {
    final class FakeSynthesizer: UtteranceSpeaker {
        weak var delegate: (any AVSpeechSynthesizerDelegate)?
        var spoken: [AVSpeechUtterance] = []
        var stops = 0
        func speak(_ utterance: AVSpeechUtterance) { spoken.append(utterance) }
        func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool {
            stops += 1
            return true
        }
    }

    enum Step: Sendable { case start(Int), finish(Int), cancel(Int), stop, speakAgain }

    private func settled() async {
        await waitFor(within: .milliseconds(50)) { false }
    }

    @Test func aNamedLineIsTwoUtterancesWithThePauseAfterTheName() {
        let synthesizer = FakeSynthesizer()
        let speech = SystemSpeech(synthesizer: synthesizer)
        speech.speak(SpokenLine(lead: "api", body: "Done."), voice: nil)
        #expect(synthesizer.spoken.map(\.speechString) == ["api", "Done."])
        #expect(synthesizer.spoken.map(\.postUtteranceDelay) == [SpokenResult.leadPause, 0])
        speech.speak(SpokenLine(lead: nil, body: "Done."), voice: nil)
        #expect(synthesizer.spoken.suffix(1).map(\.speechString) == ["Done."])
        #expect(synthesizer.spoken.last?.postUtteranceDelay == 0)
    }

    @Test(arguments: [
        ([Step.start(0), .finish(0), .start(1), .finish(1)], ["started", "finished"], false),
        ([Step.start(0), .finish(0), .stop, .cancel(1)], ["started", "finished"], false),
        ([Step.start(0), .cancel(0), .cancel(1)], ["started", "finished"], false),
        ([Step.start(1), .finish(1)], ["started", "finished"], false),
        ([Step.start(0), .finish(0), .start(1)], ["started"], true),
        ([Step.start(0), .speakAgain, .cancel(0), .cancel(1)], ["started", "finished"], true),
    ])
    func eachLineStartsOnceAndFinishesOnceWhateverOrderTheSynthesizerReports(
        _ steps: [Step], expected: [String], stillSpeaking: Bool
    ) async {
        let synthesizer = FakeSynthesizer()
        let speech = SystemSpeech(synthesizer: synthesizer)
        let reporter = AVSpeechSynthesizer()
        var events: [String] = []
        speech.onStarted = { events.append("started") }
        speech.onFinished = { events.append("finished") }
        speech.speak(SpokenLine(lead: "api", body: "Done."), voice: nil)
        let line = synthesizer.spoken
        for step in steps {
            switch step {
            case .start(let index): speech.speechSynthesizer(reporter, didStart: line[index])
            case .finish(let index): speech.speechSynthesizer(reporter, didFinish: line[index])
            case .cancel(let index): speech.speechSynthesizer(reporter, didCancel: line[index])
            case .stop: speech.stop()
            case .speakAgain: speech.speak(SpokenLine(lead: "docs", body: "Next."), voice: nil)
            }
            await settled()
        }
        #expect(events == expected)
        #expect(speech.isSpeaking == stillSpeaking)
    }
}
