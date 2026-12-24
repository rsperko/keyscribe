import Foundation
import KeyScribeKit
import Testing
@testable import KeyScribeApp

@MainActor
struct SpokenResultOutputTests {
    final class FakeLLM: LLMClient, @unchecked Sendable {
        private let lock = NSLock()
        private var _requests: [(system: String, user: String)] = []
        private var held: CheckedContinuation<Void, Never>?
        private var _running = 0
        var reply = "It ran the suite and everything passed."
        var replies: [String] = []
        var fails = false
        var holds = false
        var outcomes: [Result<String, any Error>] = []
        var requests: [(system: String, user: String)] { lock.withLock { _requests } }
        var running: Int { lock.withLock { _running } }
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            lock.withLock {
                _requests.append((system, user))
                _running += 1
            }
            defer { lock.withLock { _running -= 1 } }
            if holds {
                await withCheckedContinuation { continuation in
                    lock.withLock {
                        held = continuation
                        _running -= 1
                    }
                }
            }
            if fails { throw URLError(.notConnectedToInternet) }
            if let outcome = lock.withLock({ outcomes.isEmpty ? nil : outcomes.removeFirst() }) { return try outcome.get() }
            return lock.withLock { replies.isEmpty ? reply : replies.removeFirst() }
        }
        var holding: Bool { lock.withLock { held != nil } }
        func release() {
            let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                let pending = held
                if pending != nil { _running += 1 }
                held = nil
                return pending
            }
            continuation?.resume()
        }
    }

    final class FakeSpeech: SpeechSynthesizing {
        var attempt: String?
        var reader: SpokenAttempt.Reader?
        var macOSReason: String?
        var reading: SpokenReading?
        var onStarted: (() -> Void)?
        var onFinished: (() -> Void)?
        var isSpeaking = false
        var spoken: [(text: String, voice: String?)] = []
        var lines: [SpokenLine] = []
        var stops = 0
        var refuses = false
        func speak(_ line: SpokenLine, voice: String?) {
            lines.append(line)
            spoken.append((line.text, voice))
            isSpeaking = !refuses
            reading = SpokenReading()
        }
        func stop() {
            stops += 1
            guard isSpeaking else { return }
            isSpeaking = false
            reading?.apply(.ended(.interrupted))
            onFinished?()
        }
        func start() {
            reading?.apply(.naturalStarted(renderMillis: 50))
            onStarted?()
        }
        func finish(_ end: SpokenReading.End = .finished) {
            isSpeaking = false
            reading?.apply(.ended(end))
            onFinished?()
        }
    }

    @MainActor final class FrontGate {
        private var waiting: [CheckedContinuation<Bool, Never>] = []
        var isWaiting: Bool { !waiting.isEmpty }
        func wait() async -> Bool { await withCheckedContinuation { waiting.append($0) } }
        func open() {
            let all = waiting
            waiting = []
            for continuation in all { continuation.resume(returning: false) }
        }
    }

    final class SettingsBox {
        var value: SpokenResultSettings
        init(_ value: SpokenResultSettings) { self.value = value }
    }

    @MainActor final class Made {
        var made: [(output: SpokenResultOutput, llm: FakeLLM)] = []
        var gates: [@MainActor () -> Bool] = []
        var quiet: Bool {
            gates.contains { $0() } || made.allSatisfy { $0.llm.running == 0 && ($0.output.pendingSummaries == 0 || $0.llm.holding) }
        }
    }

    private let made = Made()

    private let connection = Connection(id: "omlx", name: "Local", provider: .openaiCompatible, model: "qwen", keyRef: "k")

    private func make(
        settings: SpokenResultSettings = SpokenResultSettings(enabled: true, connection: "omlx"), llm: FakeLLM = FakeLLM(), permits: Bool = true, model: String? = nil,
        silencer: SpeechSilencer = SpeechSilencer(), deadlineSeconds: Double = 3600, describeDeadlineSeconds: Double = 3600,
        inFront: @escaping @MainActor (String) async -> Bool = { _ in false }, duck: @escaping (Bool) -> Void = { _ in },
        duckGrace: Duration = .seconds(60), note: @escaping (String) -> Void = { _ in },
        liveSettings: (() -> SpokenResultSettings)? = nil
    ) -> (SpokenResultOutput, FakeSpeech, FakeLLM) {
        let speech = FakeSpeech()
        var connection = connection
        if let model { connection.model = model }
        let service = connection
        let output = SpokenResultOutput(
            client: llm, permits: { _ in permits }, speech: speech, silencer: silencer, settings: liveSettings ?? { settings },
            connection: { $0 == service.id ? service : nil }, deadlineSeconds: deadlineSeconds,
            describeDeadlineSeconds: describeDeadlineSeconds, inFront: inFront, duck: duck, duckGrace: duckGrace, note: note)
        made.made.append((output, llm))
        return (output, speech, llm)
    }

    private func settled() async {
        await KeyScribeTests.waitFor { made.quiet }
        await KeyScribeTests.waitFor(within: .milliseconds(10)) { false }
    }

    @Test func aShortReplyIsSpokenAtOnceInTheChosenVoiceWithoutAskingTheModel() async {
        let (output, speech, llm) = make(settings: SpokenResultSettings(enabled: true, connection: "omlx", voice: "voice.one"))
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done. `make test` passes.")
        await settled()
        #expect(speech.spoken.map { "\($0.text)|\($0.voice ?? "-")" } == ["api: Done. make test passes.|voice.one"])
        #expect(llm.requests.isEmpty)
    }

    @Test func aLongReplyIsSummarizedWithTheInstructionAndRedactedFirst() async {
        let (output, speech, llm) = make(settings: SpokenResultSettings(enabled: true, connection: "omlx", prompt: "Two sentences."))
        let long = "I set the token to sk-abcdefghijklmnopqrstuvwxyz1234 in the config. " + Array(repeating: "Then more words.", count: 20).joined(separator: " ")
        llm.reply = "It set the token to ⟦SN:REDACT:1⟧ and went on."
        output.finished(conversation: "pi:s1", handle: "api", answer: long)
        await settled()
        #expect(llm.requests.count == 1)
        #expect(llm.requests[0].system.hasPrefix("Two sentences."))
        #expect(!llm.requests[0].user.contains("sk-abcdef"))
        #expect(speech.spoken.map(\.text) == ["api: It set the token to a hidden value and went on."])
    }

    @Test func aReplyToAnotherAgentSaysSoAndIsHeardWithTheCueUnderTheTakeItFollowed() async {
        let (output, speech, llm) = make()
        let heard = listening(output)
        output.finished(conversation: "pi:s1", handle: "api", answer: "The cache has a race.", origin: "r1", cause: .sender(.agent))
        await settled()
        #expect(speech.spoken.map(\.text) == ["api, answering another agent: The cache has a race."])
        #expect(llm.requests.isEmpty)
        speech.start()
        #expect(heard().map(\.text) == ["api, answering another agent: The cache has a race."])
    }

    @Test func theConversationIsSpokenApartFromTheReplyAndHeardAsOneLine() async {
        let (output, speech, _) = make()
        let heard = listening(output)
        output.finished(conversation: "pi:s1", handle: "api", answer: "The cache has a race.", origin: "r1", cause: .sender(.agent))
        await settled()
        #expect(speech.lines == [SpokenLine(lead: "api, answering another agent", body: "The cache has a race.")])
        speech.start()
        #expect(heard().map(\.text) == ["api, answering another agent: The cache has a race."])
        speech.finish()
        #expect(output.answer(conversation: "pi:s2", handle: "docs", "docs is working.", whileTrue: { true }))
        await settled()
        #expect(speech.lines.last == SpokenLine(lead: nil, body: "docs is working."))
    }

    @Test func aLongReplyToADictationIsSummarizedWithTheDictationAndAReplyToAnotherSenderWithout() async {
        let (output, speech, llm) = make()
        let long = Array(repeating: "Then more words.", count: 20).joined(separator: " ")
        llm.replies = ["On all four, they are done.", "The cache has a race."]
        output.finished(conversation: "pi:s1", handle: "api", answer: long, origin: "r1", cause: .request("Yes to all four."))
        await settled()
        speech.finish()
        output.finished(conversation: "pi:s2", handle: "docs", answer: long, origin: "r2", cause: .sender(.agent))
        await settled()
        #expect(llm.requests.map(\.user) == ["Request:\nYes to all four.\n\nReply:\n" + long, long])
        #expect(speech.spoken.map(\.text) == ["api: On all four, they are done.", "docs, answering another agent: The cache has a race."])
    }

    @Test func aReplyRightAfterItsDictationIsSummarizedWithoutItUnlessOtherRepliesWait() async {
        let (output, speech, llm) = make()
        let long = Array(repeating: "Then more words.", count: 20).joined(separator: " ")
        llm.replies = ["They are done.", "The docs are done.", "On the docs, done."]
        output.finished(conversation: "pi:s1", handle: "api", answer: long, origin: "r1", cause: .request("Yes to all four.", named: false))
        await settled()
        output.finished(conversation: "pi:s2", handle: "docs", answer: long, origin: "r2", cause: .request("Update the docs.", named: false))
        await settled()
        speech.finish()
        await settled()
        #expect(llm.requests.map(\.user) == [long, "Request:\nUpdate the docs.\n\nReply:\n" + long])
    }

    @Test func aConversationInFrontWhenItFinishesIsNeitherSpokenNorSentForASummary() async {
        let (output, speech, llm) = make(inFront: { $0 == "pi:s1" })
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        output.finished(conversation: "pi:s1", handle: "api", answer: long)
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Docs done.")
        await settled()
        #expect(speech.spoken.map(\.text) == ["docs: Docs done."])
        #expect(llm.requests.isEmpty)
        #expect(output.pendingSummaries == 0)
    }

    @Test func aReplySkippedBecauseItsConversationWasInFrontIsReportedForTheTakeThatAskedForIt() async {
        let (output, _, _) = make(inFront: { $0 == "pi:s1" })
        var unread: [(SpokenResultOutput.Unread, String)] = []
        output.onUnread = { unread.append(($0, $1)) }
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.", origin: "r1")
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Docs done.", origin: "r2")
        await settled()
        output.finished(conversation: "pi:s1", handle: "api", answer: "Typed turn.")
        await settled()
        #expect(unread.map(\.0) == [.inFront(name: "api")])
        #expect(unread.map(\.1) == ["r1"])
    }

    enum UnreadState: CaseIterable { case preparing, queued, playingUnheard, playingHeard, mergedUnheard, replayed }
    enum UnreadEvent: CaseIterable { case supersede, supersedeBySameTake, forget, withdraw, stop, endedWhileDictating, endedIdle }

    private static let wordy = Array(repeating: "Then more words.", count: 20).joined(separator: " ")

    private static func kind(_ unread: SpokenResultOutput.Unread) -> String {
        switch unread {
        case .inFront: "in front"
        case .replaced: "replaced"
        case .dictationStarted: "dictation"
        case .cancelled: "cancelled"
        case .disconnected: "disconnected"
        case .stopped: "stopped"
        case .notStarted: "not started"
        case .noText: "no text"
        }
    }

    private static func expectedUnread(_ state: UnreadState, _ event: UnreadEvent) -> [String] {
        let origins = state == .mergedUnheard ? ["a", "a2"] : ["a"]
        let reason: String? = switch (state, event) {
        case (.playingHeard, _), (.replayed, _): nil
        case (_, .supersede): "replaced"
        case (_, .forget): "disconnected"
        case (_, .withdraw): "cancelled"
        case (_, .stop): "stopped"
        case (.preparing, .endedWhileDictating), (.preparing, .endedIdle), (.queued, .endedWhileDictating), (.queued, .endedIdle): nil
        case (_, .endedWhileDictating): "dictation"
        case (_, .endedIdle): "not started"
        case (_, .supersedeBySameTake): "replaced"
        }
        guard let reason else { return [] }
        let reported = event == .supersedeBySameTake ? origins.filter { $0 != "a" } : origins
        return reported.map { "\($0) \(reason)" }
    }

    @Test(arguments: UnreadState.allCases)
    func aReplyDroppedBeforeItIsHeardIsReportedForItsTakeWithWhyAndOneHeardOrReplayedIsNot(state: UnreadState) async {
        for event in UnreadEvent.allCases {
            let silencer = SpeechSilencer()
            let llm = FakeLLM()
            let (output, speech, _) = make(llm: llm, permits: state != .mergedUnheard, silencer: silencer)
            var unread: [String] = []
            output.onUnread = { unread.append("\($1) \(Self.kind($0))") }
            switch state {
            case .preparing:
                llm.holds = true
                output.finished(conversation: "pi:s1", handle: "api", answer: Self.wordy, origin: "a")
            case .queued:
                output.finished(conversation: "pi:s0", handle: "cli", answer: "Playing.")
                output.finished(conversation: "pi:s1", handle: "api", answer: "Queued.", origin: "a")
            case .playingUnheard:
                output.finished(conversation: "pi:s1", handle: "api", answer: "Playing.", origin: "a")
            case .playingHeard:
                output.finished(conversation: "pi:s1", handle: "api", answer: "Playing.", origin: "a")
                await settled()
                speech.start()
            case .mergedUnheard:
                output.finished(conversation: "pi:s0", handle: "cli", answer: "Playing.")
                await settled()
                output.finished(conversation: "pi:s1", handle: "api", answer: Self.wordy, origin: "a")
                output.finished(conversation: "pi:s2", handle: "docs", answer: Self.wordy, origin: "a2")
                await settled()
                speech.finish()
            case .replayed:
                output.finished(conversation: "pi:s1", handle: "api", answer: "Playing.", origin: "a")
                await settled()
                speech.start()
                speech.finish()
                _ = output.repeatLast()
            }
            await settled()
            switch event {
            case .supersede: output.finished(conversation: "pi:s1", handle: "api", answer: "Newer.", origin: "b")
            case .supersedeBySameTake: output.finished(conversation: "pi:s1", handle: "api", answer: "Newer.", origin: "a")
            case .forget: output.forget(conversation: "pi:s1")
            case .withdraw: output.withdraw(conversation: "pi:s1")
            case .stop: output.stop()
            case .endedWhileDictating: silencer.recordingStarted()
            case .endedIdle: speech.finish()
            }
            await settled()
            #expect(unread == Self.expectedUnread(state, event), "\(state) then \(event)")
            llm.release()
            await settled()
        }
    }

    @Test func aReplyPreparedAfterReadingWasTurnedOffIsReportedAndNotLeftPreparing() async {
        let box = SettingsBox(SpokenResultSettings(enabled: true, connection: "omlx"))
        let llm = FakeLLM()
        llm.holds = true
        let connection = connection
        let output = SpokenResultOutput(
            client: llm, permits: { _ in true }, speech: FakeSpeech(), silencer: SpeechSilencer(), settings: { box.value },
            connection: { $0 == connection.id ? connection : nil })
        var unread: [String] = []
        output.onUnread = { unread.append("\($1) \(Self.kind($0))") }
        output.finished(conversation: "pi:s1", handle: "api", answer: Self.wordy, origin: "a")
        await waitFor { llm.holding }
        box.value.enabled = false
        llm.release()
        await waitFor { unread == ["a stopped"] }
        #expect(unread == ["a stopped"])
        #expect(output.pendingSummaries == 0)
    }

    @Test func aResultStillCheckingWhatIsInFrontIsReplacedByANewerOneAndDroppedByStop() async {
        let gate = FrontGate()
        let (output, speech, llm) = make(inFront: { _ in await gate.wait() })
        made.gates.append { gate.isWaiting }
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        output.finished(conversation: "pi:s1", handle: "api", answer: "Second.")
        output.finished(conversation: "pi:s2", handle: "docs", answer: long)
        await settled()
        output.stop()
        gate.open()
        await settled()
        #expect(speech.spoken.isEmpty)
        #expect(llm.requests.isEmpty)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Third.")
        output.finished(conversation: "pi:s1", handle: "api", answer: "Fourth.")
        await settled()
        gate.open()
        await settled()
        #expect(speech.spoken.map(\.text) == ["api: Fourth."])
    }

    private func listening(_ output: SpokenResultOutput) -> () -> [SpokenResultOutput.Heard] {
        var heard: [SpokenResultOutput.Heard] = []
        output.onHeard = { heard.append($0) }
        return { heard }
    }

    @Test func theLogSaysWhichTakesReplyWasReadHeldOrDroppedAndWhyWithoutItsNameOrText() async {
        var lines: [String] = []
        let (output, speech, _) = make(inFront: { $0 == "pi:front" }, note: { lines.append($0) })
        output.finished(conversation: "pi:s1", handle: "api", answer: "Secret result.", origin: "r1", agent: "pi")
        await settled()
        speech.start()
        output.finished(conversation: "claude:s2", handle: "docs", answer: "Second.", origin: "r2", agent: "claude")
        await settled()
        output.finished(conversation: "pi:front", handle: "web", answer: "Shown already.", origin: "r3", agent: "pi")
        output.finished(conversation: "nocolon", handle: "cli", answer: "   ", origin: "r4")
        await settled()
        output.stop()
        await settled()
        #expect(lines == [
            "reply to request r1 from pi queued to be read",
            "reply to request r1 from pi read aloud",
            "reply to request r2 from claude queued to be read",
            "reply to request r4 from an agent not read aloud: it had no text",
            "reply to request r3 from pi not read aloud: its conversation was in front when it finished",
            "reply to request r2 from claude not read aloud: reading replies was stopped",
        ])
        #expect(!lines.contains { $0.contains("api") || $0.contains("docs") || $0.contains("Secret") || $0.contains("nocolon") })
    }

    @Test func aReplyWithNoTextOneTheVoiceNeverStartedAndOneLeftWhenReadingWasTurnedOffAreEachReportedForTheirTake() async {
        var unread: [String] = []
        let (empty, _, _) = make()
        empty.onUnread = { unread.append("\($1) \($0.reason)") }
        empty.finished(conversation: "pi:s1", handle: "api", answer: "  ", origin: "a")
        await settled()
        let (refused, speech, _) = make()
        speech.refuses = true
        refused.onUnread = { unread.append("\($1) \($0.reason)") }
        refused.finished(conversation: "pi:s1", handle: "api", answer: "Done.", origin: "b")
        await settled()
        let box = SettingsBox(SpokenResultSettings(enabled: true, connection: "omlx"))
        let playing = FakeSpeech()
        let switched = SpokenResultOutput(
            client: FakeLLM(), permits: { _ in true }, speech: playing, silencer: SpeechSilencer(), settings: { box.value },
            connection: { _ in nil })
        switched.onUnread = { unread.append("\($1) \($0.reason)") }
        switched.finished(conversation: "pi:s0", handle: "cli", answer: "Playing.")
        await settled()
        switched.finished(conversation: "pi:s1", handle: "api", answer: "Queued.", origin: "c")
        await settled()
        box.value.enabled = false
        playing.start()
        playing.finish()
        await settled()
        #expect(unread == ["a it had no text", "b it did not start playing", "c reading replies was stopped"])
    }

    @Test func aReplyIsReportedAsHeardOnceItIsAudibleWithTheTakeThatAskedForIt() async {
        let (output, speech, _) = make()
        let heard = listening(output)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.", origin: "r1")
        await settled()
        #expect(heard().isEmpty)
        speech.start()
        let unnumbered: [SpokenResultOutput.Heard] = heard().map { heard in
            var unnumbered = heard
            unnumbered.reply = nil
            return unnumbered
        }
        #expect(unnumbered == [.init(conversation: "pi:s1", name: "api", text: "api: Done.", connection: nil, origin: "r1")])
        #expect(heard().first?.reply != nil)
        speech.finish()
        #expect(heard().count == 1)
    }

    @Test func theOutputSaysItIsBusyUntilEachReplyHasAnOutcomeAndAgainWhenALaterOneArrives() async {
        let (output, speech, _) = make()
        var busy: [Bool] = []
        output.onBusyChange = { busy.append($0) }
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.", origin: "r1")
        await settled()
        #expect(busy == [true])
        speech.start()
        await settled()
        #expect(busy == [true, false])
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done again.", origin: "r1")
        await settled()
        #expect(busy == [true, false, true])
        speech.finish()
        await settled()
        speech.start()
        await settled()
        #expect(busy == [true, false, true, false])
    }

    @Test func aReplyShownAsTextLeavesTheOutputQuietWhileItsPanelIsStillShowing() async {
        let (output, _, _) = make(settings: SpokenResultSettings(enabled: true, connection: "omlx", textOnly: true))
        var busy: [Bool] = []
        output.onBusyChange = { busy.append($0) }
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.", origin: "r1")
        await settled()
        #expect(busy == [true, false])
        #expect(output.isIdle == false)
    }

    @Test func aReplyHeldBecauseItsConversationIsInFrontEndsBusyOnceItIsReported() async {
        let (output, _, _) = make(inFront: { _ in true })
        var busy: [Bool] = []
        output.onBusyChange = { busy.append($0) }
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.", origin: "r1")
        await settled()
        #expect(busy == [true, false])
    }

    @Test func aReplyIsReportedWithWhatItAnswered() async {
        let (output, speech, _) = make()
        let heard = listening(output)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.", origin: "r1", cause: .sender(.agent))
        await settled()
        speech.start()
        speech.finish()
        output.finished(conversation: "pi:s1", handle: "api", answer: "Also done.", origin: "r2")
        await settled()
        speech.start()
        #expect(heard().map(\.cause) == [.sender(.agent), nil])
    }

    @Test func aReplyIsReportedWithTheAttemptThatSpokeItAndTheVoiceThatReadIt() async {
        let (output, speech, _) = make()
        let heard = listening(output)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.", origin: "r1")
        await settled()
        speech.attempt = "attempt-1"
        speech.reader = .macOS
        speech.macOSReason = "the natural voice took too long"
        speech.start()
        #expect(heard().map(\.attempt) == ["attempt-1"])
        #expect(heard().map(\.reader) == [.macOS])
        #expect(heard().map(\.reason) == ["the natural voice took too long"])
    }

    @Test func aSummaryIsReportedWithTheServiceThatWroteIt() async {
        let (output, speech, llm) = make()
        let heard = listening(output)
        llm.reply = "It passed."
        output.finished(conversation: "pi:s1", handle: "api", answer: Array(repeating: "Then more words.", count: 30).joined(separator: " "))
        await settled()
        speech.start()
        #expect(heard().map(\.connection) == ["Local"])
        #expect(heard().map(\.origin) == [nil])
    }

    @Test func anEndingIsReportedAsAReply() async {
        let (output, speech, _) = make()
        let heard = listening(output)
        output.ended(conversation: "pi:s1", handle: "api", body: "Ended with an error.", requested: false, origin: "r2")
        await settled()
        speech.start()
        #expect(heard().map(\.origin) == ["r2"])
    }

    @Test func aNoticeIsNeverReportedAsHeard() async {
        let (output, speech, _) = make(settings: SpokenResultSettings(enabled: true))
        let heard = listening(output)
        output.attention(conversation: "pi:s1", handle: "api", .approval)
        await settled()
        speech.start()
        #expect(speech.spoken.count == 1)
        #expect(heard().isEmpty)
    }

    @Test func nothingIsReportedForWhatWasNeverAudibleARepeatOrAnAnswerToAQuestion() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        let heard = listening(output)
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        await settled()
        output.withdraw(conversation: "pi:s1")
        speech.finish()
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Docs done.")
        await settled()
        speech.start()
        speech.finish()
        #expect(output.repeatLast() == .repeating("docs"))
        speech.start()
        speech.finish()
        #expect(output.answer(conversation: "pi:s1", handle: "api", "api is working.", whileTrue: { true }))
        speech.start()
        speech.finish()
        #expect(heard().map(\.text) == ["docs: Docs done."])
    }

    @Test func theWholeLastReplyIsReadOnRequestInItsSpokenFormAndNeverRecordedAsHeard() async {
        let (output, speech, llm) = make()
        let heard = listening(output)
        let reply = Self.wordy + "\n\n- CI fails on lint, see https://ci.example.com/run/88."
        output.finished(conversation: "pi:s1", handle: "api", answer: reply, origin: "a")
        await settled()
        speech.start()
        speech.finish()
        #expect(speech.spoken.last?.text == "api: \(llm.reply)")

        #expect(output.readWholeLast() == .repeating("api"))
        await settled()
        #expect(speech.spoken.last?.text == "api: \(SpokenResult.whole(reply))")
        #expect(speech.spoken.last?.text.hasSuffix("CI fails on lint, see a link.") == true)
        speech.start()
        speech.finish()
        #expect(heard().map(\.text) == ["api: \(llm.reply)"])
    }

    final class Front { var shown = true }

    final class HeldFront: @unchecked Sendable {
        var waiting: CheckedContinuation<Bool, Never>?
        var isWaiting: Bool { waiting != nil }
        func ask() async -> Bool { await withCheckedContinuation { waiting = $0 } }
        func answer(_ shown: Bool) { waiting?.resume(returning: shown); waiting = nil }
    }

    @Test func stillWorkingIsSaidOnlyWhenTurnedOnAndTheConversationIsNotInFront() async {
        let (off, offSpeech, _) = make()
        off.stillWorking(conversation: "pi:s1", handle: "api", while: { true })
        await settled()
        #expect(offSpeech.spoken.isEmpty)

        let front = Front()
        let (output, speech, _) = make(
            settings: SpokenResultSettings(enabled: true, connection: "omlx", stillWorking: true), inFront: { _ in front.shown })
        output.stillWorking(conversation: "pi:s1", handle: "api", while: { true })
        await settled()
        #expect(speech.spoken.isEmpty)
        front.shown = false
        output.stillWorking(conversation: "pi:s1", handle: "api", while: { false })
        await settled()
        #expect(speech.spoken.isEmpty)
        output.stillWorking(conversation: "pi:s1", handle: "api", while: { true })
        await settled()
        #expect(speech.spoken.map(\.text) == ["api: \(SpokenResult.stillWorkingBody)"])
    }

    @Test func aReplyThatArrivesWhileTheStillWorkingCheckWaitsIsNeverReplacedByIt() async {
        let held = HeldFront()
        let (output, speech, _) = make(
            settings: SpokenResultSettings(enabled: true, connection: "omlx", stillWorking: true),
            inFront: { conversation in conversation == "pi:s1" ? await held.ask() : false })
        made.gates.append { held.isWaiting }
        output.finished(conversation: "pi:s0", handle: "cli", answer: "Playing.")
        await settled()
        speech.start()
        output.stillWorking(conversation: "pi:s1", handle: "api", while: { true })
        await settled()
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done here.")
        await settled()
        held.answer(false)
        await settled()
        speech.finish()
        await settled()
        #expect(speech.spoken.map(\.text) == ["cli: Playing.", "api: Done here."])
    }

    @Test func stopCancelsAStillWorkingCheckThatIsStillWaitingOnFocus() async {
        let held = HeldFront()
        let (output, speech, _) = make(
            settings: SpokenResultSettings(enabled: true, connection: "omlx", stillWorking: true), inFront: { _ in await held.ask() })
        output.stillWorking(conversation: "pi:s1", handle: "api", while: { true })
        await settled()
        #expect(!output.isIdle)
        output.stop()
        held.answer(false)
        await settled()
        #expect(speech.spoken.isEmpty)
    }

    @Test func aStillWorkingCueIsNeverQueuedBehindOtherSpeech() async {
        let (output, speech, _) = make(settings: SpokenResultSettings(enabled: true, connection: "omlx", stillWorking: true))
        output.finished(conversation: "pi:s0", handle: "cli", answer: "Playing.")
        await settled()
        speech.start()
        output.stillWorking(conversation: "pi:s1", handle: "api", while: { true })
        await settled()
        speech.finish()
        await settled()
        #expect(speech.spoken.map(\.text) == ["cli: Playing."])
    }

    @Test func noStillWorkingCueWhileARecordingHoldsSpeechOrIfOneStartsDuringTheFocusCheck() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(settings: SpokenResultSettings(enabled: true, connection: "omlx", stillWorking: true), silencer: silencer)
        silencer.recordingStarted()
        output.stillWorking(conversation: "pi:s1", handle: "api", while: { true })
        await settled()
        silencer.recordingEnded()
        await settled()
        #expect(speech.spoken.isEmpty)

        let held = HeldFront()
        let silencer2 = SpeechSilencer()
        let (late, lateSpeech, _) = make(
            settings: SpokenResultSettings(enabled: true, connection: "omlx", stillWorking: true), silencer: silencer2,
            inFront: { _ in await held.ask() })
        late.stillWorking(conversation: "pi:s1", handle: "api", while: { true })
        await settled()
        silencer2.recordingStarted()
        held.answer(false)
        await settled()
        silencer2.recordingEnded()
        await settled()
        #expect(lateSpeech.spoken.isEmpty)
    }

    @Test func aStillWorkingCueCutOffByAnAnswerIsNotReadAgain() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(settings: SpokenResultSettings(enabled: true, connection: "omlx", stillWorking: true), silencer: silencer)
        output.stillWorking(conversation: "pi:s1", handle: "api", while: { true })
        await settled()
        speech.start()
        let answer = silencer.registered(FakeSpeech())
        silencer.speak("An answer.", voice: nil, with: answer, resumingInterrupted: true)
        answer.finish()
        silencer.released(answer)
        await settled()
        #expect(speech.spoken.map(\.text) == ["api: \(SpokenResult.stillWorkingBody)"])
    }

    @Test func twoFailedSummariesMergedIntoOneNoticeStillLeaveTheNewestReplyToReadWhole() async {
        let llm = FakeLLM()
        llm.fails = true
        let (output, speech, _) = make(llm: llm)
        output.finished(conversation: "pi:s0", handle: "cli", answer: "Playing.")
        await settled()
        speech.start()
        output.finished(conversation: "pi:s1", handle: "api", answer: Self.wordy + " First.")
        output.finished(conversation: "pi:s2", handle: "docs", answer: Self.wordy + " Second.")
        await settled()
        speech.finish()
        await settled()
        speech.start()
        speech.finish()
        #expect(output.readWholeLast() == .repeating("docs"))
        await settled()
        #expect(speech.spoken.last?.text == "docs: \(SpokenResult.whole(Self.wordy + " Second."))")
    }

    @Test func noStillWorkingCueWhileTheConversationWaitsForAnApproval() async {
        let (output, speech, _) = make(settings: SpokenResultSettings(enabled: true, connection: "omlx", stillWorking: true))
        output.attention(conversation: "pi:s1", handle: "api", .approval)
        await settled()
        speech.start()
        speech.finish()
        output.stillWorking(conversation: "pi:s1", handle: "api", while: { true })
        await settled()
        #expect(speech.spoken.map(\.text) == ["api: \(SpokenResult.notice(.approval))"])
    }

    @Test func theWholeReplyIsTheLastReplyEvenAfterANoticeAndARepeatStillGivesTheSummary() async {
        let (output, speech, llm) = make(settings: SpokenResultSettings(enabled: true, connection: "omlx", stillWorking: true))
        let reply = Self.wordy + " Finally done."
        output.finished(conversation: "pi:s1", handle: "api", answer: reply)
        await settled()
        speech.start()
        speech.finish()
        output.stillWorking(conversation: "pi:s2", handle: "docs", while: { true })
        await settled()
        speech.start()
        speech.finish()
        #expect(output.readWholeLast() == .repeating("api"))
        await settled()
        #expect(speech.spoken.last?.text == "api: \(SpokenResult.whole(reply))")
        speech.start()
        speech.finish()
        #expect(output.repeatLast() == .repeating("docs"))
        await settled()
        #expect(speech.spoken.last?.text == "docs: \(SpokenResult.stillWorkingBody)")
        #expect(llm.requests.count == 1)
    }

    @Test(arguments: [true, false])
    func theWholeReplyIsThereWhenItsSummaryFailedOrNoServiceIsChosen(_ serviceFails: Bool) async {
        let llm = FakeLLM()
        llm.fails = serviceFails
        let (output, speech, _) = make(
            settings: SpokenResultSettings(enabled: true, connection: serviceFails ? "omlx" : ""), llm: llm)
        let reply = Self.wordy + " Finally done."
        output.finished(conversation: "pi:s1", handle: "api", answer: reply)
        await settled()
        speech.start()
        speech.finish()
        #expect(output.hasReplyToRead)
        #expect(output.readWholeLast() == .repeating("api"))
        await settled()
        #expect(speech.spoken.last?.text == "api: \(SpokenResult.whole(reply))")
    }

    @Test func withNoReplyHeardThereIsNothingToReadWhole() {
        let (output, _, _) = make()
        #expect(output.readWholeLast() == .nothingHeard)
    }

    @Test func aRefusedDictationIsSpokenOnceEvenWithItsConversationInFrontAndIsNotRecordedAgain() async {
        let (output, speech, llm) = make(inFront: { _ in true })
        let heard = listening(output)
        output.refused(conversation: "pi:s1", "Not sent to api: its prompt box already has text.")
        await settled()
        speech.start()
        speech.finish()
        await settled()
        #expect(speech.spoken.map(\.text) == ["Not sent to api: its prompt box already has text."])
        #expect(llm.requests.isEmpty)
        #expect(heard().isEmpty)
    }

    @Test func aRefusalAndAReplyFromOneConversationDoNotReplaceEachOther() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        output.refused(conversation: "pi:s1", "Not sent to api: its prompt box already has text.")
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done again.")
        await settled()
        #expect(speech.spoken.isEmpty)
        silencer.recordingEnded()
        speech.start()
        speech.finish()
        speech.start()
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["Not sent to api: its prompt box already has text.", "api: Done again."])
    }

    @Test func refusalsOfTwoConversationsForTheSameReasonAreBothSpoken() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        silencer.recordingStarted()
        output.refused(conversation: "pi:s1", "That conversation has ended. Nothing sent.")
        output.refused(conversation: "pi:s2", "That conversation has ended. Nothing sent.")
        silencer.recordingEnded()
        speech.start()
        speech.finish()
        speech.start()
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["That conversation has ended. Nothing sent.", "That conversation has ended. Nothing sent."])
    }

    @Test func aRefusalIsNotSpokenWithSpokenUpdatesOff() async {
        let (output, speech, _) = make(settings: SpokenResultSettings(enabled: false, connection: "omlx"))
        output.refused(conversation: "pi:s1", "Not sent to api: its prompt box already has text.")
        await settled()
        #expect(speech.spoken.isEmpty)
    }

    @Test func repeatReplaysTheLastSummaryHeardAheadOfThoseWaiting() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        #expect(output.repeatLast() == .nothingHeard)
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        await settled()
        #expect(output.repeatLast() == .nothingHeard)
        speech.start()
        output.stop()
        silencer.recordingStarted()
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Docs done.")
        await settled()
        #expect(output.repeatLast() == .repeating("api"))
        silencer.recordingEnded()
        speech.start()
        speech.finish()
        speech.start()
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["api: First.", "api: First.", "docs: Docs done."])
        #expect(output.repeatLast() == .repeating("docs"))
    }

    @Test func aReplayWaitingForTheDictationHUDIsNotReplacedByANewerResultForThatConversation() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        await settled()
        speech.start()
        speech.finish()
        silencer.dictationHUD(visible: true)
        #expect(output.repeatLast() == .repeating("api"))
        output.finished(conversation: "pi:s1", handle: "api", answer: "Second.")
        await settled()
        silencer.dictationHUD(visible: false)
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["api: First.", "api: First.", "api: Second."])
    }

    @Test func aReplayedUnavailableNoticeIsReadExactlyAsHeardAndLeavesOthersWaiting() async {
        let silencer = SpeechSilencer()
        let failing = FakeLLM()
        failing.fails = true
        let (output, speech, _) = make(llm: failing, silencer: silencer)
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: long)
        await settled()
        output.finished(conversation: "pi:s2", handle: "docs", answer: long)
        await settled()
        silencer.recordingEnded()
        speech.start()
        speech.finish()
        silencer.recordingStarted()
        output.finished(conversation: "pi:s3", handle: "web", answer: long)
        await settled()
        #expect(output.repeatLast() == .repeating("api and docs"))
        silencer.recordingEnded()
        speech.finish()
        #expect(speech.spoken.map(\.text) == [
            "api and docs: No summaries of the long replies. Open the conversations for the results.", "api and docs: No summaries of the long replies. Open the conversations for the results.",
            "web: No summary of the long reply. Open the conversation for the result.",
        ])
    }

    @Test func repeatSaysSummariesAreOffAndPlaysNothingWhileTheyAre() async {
        let box = SettingsBox(SpokenResultSettings(enabled: true, connection: "omlx"))
        let speech = FakeSpeech()
        let output = SpokenResultOutput(
            client: FakeLLM(), permits: { _ in true }, speech: speech, silencer: SpeechSilencer(), settings: { box.value },
            connection: { $0 == "omlx" ? Connection(id: "omlx", name: "Local", provider: .openaiCompatible, model: "qwen", keyRef: "k") : nil })
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        await settled()
        speech.start()
        speech.finish()
        box.value.enabled = false
        output.settingsChanged()
        #expect(output.repeatLast() == .off)
        #expect(speech.spoken.count == 1)
    }

    @Test func anAnswerTheUserAskedForPlaysNextEvenInFrontAndWithoutTheService() async {
        let silencer = SpeechSilencer()
        let (output, speech, llm) = make(settings: SpokenResultSettings(enabled: true), silencer: silencer, inFront: { _ in true })
        silencer.recordingStarted()
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Docs done.")
        #expect(output.answer(conversation: "pi:s1", handle: "api", "api is working.", whileTrue: { true }))
        silencer.recordingEnded()
        await settled()
        #expect(speech.spoken.map(\.text) == ["api is working."])
        #expect(llm.requests.isEmpty)
        speech.start()
        #expect(output.repeatLast() == .repeating("api"))
    }

    @Test func anAnswerIsNotSpokenWhileSpokenRepliesAreOff() async {
        let (output, speech, _) = make(settings: SpokenResultSettings(enabled: false, connection: "omlx"))
        #expect(!output.answer(conversation: "pi:s1", handle: "api", "api is working.", whileTrue: { true }))
        await settled()
        #expect(speech.spoken.isEmpty)
    }

    @Test func anAnswerThatStoppedBeingTrueWhileItWaitedIsDroppedButRepeatThatStillReplaysIt() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(settings: SpokenResultSettings(enabled: true), silencer: silencer)
        var stillWaiting = true
        silencer.recordingStarted()
        #expect(output.answer(conversation: "pi:s1", handle: "api", "api is waiting for approval.", whileTrue: { stillWaiting }))
        stillWaiting = false
        silencer.recordingEnded()
        await settled()
        #expect(speech.spoken.isEmpty)
        #expect(output.answer(conversation: "pi:s1", handle: "api", "api is working.", whileTrue: { stillWaiting }))
        stillWaiting = true
        #expect(output.answer(conversation: "pi:s1", handle: "api", "api is ready.", whileTrue: { stillWaiting }))
        await settled()
        #expect(speech.spoken.map(\.text) == ["api is ready."])
        speech.start()
        speech.finish()
        stillWaiting = false
        #expect(output.repeatLast() == .repeating("api"))
        #expect(speech.spoken.map(\.text) == ["api is ready.", "api is ready."])
    }

    @Test func anAnswerThatStopsBeingTrueWhileItsAudioIsPreparedIsStoppedAndNotHeard() async {
        let (output, speech, _) = make(settings: SpokenResultSettings(enabled: true))
        var stillTrue = true
        #expect(output.answer(conversation: "pi:s1", handle: "api", "api is ready.", whileTrue: { stillTrue }))
        await settled()
        #expect(speech.spoken.map(\.text) == ["api is ready."])
        stillTrue = false
        let stops = speech.stops
        speech.start()
        #expect(speech.stops == stops + 1)
        #expect(!speech.isSpeaking)
        #expect(output.repeatLast() == .nothingHeard)
    }

    @Test func anAnswerReplacesAPendingNoticeForItsConversationButKeepsOtherReplies() async {
        let silencer = SpeechSilencer()
        let (output, speech, llm) = make(silencer: silencer)
        llm.holds = true
        silencer.recordingStarted()
        output.attention(conversation: "pi:s1", handle: "api", .approval)
        output.attention(conversation: "pi:s3", handle: "web", .waiting(AgentPrompt(kind: "confirm", tool: "bash")))
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Docs done.")
        await settled()
        #expect(output.answer(conversation: "pi:s1", handle: "api", "api is waiting for approval.", whileTrue: { true }))
        #expect(output.answer(conversation: "pi:s3", handle: "web", "web has a dialog open.", whileTrue: { true }))
        llm.release()
        silencer.recordingEnded()
        await settled()
        speech.start()
        speech.finish()
        await settled()
        #expect(speech.spoken.map(\.text) == ["web has a dialog open.", "docs: Docs done."])
    }

    @Test func aDescriptionThatCannotTellWhatIsAskedIsNone() async {
        let (output, _, llm) = make()
        llm.reply = SpokenResult.notice(.waiting(AgentPrompt()))
        #expect(await output.describe(AgentPrompt(kind: "custom", tool: "bash"), handle: "api") == nil)
    }

    @Test func aWaitingPromptIsDescribedOnlyThroughTheChosenService() async {
        let prompt = AgentPrompt(kind: "confirm", tool: "bash", detail: "git push origin main")
        let (output, _, llm) = make()
        llm.reply = "Asks whether to allow pushing to main."
        #expect(await output.describe(prompt, handle: "api") == "Asks whether to allow pushing to main.")
        #expect(llm.requests.count == 1)
        let (unset, _, unsetLLM) = make(settings: SpokenResultSettings(enabled: true))
        #expect(await unset.describe(prompt, handle: "api") == nil)
        #expect(unsetLLM.requests.isEmpty)
    }

    @Test func aNoticeIsSpokenWithTheSwitchAloneAndNeverAsksTheService() async {
        let (output, speech, llm) = make(settings: SpokenResultSettings(enabled: true))
        output.attention(conversation: "pi:s1", handle: "api", .approval)
        await settled()
        #expect(speech.spoken.map(\.text) == ["api: Waiting for approval."])
        #expect(llm.requests.isEmpty)
        let (off, offSpeech, _) = make(settings: SpokenResultSettings(enabled: false, connection: "omlx"))
        off.attention(conversation: "pi:s1", handle: "api", .question)
        await settled()
        #expect(offSpeech.spoken.isEmpty)
    }

    @Test func aPromptTheAgentWaitsOnIsDescribedByTheServiceAfterRedaction() async {
        let llm = FakeLLM()
        llm.reply = "Asks to allow deleting the build folder."
        let (output, speech, _) = make(llm: llm)
        let prompt = AgentPrompt(
            kind: "select", title: "Allow?", tool: "bash", detail: "rm -rf build sk-abcdefghijklmnopqrstuvwxyz1234",
            said: "Clearing it with ghp_abcdefghijklmnopqrstuvwxyz0123456789.")
        output.attention(conversation: "pi:s1", handle: "api", .waiting(prompt))
        await waitFor { !speech.spoken.isEmpty }
        #expect(speech.spoken.map(\.text) == ["api: Asks to allow deleting the build folder."])
        #expect(llm.requests.count == 1)
        #expect(llm.requests.first?.system.hasPrefix(SpokenResult.waitingPrompt) == true)
        #expect(llm.requests.first?.user.contains("rm -rf build") == true)
        #expect(llm.requests.first?.user.contains("sk-abcdef") == false)
        #expect(llm.requests.first?.user.contains("Clearing it with") == true)
        #expect(llm.requests.first?.user.contains("ghp_abcdef") == false)
    }

    @Test func aPromptIsReadAsWaitingForYouWithoutAServiceOrWhenItsDescriptionFails() async {
        let (bare, bareSpeech, bareLLM) = make(settings: SpokenResultSettings(enabled: true))
        bare.attention(conversation: "pi:s1", handle: "api", .waiting(AgentPrompt(title: "Allow?")))
        await settled()
        #expect(bareSpeech.spoken.map(\.text) == ["api: Waiting for you."])
        #expect(bareLLM.requests.isEmpty)
        let (speechOnly, speechOnlySpeech, speechOnlyLLM) = make(model: "")
        speechOnly.attention(conversation: "pi:s1", handle: "api", .waiting(AgentPrompt(title: "Allow?")))
        await settled()
        #expect(speechOnlySpeech.spoken.map(\.text) == ["api: Waiting for you."])
        #expect(speechOnlyLLM.requests.isEmpty)
        let failing = FakeLLM()
        failing.fails = true
        let (output, speech, _) = make(llm: failing)
        output.attention(conversation: "pi:s1", handle: "api", .waiting(AgentPrompt(title: "Allow?")))
        await waitFor { !speech.spoken.isEmpty }
        #expect(speech.spoken.map(\.text) == ["api: Waiting for you."])
        let (untitled, untitledSpeech, untitledLLM) = make()
        untitled.attention(conversation: "pi:s1", handle: "api", .waiting(AgentPrompt()))
        await settled()
        #expect(untitledSpeech.spoken.map(\.text) == ["api: Waiting for you."])
        #expect(untitledLLM.requests.isEmpty)
    }

    @Test func aSlowServiceGetsAShortBudgetBeforeThePromptIsReadAsWaitingForYou() async {
        let slow = FakeLLM()
        slow.holds = true
        let (output, speech, _) = make(llm: slow, describeDeadlineSeconds: 0.05)
        output.attention(conversation: "pi:s1", handle: "api", .waiting(AgentPrompt(title: "Allow?")))
        await waitFor { !speech.spoken.isEmpty }
        #expect(speech.spoken.map(\.text) == ["api: Waiting for you."])
        slow.release()
    }

    @Test func aPromptAnsweredWhileItIsBeingDescribedIsNeverRead() async {
        let slow = FakeLLM()
        slow.holds = true
        let (output, speech, _) = make(llm: slow)
        output.attention(conversation: "pi:s1", handle: "api", .waiting(AgentPrompt(title: "Allow?")))
        await settled()
        output.attention(conversation: "pi:s1", handle: "api", nil)
        slow.release()
        await settled()
        #expect(speech.spoken.isEmpty)
    }

    @Test func aNoticeForAConversationInFrontIsSkipped() async {
        let (output, speech, _) = make(inFront: { $0 == "pi:s1" })
        output.attention(conversation: "pi:s1", handle: "api", .approval)
        output.attention(conversation: "pi:s2", handle: "docs", .disconnected)
        await settled()
        #expect(speech.spoken.map(\.text) == ["docs: Disconnected before it finished."])
    }

    @Test func aReplyAndANoticeTheUserAskedToHearAreReadEvenInFront() async {
        let (output, speech, _) = make(inFront: { _ in true })
        output.attention(conversation: "pi:s1", handle: "api", .approval, requested: true)
        await settled()
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.", requested: true)
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Docs done.")
        await settled()
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["api: Waiting for approval.", "api: Done."])
    }

    @Test func aTurnThatEndedWithoutAReplySaysHowItEnded() async {
        let (output, speech, llm) = make(inFront: { _ in true })
        output.ended(conversation: "pi:s1", handle: "api", body: "Ended with an error.", requested: true)
        output.ended(conversation: "pi:s2", handle: "docs", body: "Ended with an error.", requested: false)
        await settled()
        #expect(speech.spoken.map(\.text) == ["api: Ended with an error."])
        #expect(llm.requests.isEmpty)
    }

    @Test func withdrawingAConversationDropsWhatIsBeingSummarizedOrWaitsButNotWhatIsPlaying() async {
        let gate = FrontGate()
        let (output, speech, _) = make(inFront: { $0 == "pi:s3" ? await gate.wait() : false })
        made.gates.append { gate.isWaiting }
        output.finished(conversation: "pi:s1", handle: "api", answer: "Playing.")
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Queued.")
        output.finished(conversation: "pi:s3", handle: "web", answer: "Checking.")
        await settled()
        speech.start()
        output.withdraw(conversation: "pi:s1")
        output.withdraw(conversation: "pi:s2")
        output.withdraw(conversation: "pi:s3")
        gate.open()
        await settled()
        #expect(speech.isSpeaking)
        speech.finish()
        await settled()
        #expect(speech.spoken.map(\.text) == ["api: Playing."])
        #expect(output.queued.isEmpty)
        #expect(output.pendingSummaries == 0)
    }

    @Test func withdrawingStopsAReplyHandedToTheVoiceButNotYetAudible() async {
        let (output, speech, _) = make()
        var shown: [SpokenResultOutput.Speaking?] = []
        output.onSpeaking = { shown.append($0) }
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.", requested: true)
        await settled()
        #expect(speech.isSpeaking)
        output.withdraw(conversation: "pi:s1")
        #expect(!speech.isSpeaking)
        speech.start()
        #expect(shown.isEmpty)
    }

    private func waitFor(_ condition: () -> Bool) async {
        await KeyScribeTests.waitFor { condition() }
    }

    @Test func aNoticeCutOffByAnAnswerIsReadAgainAfterIt() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        output.refused(conversation: "pi:s1", "api is waiting for you.")
        await settled()
        speech.start()
        let answer = silencer.registered(FakeSpeech())
        silencer.speak("An answer.", voice: nil, with: answer, resumingInterrupted: true)
        #expect(!speech.isSpeaking)
        answer.finish()
        silencer.released(answer)
        await settled()
        #expect(speech.spoken.map(\.text) == ["api is waiting for you.", "api is waiting for you."])
    }

    @Test func aReplyCutOffByAnAnswerIsLeftForRepeatThat() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        speech.start()
        let answer = silencer.registered(FakeSpeech())
        silencer.speak("An answer.", voice: nil, with: answer, resumingInterrupted: true)
        answer.finish()
        silencer.released(answer)
        await settled()
        #expect(speech.spoken.map(\.text) == ["api: Done."])
        #expect(output.hasReplyToRepeat)
    }

    @Test func aNoticeCutOffByAnythingElseIsNotReadAgain() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        output.refused(conversation: "pi:s1", "api is waiting for you.")
        await settled()
        speech.start()
        let history = silencer.registered(FakeSpeech())
        silencer.speak("Read from History.", voice: nil, with: history)
        history.finish()
        silencer.released(history)
        await settled()
        #expect(speech.spoken.map(\.text) == ["api is waiting for you."])
    }

    @Test func aReplyStoppedByARecordingIsNotReadAgain() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        speech.start()
        silencer.recordingStarted()
        silencer.recordingEnded()
        await settled()
        #expect(speech.spoken.map(\.text) == ["api: Done."])
    }

    @Test func otherAudioIsLoweredOnceAReplyIsAudibleAndRestoredAShortGraceAfterTheLastReply() async {
        let silencer = SpeechSilencer()
        var ducks: [Bool] = []
        let (output, speech, _) = make(silencer: silencer, duck: { ducks.append($0) }, duckGrace: .milliseconds(20))
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Updated.")
        await settled()
        silencer.recordingEnded()
        #expect(speech.spoken.count == 1)
        #expect(ducks.isEmpty)
        speech.start()
        #expect(ducks == [true])
        speech.finish()
        #expect(speech.spoken.count == 2)
        speech.start()
        speech.finish()
        #expect(ducks == [true])
        await waitFor { ducks.count == 2 }
        #expect(ducks == [true, false])
    }

    @Test func aReplyThatArrivesWithinTheGraceDoesNotPumpOtherAudio() async {
        var ducks: [Bool] = []
        let (output, speech, _) = make(duck: { ducks.append($0) })
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        speech.start()
        speech.finish()
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Updated.")
        await settled()
        speech.start()
        #expect(ducks == [true])
    }

    @Test func otherAudioComesBackWhileTheNextReplyIsStillBeingPreparedAndDropsAgainWhenItSpeaks() async {
        let silencer = SpeechSilencer()
        var ducks: [Bool] = []
        let (output, speech, _) = make(silencer: silencer, duck: { ducks.append($0) }, duckGrace: .milliseconds(20))
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Updated.")
        await settled()
        silencer.recordingEnded()
        speech.start()
        speech.finish()
        #expect(speech.spoken.count == 2)
        #expect(ducks == [true])
        await waitFor { ducks.count == 2 }
        #expect(ducks == [true, false])
        speech.start()
        #expect(ducks == [true, false, true])
    }

    @Test func aGraceThatRunsOutAfterTheNextReplyBecameAudibleLeavesOtherAudioDown() async {
        let silencer = SpeechSilencer()
        var ducks: [Bool] = []
        let (output, speech, _) = make(silencer: silencer, duck: { ducks.append($0) }, duckGrace: .milliseconds(20))
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Updated.")
        await settled()
        silencer.recordingEnded()
        speech.start()
        speech.finish()
        speech.start()
        await KeyScribeTests.waitFor(within: .milliseconds(150)) { false }
        #expect(ducks == [true])
    }

    @Test func stoppingAReplyGivesOtherAudioBackAtOnce() async {
        var ducks: [Bool] = []
        let (output, speech, _) = make(duck: { ducks.append($0) })
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        speech.start()
        output.stop()
        #expect(ducks == [true, false])
    }

    enum DuckedReply: CaseIterable { case audible, inGrace }
    enum Dictation: CaseIterable { case recordingStarts, hudShows }

    @Test(arguments: DuckedReply.allCases, Dictation.allCases)
    func aDictationOverAReplysDuckGivesItBackAtOnce(_ reply: DuckedReply, _ dictation: Dictation) async {
        let silencer = SpeechSilencer()
        var ducks: [Bool] = []
        let (output, speech, _) = make(silencer: silencer, duck: { ducks.append($0) })
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        speech.start()
        if reply == .inGrace { speech.finish() }
        #expect(ducks == [true])
        switch dictation {
        case .recordingStarts: silencer.recordingStarted()
        case .hudShows: silencer.dictationHUD(visible: true)
        }
        #expect(ducks == [true, false])
    }

    @Test func aReplyStoppedBeforeItIsAudibleNeverLowersOtherAudio() async {
        var ducks: [Bool] = []
        let (output, speech, _) = make(duck: { ducks.append($0) })
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        #expect(speech.isSpeaking)
        output.stop()
        #expect(ducks.isEmpty)
    }

    @Test func aRequestedResultStaysPendingUntilItPlaysAndALaterReplyNeverErasesIt() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer, inFront: { _ in true })
        var changes = 0
        output.onPendingChange = { changes += 1 }
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: "Tests failed.", requested: true)
        #expect(output.pendingRequested == ["pi:s1"])
        await settled()
        output.finished(conversation: "pi:s1", handle: "api", answer: "I will inspect the failure.")
        await settled()
        #expect(output.pendingRequested == ["pi:s1"])
        silencer.recordingEnded()
        #expect(speech.spoken.map(\.text) == ["api: Tests failed."])
        #expect(output.pendingRequested == ["pi:s1"])
        speech.start()
        #expect(output.pendingRequested.isEmpty)
        #expect(changes == 2)
    }

    @Test func requestedUnavailableNoticesAreReadSeparatelySoEachCanBeCancelledAlone() async {
        let silencer = SpeechSilencer()
        let llm = FakeLLM()
        llm.reply = ""
        let (output, speech, _) = make(llm: llm, silencer: silencer)
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: long, requested: true)
        output.finished(conversation: "pi:s2", handle: "docs", answer: long, requested: true)
        await waitFor { output.queued.count >= 2 }
        #expect(output.queued.count == 2)
        silencer.recordingEnded()
        #expect(speech.spoken.count == 1)
        #expect(speech.spoken.first?.text.contains("docs") == false)
        output.withdraw(conversation: "pi:s2")
        #expect(output.pendingRequested == ["pi:s1"])
        speech.start()
        #expect(output.pendingRequested.isEmpty)
        speech.finish()
        #expect(speech.spoken.count == 1)
    }

    @Test func repliesReadyOutOfOrderAreStillReadInTheOrderTheyWereAskedFor() async {
        let silencer = SpeechSilencer()
        let llm = FakeLLM()
        llm.holds = true
        let (output, speech, _) = make(llm: llm, silencer: silencer)
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: long, requested: true)
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Done.", requested: true)
        await waitFor { output.queued.count >= 1 && llm.holding }
        #expect(output.queued.map(\.conversation) == ["pi:s2"])
        llm.release()
        await waitFor { output.queued.count >= 2 }
        #expect(output.queued.map(\.conversation) == ["pi:s1", "pi:s2"])
        silencer.recordingEnded()
        #expect(speech.spoken.first?.text.hasPrefix("api") == true)
    }

    @Test func aNoticeCancelledBeforeItPlayedIsReadWhenTheUserAsksAgain() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        silencer.recordingStarted()
        output.attention(conversation: "pi:s1", handle: "api", .approval, requested: true)
        await settled()
        output.withdraw(conversation: "pi:s1")
        output.attention(conversation: "pi:s1", handle: "api", .approval, requested: true)
        await settled()
        silencer.recordingEnded()
        #expect(speech.spoken.map(\.text) == ["api: Waiting for approval."])
    }

    @Test func aNewerRequestedReplyReplacesOneStillBeingPreparedAndStaysPending() async {
        let (output, speech, _) = make()
        var shown: [SpokenResultOutput.Speaking?] = []
        output.onSpeaking = { shown.append($0) }
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.", requested: true)
        await settled()
        #expect(speech.isSpeaking)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Second.", requested: true)
        #expect(output.pendingRequested == ["pi:s1"])
        await settled()
        #expect(output.pendingRequested == ["pi:s1"])
        speech.start()
        #expect(shown.map { $0?.text } == ["Second."])
        #expect(output.pendingRequested.isEmpty)
    }

    @Test func aRequestedReplyStoppedBeforeItWasHeardStopsBeingPending() async {
        let (output, speech, _) = make()
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.", requested: true)
        await settled()
        #expect(output.pendingRequested == ["pi:s1"])
        speech.finish()
        #expect(output.pendingRequested.isEmpty)
    }

    @Test func aRequestedReplyWithNoTextSaysSoAndAnUnrequestedOneStaysSilent() async {
        let (output, speech, _) = make(inFront: { _ in false })
        output.finished(conversation: "pi:s1", handle: "api", answer: "  ", requested: true)
        output.finished(conversation: "pi:s2", handle: "docs", answer: "")
        await settled()
        #expect(speech.spoken.map(\.text) == ["api: \(SpokenResult.noTextBody)"])
    }

    @Test func aNoticeSkippedInFrontIsReadOnceTheUserAsksAndOneAlreadyQueuedIsNotRepeated() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer, inFront: { $0 == "pi:s1" })
        silencer.recordingStarted()
        output.attention(conversation: "pi:s1", handle: "api", .approval)
        output.attention(conversation: "pi:s2", handle: "docs", .approval)
        await settled()
        output.attention(conversation: "pi:s1", handle: "api", .approval, requested: true)
        output.attention(conversation: "pi:s2", handle: "docs", .approval, requested: true)
        await settled()
        silencer.recordingEnded()
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["docs: Waiting for approval.", "api: Waiting for approval."])
    }

    @Test func anAutomaticReplyWaitsBehindARequestedOneAndANewerRequestReplacesIt() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: "First requested.", requested: true)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Dictated.")
        await settled()
        #expect(output.queued.map(\.text) == ["api: First requested.", "api: Dictated."])
        output.finished(conversation: "pi:s1", handle: "api", answer: "Second requested.", requested: true)
        await settled()
        #expect(output.queued.map(\.text) == ["api: Second requested."])
        silencer.recordingEnded()
        #expect(speech.spoken.map(\.text) == ["api: Second requested."])
    }

    @Test func aNoticeThatClearsBeforeItPlaysIsWithdrawnAndASummaryWaitingStays() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        silencer.recordingStarted()
        output.attention(conversation: "pi:s1", handle: "api", .approval)
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Docs done.")
        output.attention(conversation: "pi:s3", handle: "web", .question)
        await settled()
        output.attention(conversation: "pi:s1", handle: "api", nil)
        output.attention(conversation: "pi:s2", handle: "docs", nil)
        silencer.recordingEnded()
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["docs: Docs done.", "web: Waiting for an answer."])
    }

    @Test func aNoticeHandedToTheVoiceButNotYetAudibleIsStoppedWhenItClears() async {
        let (output, speech, _) = make()
        var shown: [SpokenResultOutput.Speaking?] = []
        output.onSpeaking = { shown.append($0) }
        output.attention(conversation: "pi:s1", handle: "api", .approval)
        await settled()
        #expect(speech.isSpeaking)
        output.attention(conversation: "pi:s1", handle: "api", nil)
        #expect(!speech.isSpeaking)
        speech.start()
        #expect(shown.isEmpty)
    }

    @Test func aRequestedReplayOfANoticeStillPlaysWhenTheNoticeClears() async {
        let (output, speech, _) = make()
        output.attention(conversation: "pi:s1", handle: "api", .approval)
        await settled()
        speech.start()
        speech.finish()
        #expect(output.repeatLast() == .repeating("api"))
        output.attention(conversation: "pi:s1", handle: "api", nil)
        #expect(speech.isSpeaking)
        speech.start()
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["api: Waiting for approval.", "api: Waiting for approval."])
    }

    @Test func aNewerNoticeSupersedesAnOlderSummaryStillBeingMade() async {
        let silencer = SpeechSilencer()
        let slow = FakeLLM()
        slow.holds = true
        let (output, speech, _) = make(llm: slow, silencer: silencer)
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: long)
        await settled()
        output.attention(conversation: "pi:s1", handle: "api", .approval)
        await settled()
        slow.release()
        await settled()
        silencer.recordingEnded()
        #expect(speech.spoken.map(\.text) == ["api: Waiting for approval."])
    }

    @Test func aNoticeStillBeingCheckedIsDroppedWhenItClears() async {
        let gate = FrontGate()
        let (output, speech, _) = make(inFront: { _ in await gate.wait() })
        output.attention(conversation: "pi:s1", handle: "api", .approval)
        await settled()
        output.attention(conversation: "pi:s1", handle: "api", nil)
        gate.open()
        await settled()
        #expect(speech.spoken.isEmpty)
    }

    @Test func nothingIsSpokenWhenOff() async {
        let off = make(settings: SpokenResultSettings(enabled: false, connection: "omlx"))
        off.0.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        #expect(off.1.spoken.isEmpty && off.2.requests.isEmpty)
    }

    @Test func withoutAServiceAShortReplyIsReadAsItIsAndALongerOneSendsTheUserToTheConversation() async {
        let short = make(settings: SpokenResultSettings(enabled: true))
        short.0.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        let longer = make(settings: SpokenResultSettings(enabled: true))
        longer.0.finished(conversation: "pi:s1", handle: "api", answer: long)
        await settled()
        #expect(short.1.spoken.map(\.text) == ["api: Done."])
        #expect(longer.1.spoken.map(\.text) == ["api: Replied. Open the conversation for the result."])
        #expect(short.2.requests.isEmpty && longer.2.requests.isEmpty)
    }

    @Test func aChosenServiceThatIsGoneRefusedOrHasNoRewriteModelStillReadsAShortReplyAndSaysTheSummaryIsUnavailable() async {
        for (service, permits, model) in [("gone", true, "qwen"), ("omlx", false, "qwen"), ("omlx", true, "")] {
            let settings = SpokenResultSettings(enabled: true, connection: service)
            let short = make(settings: settings, permits: permits, model: model)
            short.0.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
            await settled()
            let longer = make(settings: settings, permits: permits, model: model)
            longer.0.finished(conversation: "pi:s1", handle: "api", answer: long)
            await settled()
            #expect(short.1.spoken.map(\.text) == ["api: Done."])
            #expect(longer.1.spoken.map(\.text) == ["api: No summary of the long reply. Open the conversation for the result."])
            #expect(short.2.requests.isEmpty && longer.2.requests.isEmpty)
        }
    }

    private var long: String { Array(repeating: "word", count: 60).joined(separator: " ") }

    @Test func aSummaryThatFailsTimesOutOrComesBackEmptySaysItIsUnavailable() async throws {
        let failing = FakeLLM()
        failing.fails = true
        let broken = make(llm: failing)
        broken.0.finished(conversation: "pi:s1", handle: "keyscribe blue", answer: long)
        await settled()
        let empty = FakeLLM()
        empty.reply = "  "
        let blank = make(llm: empty)
        blank.0.finished(conversation: "pi:s1", handle: "keyscribe blue", answer: long)
        await settled()
        let slow = FakeLLM()
        slow.holds = true
        let late = make(llm: slow, deadlineSeconds: 0.05)
        late.0.finished(conversation: "pi:s1", handle: "keyscribe blue", answer: long)
        defer { slow.release() }
        try #require(await waitFor { late.1.spoken.contains { $0.text.contains(SpokenResult.unavailableBody) } })
        slow.release()
        for speech in [broken.1, blank.1, late.1] {
            #expect(speech.spoken.map(\.text) == ["keyscribe blue: No summary of the long reply. Open the conversation for the result."])
        }
    }

    @Test func unavailableNoticesWaitingTogetherAreReadAsOneNamingEachConversation() async {
        let silencer = SpeechSilencer()
        let failing = FakeLLM()
        failing.fails = true
        let (output, speech, _) = make(llm: failing, silencer: silencer)
        var shown: [SpokenResultOutput.Speaking?] = []
        output.onSpeaking = { shown.append($0) }
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: long)
        await settled()
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Docs done.")
        output.finished(conversation: "pi:s3", handle: "web", answer: long)
        await settled()
        output.finished(conversation: "pi:s4", handle: "cli", answer: long)
        await settled()
        output.finished(conversation: "pi:s4", handle: "cli", answer: "Cli done.")
        await settled()
        silencer.recordingEnded()
        speech.start()
        #expect(shown == [SpokenResultOutput.Speaking(name: "api and web", text: "No summaries of the long replies. Open the conversations for the results.")])
        speech.finish()
        speech.finish()
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["api and web: No summaries of the long replies. Open the conversations for the results.", "docs: Docs done.", "cli: Cli done."])
    }

    @Test func aMergedNoticeShownAgainAsTextStillNamesNoOneConversation() async {
        let silencer = SpeechSilencer()
        let failing = FakeLLM()
        failing.fails = true
        let box = SettingsBox(SpokenResultSettings(enabled: true, connection: "omlx"))
        let (output, speech, _) = make(llm: failing, silencer: silencer, liveSettings: { box.value })
        var shown: [SpokenResultOutput.Speaking] = []
        output.onSpeaking = { if let line = $0 { shown.append(line) } }
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: long)
        output.finished(conversation: "pi:s3", handle: "web", answer: long)
        await settled()
        silencer.recordingEnded()
        speech.start()
        box.value.textOnly = true
        output.settingsChanged()
        #expect(shown.map(\.name) == ["api and web", "api and web"])
        #expect(shown.map(\.conversation) == [nil, nil])
    }

    @Test func mergedUnavailableNoticesAreReportedForEachTakeThatAskedAndNeverOnTheirOwn() async {
        let silencer = SpeechSilencer()
        let failing = FakeLLM()
        failing.fails = true
        let (output, speech, _) = make(llm: failing, silencer: silencer)
        let heard = listening(output)
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: long, origin: "r1")
        output.finished(conversation: "pi:s3", handle: "web", answer: long, origin: "r3")
        await settled()
        silencer.recordingEnded()
        speech.start()
        #expect(heard().map(\.origin) == ["r1", "r3"])
        #expect(Set(heard().map(\.text)) == ["api and web: No summaries of the long replies. Open the conversations for the results."])
    }

    @Test func resultsWaitWhileRecordingAndANewerOneForTheSameConversationReplacesTheOlder() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Docs done.")
        output.finished(conversation: "pi:s1", handle: "api", answer: "Second.")
        await settled()
        #expect(speech.spoken.isEmpty)
        #expect(output.queued.map(\.text) == ["docs: Docs done.", "api: Second."])
        silencer.recordingEnded()
        #expect(speech.spoken.map(\.text) == ["docs: Docs done."])
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["docs: Docs done.", "api: Second."])
        speech.finish()
        #expect(output.queued.isEmpty)
    }

    @Test func aTriggerPressStopsPlaybackAndTheInterruptedResultDoesNotResume() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        await settled()
        #expect(speech.isSpeaking)
        silencer.recordingStarted()
        #expect(speech.stops == 1)
        silencer.recordingEnded()
        #expect(speech.spoken.map(\.text) == ["api: First."])
    }

    @Test func turningItOffStopsPlaybackDropsWhatWaitsAndWhatIsBeingSummarized() async {
        let box = SettingsBox(SpokenResultSettings(enabled: true, connection: "omlx"))
        let llm = FakeLLM()
        let speech = FakeSpeech()
        let connection = connection
        let output = SpokenResultOutput(
            client: llm, permits: { _ in true }, speech: speech, silencer: SpeechSilencer(), settings: { box.value },
            connection: { $0 == connection.id ? connection : nil })
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Second.")
        output.finished(conversation: "pi:s3", handle: "web", answer: Array(repeating: "word", count: 60).joined(separator: " "))
        await settled()
        #expect(speech.isSpeaking)
        box.value = SpokenResultSettings()
        output.settingsChanged()
        #expect(speech.stops == 1)
        #expect(output.queued.isEmpty)
        await settled()
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["api: First."])
    }

    @Test func aRecordingStopsEveryRegisteredVoiceAndKeepsThePreviewQuietUntilItEnds() {
        let silencer = SpeechSilencer()
        let preview = FakeSpeech()
        let result = FakeSpeech()
        silencer.register(preview)
        silencer.register(result)
        silencer.speak("sample", voice: nil, with: preview)
        #expect(preview.spoken.count == 1)
        silencer.recordingStarted()
        #expect(preview.stops == 1 && result.stops == 2)
        silencer.speak("sample", voice: nil, with: preview)
        #expect(preview.spoken.count == 1)
        silencer.recordingEnded()
        silencer.speak("sample", voice: nil, with: preview)
        #expect(preview.spoken.count == 2)
    }

    @Test func aNewerReplyBeingSummarizedReplacesAnOlderResultStillWaiting() async {
        let silencer = SpeechSilencer()
        let llm = FakeLLM()
        llm.holds = true
        llm.reply = "The newer result."
        let (output, speech, _) = make(llm: llm, silencer: silencer)
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: "Old result.")
        output.finished(conversation: "pi:s1", handle: "api", answer: Array(repeating: "word", count: 60).joined(separator: " "))
        await settled()
        #expect(output.queued.isEmpty)
        silencer.recordingEnded()
        #expect(speech.spoken.isEmpty)
        llm.release()
        await settled()
        #expect(speech.spoken.map(\.text) == ["api: The newer result."])
    }

    @Test func aLongSummaryIsReadAsTheModelWroteItAfterOneRequest() async {
        let rambling = Array(repeating: "and then it changed another thing", count: 10).joined(separator: " ")
        let llm = FakeLLM()
        llm.reply = rambling
        let (output, speech, _) = make(llm: llm)
        let heard = listening(output)
        output.finished(conversation: "pi:s1", handle: "api", answer: long, origin: "r1")
        await settled()
        speech.start()
        #expect(llm.requests.count == 1)
        #expect(speech.spoken.map(\.text) == ["api: \(rambling)"])
        #expect(heard().map(\.returned) == [nil])
    }

    @Test func aRunawaySummaryIsReadShortenedAndHistoryKeepsWhatTheModelReturned() async {
        let runaway = "The suite passed. " + Array(repeating: "and then it changed another thing.", count: 40).joined(separator: " ")
        let llm = FakeLLM()
        llm.reply = runaway
        let (output, speech, _) = make(llm: llm)
        let heard = listening(output)
        output.finished(conversation: "pi:s1", handle: "api", answer: long, origin: "r1")
        await settled()
        speech.start()
        let held = SpokenResult.held(runaway)
        #expect(held.shortened)
        #expect(llm.requests.count == 1)
        #expect(speech.spoken.map(\.text) == ["api: \(held.text)"])
        #expect(heard().map(\.returned) == [runaway])
        #expect(heard().map(\.failure) == [nil])
    }

    @Test func aMissingSummaryTellsHistoryWhy() async throws {
        func failure(_ llm: FakeLLM, settings: SpokenResultSettings? = nil, deadline: Double = 30) async throws -> String? {
            let (output, speech, _) = settings.map { make(settings: $0, llm: llm) } ?? make(llm: llm, deadlineSeconds: deadline)
            let heard = listening(output)
            output.finished(conversation: "pi:s1", handle: "api", answer: long, origin: "r1")
            defer { llm.release() }
            try #require(await waitFor { speech.spoken.contains { $0.text == "api: \(SpokenResult.unavailableBody)" } })
            llm.release()
            speech.start()
            #expect(speech.spoken.map(\.text) == ["api: \(SpokenResult.unavailableBody)"])
            return heard().first?.failure
        }
        let failing = FakeLLM()
        failing.fails = true
        let empty = FakeLLM()
        empty.reply = "  "
        let slow = FakeLLM()
        slow.holds = true
        #expect(try await failure(failing) == URLError(.notConnectedToInternet).localizedDescription)
        #expect(try await failure(empty) == "The AI service returned no text.")
        #expect(try await failure(slow, deadline: 0.05) == "The summary took too long.")
        #expect(try await failure(FakeLLM(), settings: SpokenResultSettings(enabled: true, connection: "gone"))
            == "The AI service for summaries can\u{2019}t be used.")
        let leaking = FakeLLM()
        leaking.outcomes = [.failure(EchoingError())]
        #expect(try await failure(leaking) == "The AI service could not be reached.")
    }

    struct EchoingError: LocalizedError {
        var errorDescription: String? { "upstream echoed the request: password hunter2" }
    }

    @Test func mergedUnavailableNoticesKeepEachConversationsOwnReason() async {
        let silencer = SpeechSilencer()
        let llm = FakeLLM()
        llm.outcomes = [.failure(URLError(.timedOut)), .success("  ")]
        let (output, speech, _) = make(llm: llm, silencer: silencer)
        let heard = listening(output)
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: long, origin: "r1")
        await settled()
        output.finished(conversation: "pi:s3", handle: "docs", answer: long, origin: "r3")
        await settled()
        silencer.recordingEnded()
        speech.start()
        #expect(speech.spoken.count == 1)
        #expect(heard().map(\.origin) == ["r1", "r3"])
        #expect(heard().map(\.failure) == [URLError(.timedOut).localizedDescription, "The AI service returned no text."])
    }

    @Test func aWaitingSummaryStartsOnlyOnceTheDictationHUDHasGone() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        silencer.recordingStarted()
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        await settled()
        silencer.dictationHUD(visible: true)
        silencer.recordingEnded()
        #expect(speech.spoken.isEmpty)
        silencer.dictationHUD(visible: false)
        #expect(speech.spoken.map(\.text) == ["api: First."])
    }

    @Test func theDictationHUDAppearingSilencesTheSummaryAndTheRestWait() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        var shown: [String?] = []
        output.onSpeaking = { shown.append($0?.name) }
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        await settled()
        speech.start()
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Second.")
        await settled()
        silencer.dictationHUD(visible: true)
        #expect(!speech.isSpeaking)
        #expect(shown == ["api", nil])
        #expect(output.queued.map(\.text) == ["docs: Second."])
        silencer.dictationHUD(visible: false)
        #expect(speech.spoken.map(\.text) == ["api: First.", "docs: Second."])
    }

    @Test func aResultArrivingWhileTheDictationHUDShowsWaitsForIt() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        silencer.dictationHUD(visible: true)
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        await settled()
        #expect(speech.spoken.isEmpty)
        silencer.dictationHUD(visible: false)
        #expect(speech.spoken.count == 1)
    }

    @Test func theVoiceIsWarmedWhenSummariesTurnOnAndNotAgainWhileTheyStayOn() async {
        let box = SettingsBox(SpokenResultSettings(enabled: false, connection: "omlx"))
        var warmed = 0
        let connection = connection
        let output = SpokenResultOutput(
            client: FakeLLM(), permits: { _ in true }, speech: FakeSpeech(), silencer: SpeechSilencer(), settings: { box.value },
            connection: { $0 == connection.id ? connection : nil }, warm: { warmed += 1 })
        #expect(warmed == 0)
        box.value.enabled = true
        output.settingsChanged()
        output.settingsChanged()
        #expect(warmed == 1)
        box.value.enabled = false
        output.settingsChanged()
        box.value.enabled = true
        output.settingsChanged()
        #expect(warmed == 2)
    }

    @Test func summariesAlreadyOnAreWarmedAtStart() {
        var warmed = 0
        let connection = connection
        _ = SpokenResultOutput(
            client: FakeLLM(), permits: { _ in true }, speech: FakeSpeech(), silencer: SpeechSilencer(),
            settings: { SpokenResultSettings(enabled: true, connection: "omlx") }, connection: { $0 == connection.id ? connection : nil },
            warm: { warmed += 1 })
        #expect(warmed == 1)
    }

    final class VoiceBox {
        var tier: Eviction
        var idleSeconds: Double?
        var warmed = 0
        var released = 0
        init(_ tier: Eviction, idleSeconds: Double? = nil) {
            self.tier = tier
            self.idleSeconds = idleSeconds
        }
    }

    @MainActor final class Sleeper {
        private(set) var requested: [Duration] = []
        private var waiting: [CheckedContinuation<Void, Never>?] = []
        func wait(_ duration: Duration) async {
            requested.append(duration)
            await withCheckedContinuation { waiting.append($0) }
        }
        func end(_ index: Int) {
            waiting[index]?.resume()
            waiting[index] = nil
        }
        func endAll() {
            for index in waiting.indices { end(index) }
        }
    }

    private func residing(
        _ voice: VoiceBox, settings box: SettingsBox = SettingsBox(SpokenResultSettings(enabled: true, connection: "omlx")), sleeper: Sleeper = Sleeper()
    ) -> (SpokenResultOutput, FakeSpeech) {
        let speech = FakeSpeech()
        let connection = connection
        let output = SpokenResultOutput(
            client: FakeLLM(), permits: { _ in true }, speech: speech, silencer: SpeechSilencer(), settings: { box.value },
            connection: { $0 == connection.id ? connection : nil }, warm: { voice.warmed += 1 },
            release: { voice.released += 1 }, residency: { (voice.tier, voice.idleSeconds) }, wait: { await sleeper.wait($0) })
        return (output, speech)
    }

    @Test func underFrugalTheVoiceLoadsWhenAReplyStartsAndIsReleasedOnceItHasBeenSpoken() async {
        let voice = VoiceBox(.frugal)
        let (output, speech) = residing(voice)
        #expect(voice.warmed == 0)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        #expect(voice.warmed == 1)
        #expect(voice.released == 0)
        speech.finish()
        await settled()
        #expect(voice.released == 1)
    }

    @Test func underBalancedTheVoiceIsReleasedAfterTheIdleWindowAndNotWhileAnotherReplyPlays() async {
        let voice = VoiceBox(.balanced, idleSeconds: 30)
        let sleeper = Sleeper()
        let (output, speech) = residing(voice, sleeper: sleeper)
        #expect(voice.warmed == 0)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        speech.finish()
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Docs done.")
        await settled()
        sleeper.end(0)
        await settled()
        #expect(voice.released == 0)
        #expect(voice.warmed == 1)
        speech.finish()
        await settled()
        #expect(voice.released == 0)
        #expect(sleeper.requested == [.seconds(30), .seconds(30)])
        sleeper.end(1)
        await settled()
        #expect(voice.released == 1)
    }

    @Test func underBalancedAReplyInsideTheIdleWindowStartsTheWindowAgain() async {
        let voice = VoiceBox(.balanced, idleSeconds: 30)
        let sleeper = Sleeper()
        let (output, speech) = residing(voice, sleeper: sleeper)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        speech.finish()
        await settled()
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Docs done.")
        await settled()
        speech.finish()
        await settled()
        sleeper.end(0)
        await settled()
        #expect(voice.released == 0)
        sleeper.endAll()
        await settled()
        #expect(voice.released == 1)
    }

    @Test func aNewIdleTimeReplacesAWindowAlreadyRunning() async {
        let voice = VoiceBox(.balanced, idleSeconds: 30)
        let sleeper = Sleeper()
        let (output, speech) = residing(voice, sleeper: sleeper)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        speech.finish()
        await settled()
        output.settingsChanged()
        voice.idleSeconds = 60
        output.settingsChanged()
        await settled()
        #expect(sleeper.requested == [.seconds(30), .seconds(60)])
        sleeper.end(0)
        await settled()
        #expect(voice.released == 0)
        sleeper.endAll()
        await settled()
        #expect(voice.released == 1)
    }

    @Test func aReplyPlayedAfterAReleaseIsReleasedAgainWhenItEnds() async {
        let voice = VoiceBox(.frugal)
        let (output, speech) = residing(voice)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Docs done.")
        await settled()
        output.releaseVoice()
        #expect(voice.released == 1)
        speech.finish()
        await settled()
        #expect(speech.spoken.count == 2)
        speech.finish()
        await settled()
        #expect(voice.released == 2)
    }

    @Test func aVoiceUsedByAPreviewOrInstallFollowsTheTier() async {
        let frugal = VoiceBox(.frugal)
        let (first, _) = residing(frugal)
        first.voiceUsedElsewhere()
        #expect(frugal.released == 1)
        let fastest = VoiceBox(.fastest)
        let (second, _) = residing(fastest)
        second.voiceUsedElsewhere()
        #expect(fastest.released == 0)
        let balanced = VoiceBox(.balanced, idleSeconds: 30)
        let sleeper = Sleeper()
        let (third, _) = residing(balanced, sleeper: sleeper)
        third.voiceUsedElsewhere()
        await settled()
        #expect(sleeper.requested == [.seconds(30)])
        sleeper.endAll()
        await settled()
        #expect(balanced.released == 1)
    }

    @Test func aVoiceUsedElsewhereWhileAReplyPlaysIsReleasedOnlyWhenTheReplyEnds() async {
        let voice = VoiceBox(.frugal)
        let (output, speech) = residing(voice)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        output.voiceUsedElsewhere()
        #expect(voice.released == 0)
        speech.finish()
        await settled()
        #expect(voice.released == 1)
    }

    @Test func memoryPressureReleasesAVoiceLoadedSomewhereElse() {
        let voice = VoiceBox(.frugal)
        let (output, _) = residing(voice)
        output.releaseVoice()
        #expect(voice.released == 1)
    }

    @Test func underFastestTheVoiceLoadsAtStartAndStaysAfterAReply() async {
        let voice = VoiceBox(.fastest)
        let (output, speech) = residing(voice)
        #expect(voice.warmed == 1)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        speech.finish()
        await settled()
        #expect(voice.warmed == 1)
        #expect(voice.released == 0)
    }

    @Test func turningSpokenRepliesOffReleasesTheVoice() {
        let voice = VoiceBox(.fastest)
        let box = SettingsBox(SpokenResultSettings(enabled: true, connection: "omlx"))
        let (output, _) = residing(voice, settings: box)
        box.value.enabled = false
        output.settingsChanged()
        #expect(voice.released == 1)
    }

    @Test func memoryPressureReleasesTheVoiceAndTheNextReplyLoadsItAgain() async {
        let voice = VoiceBox(.fastest)
        let (output, _) = residing(voice)
        output.releaseVoice()
        #expect(voice.released == 1)
        output.finished(conversation: "pi:s1", handle: "api", answer: "Done.")
        await settled()
        #expect(voice.warmed == 2)
    }

    @Test func switchingToFastestLoadsTheVoiceAndSwitchingToFrugalReleasesItWhileNothingIsSpoken() {
        let voice = VoiceBox(.frugal)
        let (output, _) = residing(voice)
        voice.tier = .fastest
        output.settingsChanged()
        #expect(voice.warmed == 1)
        voice.tier = .frugal
        output.settingsChanged()
        #expect(voice.released == 1)
    }

    @Test func aPreviewReplacedWhileItsMacOSVoiceSpeaksKeepsWaitingResultsWaiting() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        let synth = NaturalSpeechTests.Synth()
        synth.fails = true
        let fallback = FakeSpeech()
        let preview = NaturalSpeech(
            ready: { true }, synthesize: { try await synth.run($0, $1) }, player: NaturalSpeechTests.FakePlayer(), fallback: fallback,
            fallbackLimit: { _ in .seconds(3600) }, synthesisLimit: { _ in .seconds(3600) })
        silencer.register(preview)
        preview.onFinished = { [weak preview] in if let preview { silencer.released(preview) } }
        silencer.speak("sample", voice: nil, with: preview)
        #expect(await BBHostTests.within(.seconds(60)) { fallback.isSpeaking })
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        await settled()
        #expect(speech.spoken.isEmpty)
        synth.fails = false
        synth.holds = true
        silencer.speak("sample", voice: nil, with: preview)
        #expect(await BBHostTests.within(.seconds(60)) { synth.calls.count == 2 })
        fallback.finish()
        await settled()
        #expect(speech.spoken.isEmpty)
        synth.release()
    }

    @Test func everyResultStartsWithTheConversationThatProducedIt() async {
        let (output, speech, _) = make()
        output.finished(conversation: "pi:s1", handle: "keyscribe blue", answer: "First.")
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Second.")
        await settled()
        #expect(speech.spoken.map(\.text) == ["keyscribe blue: First."])
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["keyscribe blue: First.", "docs: Second."])
    }

    @Test func aSummaryThatFailsIsNotLeftPending() async {
        let failing = FakeLLM()
        failing.fails = true
        let (output, _, _) = make(llm: failing)
        output.finished(conversation: "pi:s1", handle: "api", answer: long)
        await settled()
        #expect(output.pendingSummaries == 0)
    }

    @Test func theSpeakingTextIsExactlyWhatIsSpokenWithoutItsNamePrefix() async {
        let llm = FakeLLM()
        llm.reply = "It set the token to ⟦SN:REDACT:1⟧ and **went on**."
        let (output, speech, _) = make(llm: llm)
        var shown: [SpokenResultOutput.Speaking?] = []
        output.onSpeaking = { shown.append($0) }
        output.finished(conversation: "pi:s1", handle: "keyscribe blue", answer: long)
        await settled()
        speech.start()
        #expect(speech.spoken.map(\.text) == ["keyscribe blue: It set the token to a hidden value and went on."])
        #expect(shown == [SpokenResultOutput.Speaking(
            name: "keyscribe blue", text: "It set the token to a hidden value and went on.", conversation: "pi:s1")])
    }

    @Test func eachLineNamesTheOneConversationItCameFromOrNone() async {
        let (output, speech, _) = make(settings: SpokenResultSettings(enabled: true))
        var shown: [String?] = []
        output.onSpeaking = { if let line = $0 { shown.append(line.conversation) } }
        output.attention(conversation: "pi:s1", handle: "api", .approval)
        await settled()
        speech.start()
        speech.finish()
        #expect(output.answer(conversation: "pi:s2", handle: "docs", "docs is working.", whileTrue: { true }))
        speech.start()
        speech.finish()
        output.refused(conversation: "pi:s3", "Not sent to web: its prompt box already has text.")
        await settled()
        speech.start()
        speech.finish()
        #expect(output.answer(conversation: "", handle: "", "Nothing is working.", whileTrue: { true }))
        speech.start()
        speech.finish()
        output.finished(conversation: "pi:s4", handle: "cli", answer: "Cli done.")
        await settled()
        speech.start()
        speech.finish()
        #expect(output.repeatLast() == .repeating("cli"))
        speech.start()
        #expect(shown == ["pi:s1", "pi:s2", nil, nil, "pi:s4", "pi:s4"])
    }

    @Test func eachSummaryShowsItsOwnText() async {
        let (output, speech, _) = make()
        var shown: [String?] = []
        output.onSpeaking = { shown.append($0?.text) }
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Second.")
        await settled()
        speech.start()
        speech.finish()
        speech.start()
        #expect(shown == ["First.", nil, "Second."])
    }

    @Test func theSpeakingNameAppearsOnlyOnceAudioStartsAndClearsWhenItEnds() async {
        let (output, speech, _) = make()
        var shown: [String?] = []
        output.onSpeaking = { shown.append($0?.name) }
        output.finished(conversation: "pi:s1", handle: "keyscribe blue", answer: "First.")
        await settled()
        #expect(shown.isEmpty)
        speech.start()
        #expect(shown == ["keyscribe blue"])
        speech.finish()
        #expect(shown == ["keyscribe blue", nil])
    }

    @Test func stopEndsPlaybackDropsWhatWaitsAndWhatIsBeingSummarizedAndStaysOn() async {
        let llm = FakeLLM()
        llm.holds = true
        let (output, speech, _) = make(llm: llm)
        var shown: [String?] = []
        output.onSpeaking = { shown.append($0?.name) }
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        await settled()
        speech.start()
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Second.")
        output.finished(conversation: "pi:s3", handle: "web", answer: long)
        await settled()
        output.stop()
        #expect(!speech.isSpeaking)
        #expect(output.queued.isEmpty)
        #expect(output.pendingSummaries == 0)
        #expect(shown == ["api", nil])
        llm.release()
        await settled()
        #expect(speech.spoken.map(\.text) == ["api: First."])
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Later.")
        await settled()
        #expect(speech.spoken.map(\.text) == ["api: First.", "docs: Later."])
    }

    @Test func aPlaybackCallbackArrivingAfterStopStartsNothing() async {
        let (output, speech, _) = make()
        var shown: [String?] = []
        output.onSpeaking = { shown.append($0?.name) }
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Second.")
        await settled()
        output.stop()
        speech.start()
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["api: First."])
        #expect(shown.isEmpty)
    }

    @Test func turningItBackOnDoesNotReplayEarlierResults() async {
        let box = SettingsBox(SpokenResultSettings(enabled: true, connection: "omlx"))
        let speech = FakeSpeech()
        let connection = connection
        let output = SpokenResultOutput(
            client: FakeLLM(), permits: { _ in true }, speech: speech, silencer: SpeechSilencer(), settings: { box.value },
            connection: { $0 == connection.id ? connection : nil })
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Second.")
        await settled()
        box.value.enabled = false
        output.settingsChanged()
        box.value.enabled = true
        output.settingsChanged()
        speech.finish()
        #expect(speech.spoken.map(\.text) == ["api: First."])
        #expect(box.value.connection == "omlx")
    }

    @Test func aRecordingEndsTheSpeakingStateAndWhatWasBeingPreparedIsNotResumed() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        var shown: [String?] = []
        output.onSpeaking = { shown.append($0?.name) }
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        await settled()
        speech.start()
        silencer.recordingStarted()
        #expect(shown == ["api", nil])
        silencer.recordingEnded()
        #expect(speech.spoken.count == 1)
    }

    @Test func aPreviewInterruptsAResultAndTheRestWaitUntilThePreviewEnds() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        let preview = FakeSpeech()
        silencer.register(preview)
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        output.finished(conversation: "pi:s2", handle: "docs", answer: "Second.")
        await settled()
        silencer.speak("sample", voice: nil, with: preview)
        #expect(!speech.isSpeaking)
        #expect(preview.isSpeaking)
        #expect(speech.spoken.map(\.text) == ["api: First."])
        preview.finish()
        silencer.released(preview)
        #expect(speech.spoken.map(\.text) == ["api: First.", "docs: Second."])
    }

    @Test func aResultWaitsWhileAPreviewPlays() async {
        let silencer = SpeechSilencer()
        let (output, speech, _) = make(silencer: silencer)
        let preview = FakeSpeech()
        silencer.register(preview)
        silencer.speak("sample", voice: nil, with: preview)
        output.finished(conversation: "pi:s1", handle: "api", answer: "First.")
        await settled()
        #expect(speech.spoken.isEmpty)
        preview.finish()
        silencer.released(preview)
        #expect(speech.spoken.map(\.text) == ["api: First."])
    }
}

@MainActor
struct SpokenResultSettingsWiringTests {
    @Test func theChosenVoiceShowsTheRecommendedOneAndStoresItAsTheDefault() {
        let agents = AgentsSettingsModel(describeTerminal: { _ in nil }, agentsDir: FileManager.default.temporaryDirectory, connectors: [])
        #expect(agents.chosenVoice == SpokenVoices.recommended)
        agents.chosenVoice = "voice.one"
        #expect(agents.spokenResult.voice == "voice.one")
        agents.chosenVoice = SpokenVoices.recommended
        #expect(agents.spokenResult.voice == nil)
    }

    @Test func aChangeInTheSpokenResultSectionIsSavedAndALoadedValueIsNotSavedBack() {
        var saved: [SpokenResultSettings] = []
        let model = SettingsModel(settings: .defaults, onChange: { saved.append($0.agents.spokenResult) }, onReload: {}, onResetHUDPosition: {})
        let agents = AgentsSettingsModel(describeTerminal: { _ in nil }, agentsDir: FileManager.default.temporaryDirectory, connectors: [])
        agents.onSpokenResultChange = { model.setSpokenResult($0) }
        agents.load(spokenResult: SpokenResultSettings(enabled: true, connection: "omlx"))
        #expect(saved.isEmpty)
        agents.spokenResult.voice = "voice.one"
        agents.spokenResult.enabled = false
        #expect(saved == [
            SpokenResultSettings(enabled: true, connection: "omlx", voice: "voice.one"),
            SpokenResultSettings(enabled: false, connection: "omlx", voice: "voice.one"),
        ])
    }
}
