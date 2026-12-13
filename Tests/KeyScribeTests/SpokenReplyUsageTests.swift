import Foundation
import KeyScribeKit
import Synchronization
import Testing
@testable import KeyScribeApp

@MainActor
struct SpokenReplyUsageTests {
    typealias FakeSpeech = SpokenResultOutputTests.FakeSpeech

    final class Sink: UsageSink {
        let events = Mutex<[UsageEvent]>([])
        func record(_ event: UsageEvent) async { events.withLock { $0.append(event) } }

        func drained(through channel: UsageChannel) async -> [UsageSpokenReply] {
            let marker = UsageEvent.dropped(-1)
            channel.send(marker)
            await waitFor { events.withLock { $0.last == marker } }
            return events.withLock { $0 }.compactMap { if case .spokenReply(let reply) = $0 { reply } else { nil } }
        }
    }

    final class SettingsBox {
        var value = SpokenResultSettings(enabled: true, connection: "omlx", voice: "bf_emma")
    }

    struct Rig {
        let output: SpokenResultOutput
        let speech: FakeSpeech
        let silencer: SpeechSilencer
        let settings: SettingsBox
        let sink: Sink
        let channel: UsageChannel
        var heard: [SpokenResultOutput.Heard] { heardBox.heard }
        let heardBox: HeardBox
    }

    final class HeardBox { var heard: [SpokenResultOutput.Heard] = [] }

    private func rig(textOnly: Bool = false, llm: SpokenResultOutputTests.FakeLLM = .init()) -> Rig {
        let speech = FakeSpeech()
        let silencer = SpeechSilencer()
        let settings = SettingsBox()
        settings.value.textOnly = textOnly
        let connection = Connection(id: "omlx", name: "Local", provider: .openaiCompatible, model: "qwen", keyRef: "k")
        let output = SpokenResultOutput(
            client: llm, permits: { _ in true }, speech: speech, silencer: silencer, settings: { settings.value },
            connection: { $0 == connection.id ? connection : nil }, deadlineSeconds: 3600, describeDeadlineSeconds: 3600)
        let sink = Sink()
        let channel = UsageChannel(sink: sink)
        output.attach(usage: channel)
        output.voiceRoute = .cpuTail
        let heard = HeardBox()
        output.onHeard = { heard.heard.append($0) }
        return Rig(output: output, speech: speech, silencer: silencer, settings: settings, sink: sink, channel: channel, heardBox: heard)
    }

    private func reply(_ rig: Rig, _ conversation: String = "pi:s1", answer: String = "Done.", origin: String? = "r1") async {
        rig.output.finished(conversation: conversation, handle: "api", answer: answer, origin: origin)
        await waitFor { rig.output.pendingSummaries == 0 }
    }

    enum Ending: CaseIterable {
        case finished, playbackFailed, stopped, forgotten, readingTurnedOff, switchedToText, dictationStarted, cancelledBeforeStart
        case stoppedBeforeStart, disconnectedBeforeStart, dictationBeforeStart, refusedToStart

        var outcome: UsageSpokenReply.Outcome {
            switch self {
            case .finished: .played
            case .playbackFailed: .failed
            case .stopped, .forgotten, .readingTurnedOff, .switchedToText, .dictationStarted: .interrupted
            case .cancelledBeforeStart: .notRead(.cancelled)
            case .stoppedBeforeStart: .notRead(.stopped)
            case .disconnectedBeforeStart: .notRead(.disconnected)
            case .dictationBeforeStart: .notRead(.dictationStarted)
            case .refusedToStart: .notRead(.notStarted)
            }
        }
    }

    @Test(arguments: Ending.allCases)
    func everyWayAReplyEndsSendsOneEventWithItsOutcome(ending: Ending) async throws {
        let rig = rig()
        if ending == .refusedToStart { rig.speech.refuses = true }
        await reply(rig)
        switch ending {
        case .finished:
            rig.speech.start()
            rig.speech.finish()
        case .playbackFailed:
            rig.speech.start()
            rig.speech.finish(.failed)
        case .stopped:
            rig.speech.start()
            rig.output.stop()
        case .forgotten:
            rig.speech.start()
            rig.output.forget(conversation: "pi:s1")
        case .readingTurnedOff:
            rig.speech.start()
            rig.settings.value.enabled = false
            rig.output.settingsChanged()
        case .switchedToText:
            rig.speech.start()
            rig.settings.value.textOnly = true
            rig.output.settingsChanged()
            rig.output.dismissed()
        case .dictationStarted:
            rig.speech.start()
            rig.silencer.recordingStarted()
        case .cancelledBeforeStart:
            rig.output.withdraw(conversation: "pi:s1")
        case .stoppedBeforeStart:
            rig.output.stop()
        case .disconnectedBeforeStart:
            rig.output.forget(conversation: "pi:s1")
        case .dictationBeforeStart:
            rig.silencer.recordingStarted()
        case .refusedToStart:
            break
        }
        rig.silencer.recordingEnded()
        rig.speech.finish()
        let replies = await rig.sink.drained(through: rig.channel)
        #expect(replies.map(\.outcome) == [ending.outcome])
        let sent = try #require(replies.first)
        #expect(sent.id == rig.heard.first?.reply || rig.heard.isEmpty)
        if case .notRead = ending.outcome {
            #expect(sent.reader == nil && sent.firstAudioMillis == nil)
        } else {
            #expect(sent.reader == .natural)
            #expect(sent.voice == ConfigRef(voiceOf: SpokenResultSettings(voice: "bf_emma")))
            #expect(sent.route == .cpuTail)
            #expect(sent.renderMillis == 50)
            #expect((sent.firstAudioMillis ?? -1) >= 0)
        }
    }

    @Test func aReplyShownAsTextIsReportedOnceEvenWhenItsPanelIsShownAgain() async {
        let rig = rig(textOnly: true)
        await reply(rig)
        rig.output.yieldPanel()
        rig.output.panelFreed()
        rig.output.dismissed()
        let replies = await rig.sink.drained(through: rig.channel)
        #expect(replies.map(\.outcome) == [.shownAsText])
        #expect(replies.first?.id == rig.heard.first?.reply)
        #expect(replies.first?.reader == nil)
    }

    @Test func aRepeatAndAReadOfTheWholeReplyAreNotNewReplies() async {
        let rig = rig()
        await reply(rig)
        rig.speech.start()
        rig.speech.finish()
        #expect(rig.output.repeatLast() == .repeating("api"))
        rig.speech.start()
        rig.speech.finish()
        #expect(rig.output.readWholeLast() == .repeating("api"))
        rig.speech.start()
        rig.speech.finish()
        let replies = await rig.sink.drained(through: rig.channel)
        #expect(replies.map(\.outcome) == [.played])
    }

    @Test func aReplyWithNoTextIsNotReadAndEachReplyHasItsOwnId() async {
        let rig = rig()
        await reply(rig, answer: "  ")
        await reply(rig, "pi:s2", answer: "Done.", origin: "r2")
        rig.speech.start()
        rig.speech.finish()
        await reply(rig, "pi:s3", answer: "Also done.", origin: "r3")
        await waitFor { rig.speech.spoken.count == 2 }
        rig.speech.start()
        rig.speech.finish()
        let replies = await rig.sink.drained(through: rig.channel)
        #expect(replies.map(\.outcome) == [.notRead(.noText), .played, .played])
        #expect(Set(replies.map(\.id)).count == 3)
    }

    @Test func eachReplyMergedIntoOneNoticeIsReportedUnderItsOwnId() async {
        let llm = SpokenResultOutputTests.FakeLLM()
        llm.fails = true
        let rig = rig(llm: llm)
        await reply(rig, "pi:s0", answer: "Playing.", origin: "r0")
        rig.speech.start()
        let wordy = Array(repeating: "Then more words follow here.", count: 30).joined(separator: " ")
        await reply(rig, "pi:s1", answer: wordy, origin: "r1")
        await reply(rig, "pi:s2", answer: wordy, origin: "r2")
        await waitFor { rig.output.pendingSummaries == 0 }
        rig.speech.finish()
        await waitFor { rig.speech.spoken.count == 2 }
        rig.speech.start()
        rig.speech.finish()
        let replies = await rig.sink.drained(through: rig.channel)
        #expect(replies.map(\.outcome) == [.played, .played, .played])
        #expect(replies.map(\.summaryFailed) == [false, true, true])
        #expect(Set(replies.map(\.id)) == Set(rig.heard.compactMap(\.reply)))
        #expect(rig.heard.count == 3)
    }

    @Test func noReplyEventIsBuiltWithoutASink() async {
        let rig = rig()
        rig.output.attach(usage: nil)
        await reply(rig)
        rig.speech.start()
        rig.speech.finish()
        #expect(await rig.sink.drained(through: rig.channel).isEmpty)
    }
}
