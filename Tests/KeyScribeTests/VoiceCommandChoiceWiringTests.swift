import Foundation
import Synchronization
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct VoiceCommandChoiceWiringTests {
    private final class ScriptedEngine: SpeechEngine, @unchecked Sendable {
        let id = "fixed"
        let displayName = "Fixed"
        let supportsRecognitionBias = false
        private let lock = NSLock()
        private var _text = ""
        var text: String {
            get { lock.withLock { _text } }
            set { lock.withLock { _text = newValue } }
        }
        func loadIfNeeded() async throws {}
        var whileTranscribing: (@Sendable () async -> Void)?
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String {
            await whileTranscribing?()
            return text
        }
        func evict() async {}
    }

    private final class FakeAudio: AudioCapturing, @unchecked Sendable {
        private let url: URL
        init(url: URL) { self.url = url }
        func start(sampleRate: Int) async throws -> URL { url }
        func stop() -> URL? { url }
        func setCaptureLostHandler(_ handler: @escaping @Sendable () -> Void) {}
    }

    private struct StubPresence: SpeechPresenceDetecting {
        func read(samples: [Float]?, url: URL, sampleRate: Int) async -> SpeechPresenceReading {
            SpeechPresenceReading(presence: .speech, peak: 0.5, latencyMs: 1, modelUsed: true, speechStart: nil)
        }
    }

    private final class HUDSpy: HUDPresenting {
        private(set) var states: [HUDState] = []
        var last: HUDState? { states.last }
        var lastShown: HUDState? { states.last { $0 != .hidden } }
        func render(_ state: HUDState) { states.append(state) }
    }

    private final class Captured: @unchecked Sendable {
        var inserted: [String] = []
        var clipboardReads = 0
        var micDenied = false
    }

    final class ManualTimer: @unchecked Sendable {
        var now: Double = 100
        private var sleepers: [(until: Double, wake: CheckedContinuation<Void, Never>)] = []

        func sleep(_ seconds: Double) async {
            await withCheckedContinuation { sleepers.append((now + seconds, $0)) }
        }

        var pending: Int { sleepers.count }

        func advance(_ seconds: Double) {
            now += seconds
            let due = sleepers.filter { $0.until <= now }
            sleepers.removeAll { $0.until <= now }
            for sleeper in due { sleeper.wake.resume() }
        }
    }

    final class Gate: @unchecked Sendable {
        private var waiter: CheckedContinuation<Void, Never>?
        private(set) var entered = false
        func wait() async {
            entered = true
            await withCheckedContinuation { waiter = $0 }
        }
        func open() { waiter?.resume(); waiter = nil }
    }

    @MainActor private final class Harness {
        let engine = ScriptedEngine()
        let hud = HUDSpy()
        let system = VoiceCommandRunnerTests.FakeSystem()
        let runner: VoiceCommandRunner
        let controller: DictationController
        let history: HistoryStore
        let usage: ReplacementUsageStore
        let config: ConfigCache
        let captured = Captured()
        let timer = ManualTimer()
        let supportDir: URL
        let capture: ScriptedCapture

        init(
            places: [VoiceCommandPlace], scripts: [VoiceCommandScript] = [], historyEnabled: Bool = true,
            titleScopedMode: Bool = false, target: TargetSnapshot = TargetSnapshot(bundleId: "com.apple.TextEdit", pid: 1),
            replacements: [ReplacementsSet.Rule] = [], snapshot: (@Sendable () -> TargetSnapshot)? = nil,
            findsInApps: Bool = false
        ) throws {
            supportDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("keyscribe-vcchoice-\(UUID().uuidString)", isDirectory: true)
            let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
            try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
            var commands = Mode.voiceCommands
            commands.triggerKeys = [.init(key: "right_option")]
            commands.replacements.rules = replacements
            try ModeStore.write(commands, to: modesDir)
            var email = Mode(id: "email", name: "Email")
            email.triggerKeys = [.init(key: "right_command")]
            try ModeStore.write(email, to: modesDir)
            if titleScopedMode {
                var inbox = Mode(id: "inbox", name: "Inbox")
                inbox.constraints = [Mode.Constraint(windowTitle: "Inbox")]
                try ModeStore.write(inbox, to: modesDir)
            }
            try VoiceCommandStore.write(VoiceCommandConfig(places: places, scripts: scripts), to: supportDir)

            var settings = Settings.defaults
            settings.stt = .init(engine: "fixed", eviction: .frugal)
            settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
            settings.history = .init(enabled: historyEnabled, retentionDays: 7)
            settings.features.setEnabled(true, for: .voiceCommands)

            config = ConfigCache(supportDir: supportDir)
            config.voiceCommandsEnabled = true
            history = HistoryStore(supportDir: supportDir)
            usage = ReplacementUsageStore(supportDir: supportDir)
            system.running = [
                VoiceCommandCatalog.App(name: "Safari", bundleId: "com.apple.Safari"),
                VoiceCommandCatalog.App(name: "Ghostty", bundleId: "com.mitchellh.ghostty"),
            ]
            let timer = timer
            runner = VoiceCommandRunner(system: system, findsInApps: { findsInApps }, pause: { timer.advance($0) }, now: { timer.now })
            let provider = try SpeechEngineProvider(engines: [engine], activeId: "fixed")
            let captured = captured
            capture = ScriptedCapture(FakeAudio(url: supportDir.appendingPathComponent("capture.wav")))
            controller = DictationController(
                settings: settings, provider: provider, config: config,
                history: history, replacementUsage: usage, hud: hud, permits: { _ in true },
                audio: capture,
                presenceDetector: StubPresence(),
                insert: { _, _, _, text, _ in captured.inserted.append(text); return true },
                submitKey: { _ in },
                clipboard: { captured.clipboardReads += 1; return nil },
                pressSnapshot: { TargetSnapshot(bundleId: "com.apple.TextEdit", pid: 1) },
                snapshot: snapshot ?? { target },
                micStatus: { captured.micDenied ? .denied : .granted },
                accessibilityGranted: { true },
                voiceCommands: runner)
            controller.choiceExpirySleep = { await timer.sleep($0) }
            controller.runningAppNames = { ["Safari", "Ghostty"] }
        }

        func press(_ trigger: String = "right_option") async {
            controller.handleStart(triggerKey: trigger)
            await controller.captureBringUpTask?.value
            await controller.snapshotAdoptionTask?.value
        }

        func dictate(_ text: String, trigger: String = "right_option") async {
            engine.text = text
            await press(trigger)
            controller.handleCommit()
            await controller.dictationTask?.value
            controller.waitForHistoryWrites()
        }

        func waitForSleepers(_ count: Int) async {
            await waitFor { timer.pending >= count }
        }

        func settle(until done: () -> Bool) async {
            await waitFor {
                controller.waitForHistoryWrites()
                return done()
            }
        }

        func pause() async {
            await waitFor(within: .milliseconds(200)) { false }
            controller.waitForHistoryWrites()
        }

        var prompt: VoiceCommandChoicePrompt? { controller.pendingVoiceCommandChoice }

        deinit { try? FileManager.default.removeItem(at: supportDir) }
    }

    private let personal = VoiceCommandPlace(
        name: "Personal Mail", say: ["mail"], target: .url("https://mail.example.net/"), browser: "com.apple.Safari")
    private let work = VoiceCommandPlace(
        name: "Work Mail", say: ["mail"], target: .url("https://inbox.example.org/"), browser: "com.apple.Safari")

    private func waiting(_ state: HUDState?) -> VoiceCommandChoicePrompt? {
        if case .choice(let prompt, .waiting, _) = state { return prompt }
        return nil
    }

    @Test func anAmbiguousCommandShowsANumberedQuestionThatDoesNotTakeFocus() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(waiting(h.hud.last))
        #expect(prompt.title == "Which one?")
        #expect(prompt.rows.map(\.name) == ["Personal Mail", "Work Mail"])
        #expect(prompt.shortcut?.displayString == "Right-\u{2325}")
        #expect(prompt.hint(.waiting(note: nil))?.text.hasPrefix("Press Right-\u{2325} and say") == true)
        #expect(h.hud.last?.holdsKeyFocus == false)
        #expect(h.hud.last?.isWaitingForChoice == true)
        #expect(h.captured.inserted.isEmpty)
        #expect(h.captured.clipboardReads == 0)
        #expect(h.history.entries().map(\.outcome) == [.commandNeedsChoice])
    }

    @Test func answeringKeepsTheListVisibleWhileRecordingAndTranscribing() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        let shownBefore = h.hud.states.count
        await h.dictate("two")
        let answering = h.hud.states.dropFirst(shownBefore)
        #expect(!answering.contains(.hidden))
        #expect(answering.contains { if case .choice(prompt, .listening, _) = $0 { return true }; return false })
        #expect(answering.contains(.choice(prompt, status: .working())))
        #expect(answering.allSatisfy {
            if case .recording = $0 { return false }
            if case .transcribing = $0 { return false }
            return true
        })
        #expect(h.system.openedURLs.map(\.0) == ["https://inbox.example.org/"])
        #expect(h.hud.lastShown == .commandDone(summary: "Work Mail"))
        #expect(h.prompt == nil)
    }

    @Test func historyRecordsTheQuestionAndAnUnderstandableAnswer() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        await h.dictate("two")
        let entries = h.history.entries()
        #expect(entries.map(\.outcome) == [.command, .commandNeedsChoice])
        let answer = try #require(entries.first)
        let question = try #require(entries.last)
        #expect(answer.heard == "two")
        #expect(answer.result.hasPrefix("Selected Work Mail for \u{201C}open mail\u{201D}: "))
        #expect(question.result == "Asked to choose: 1. Personal Mail, 2. Work Mail")
    }

    @Test func anInvalidReplyKeepsTheListAndSaysHowToAnswer() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        await h.dictate("seven")
        let prompt = try #require(waiting(h.hud.last))
        #expect(h.hud.last == .choice(prompt, status: .waiting(
            note: "Choose 1\u{2013}2, say \u{201C}cancel\u{201D}, or give a new command.")))
        #expect(h.history.entries().first?.outcome == .commandNeedsChoice)
        await h.dictate("1")
        #expect(h.system.openedURLs.map(\.0) == ["https://mail.example.net/"])
    }

    @Test func silenceLeavesTheQuestionInPlace() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        await h.dictate("   ")
        #expect(waiting(h.hud.last) != nil)
        #expect(h.prompt != nil)
        await h.dictate("second")
        #expect(h.system.openedURLs.map(\.0) == ["https://inbox.example.org/"])
    }

    @Test func cancellingTheAnswerRecordingKeepsTheQuestion() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        await h.press()
        h.controller.cancel()
        #expect(waiting(h.hud.last) != nil)
        #expect(h.prompt != nil)
    }

    @Test func spokenCancelDismissesNeutrally() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        await h.dictate("cancel")
        #expect(h.hud.last == .hidden)
        #expect(h.prompt == nil)
        #expect(h.history.entries().first?.outcome == .commandCancelled)
        await h.dictate("two")
        #expect(h.system.openedURLs.isEmpty)
    }

    @Test func openingAClosedAppShowsWhatTheCommandIsDoing() async throws {
        let slackId = "com.tinyspeck.slackmacgap"
        let work = VoiceCommandPlace(name: "Work", target: .app(bundleId: slackId))
        let h = try Harness(places: [work], findsInApps: true)
        h.system.installed = [VoiceCommandCatalog.App(name: "Slack", bundleId: slackId)]
        h.system.sidebar = .unreadable(.notRunning)
        let general = VoiceCommandCatalog.SidebarItem(bundleId: slackId, pid: 4, name: "general", section: nil, path: [0])
        h.system.sidebarOnceOpened = .listing(SidebarListing(items: [general], isComplete: true))
        await h.dictate("open work general")
        let statuses = h.hud.states.compactMap { state -> String? in
            if case .transcribing(_, let status?, _) = state { return status }
            return nil
        }
        #expect(statuses == ["Opening Slack\u{2026}", "Looking in Slack\u{2026}"])
        #expect(h.system.openedSidebarItems == [general])
    }

    @Test func anotherShortcutCannotAnswerTheQuestion() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        await h.dictate("two", trigger: "right_command")
        #expect(h.system.openedURLs.isEmpty)
        #expect(h.captured.inserted.map { $0.trimmingCharacters(in: .whitespaces) } == ["two"])
        #expect(h.prompt == nil)
    }

    @Test func anotherShortcutDictatesAnythingButAnAnswerAndClosesTheQuestion() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        await h.dictate("see you tomorrow", trigger: "right_command")
        #expect(h.captured.inserted.map { $0.trimmingCharacters(in: .whitespaces) } == ["see you tomorrow"])
        #expect(h.system.openedURLs.isEmpty)
        #expect(h.prompt == nil)
        #expect(waiting(h.hud.last) == nil)
    }

    @Test func switchingToAnotherAppDismissesButTheOriginalAppDoesNot() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        h.controller.noteAppActivated(bundleId: "com.apple.TextEdit")
        #expect(h.prompt != nil)
        h.controller.noteAppActivated(bundleId: "com.apple.Notes")
        #expect(h.prompt == nil)
        #expect(h.hud.last == .hidden)
    }

    @Test func lockingTheScreenOrEditingVoiceCommandsDismisses() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        h.controller.handleScreenLocked()
        #expect(h.prompt == nil)

        await h.dictate("open mail")
        h.controller.voiceCommandConfigurationChanged()
        #expect(h.prompt != nil)
        try VoiceCommandStore.write(VoiceCommandConfig(places: [personal]), to: h.supportDir)
        h.config.invalidate()
        h.controller.voiceCommandConfigurationChanged()
        #expect(h.prompt == nil)
    }

    @Test func theIdleTimeoutHidesOnlyItsOwnQuestion() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        await h.waitForSleepers(1)
        h.timer.advance(29)
        await h.pause()
        #expect(h.prompt != nil)
        h.timer.advance(1)
        await h.settle { h.prompt == nil && h.hud.last == .hidden }
        #expect(h.prompt == nil)
        #expect(h.hud.last == .hidden)
        let hiddenCount = h.hud.states.count
        await h.dictate("two")
        #expect(h.system.openedURLs.isEmpty)
        #expect(!h.hud.states.dropFirst(hiddenCount).contains { $0.isWaitingForChoice })
    }

    @Test func aConfigProblemAnnouncedDuringAQuestionKeepsTheListAndShowsTheMessageAsItsNote() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        let issue = ConfigFileIssue.unreadable("modes/email.toml", error: .invalid("Expected a value"), recovery: .ignored)
        h.controller.newConfigProblems = { [issue] }
        h.controller.announceConfigProblems()
        #expect(h.hud.last == .choice(prompt, status: .waiting(note: issue.oneLine)))
        #expect(h.prompt == prompt)
    }

    @Test func aFailureWithARepairActionDuringAnAnswerKeepsTheListAndTheAction() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        h.captured.micDenied = true
        h.controller.handleStart(triggerKey: "right_option")
        let shown = h.hud.last
        #expect(shown == .choice(prompt, status: .waiting(note: "Microphone access is off", action: .openMicrophoneSettings)))
        #expect(shown?.errorAction == .openMicrophoneSettings)
        #expect(shown?.holdsKeyFocus == false)
        #expect(h.prompt == prompt)
    }

    @Test func aConfigAdvisoryDuringAQuestionIsANoteWithoutAnAction() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        let issue = ConfigFileIssue.unusedKeys("dictionary.toml", [UnknownConfigKey(path: "wrods", suggestion: nil)])
        h.controller.newConfigProblems = { [issue] }
        h.controller.announceConfigProblems()
        #expect(h.hud.last == .choice(prompt, status: .waiting(note: issue.oneLine)))
        #expect(h.hud.last?.errorAction == nil)
    }

    @Test func aStaleTimerCannotHideANewerQuestion() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        await h.waitForSleepers(1)
        h.timer.advance(20)
        await h.pause()
        await h.waitForSleepers(1)
        await h.dictate("seven")
        await h.waitForSleepers(2)
        h.timer.advance(20)
        await h.pause()
        #expect(h.prompt != nil)
        #expect(waiting(h.hud.last) != nil)
        h.timer.advance(10)
        await h.settle { h.prompt == nil }
        #expect(h.prompt == nil)
    }

    @Test func theListStaysWhileTheModeIsStillBeingWorkedOut() async throws {
        let h = try Harness(places: [personal, work], titleScopedMode: true)
        await h.dictate("open mail")
        let shownBefore = h.hud.states.count
        await h.dictate("two")
        let answering = h.hud.states.dropFirst(shownBefore)
        #expect(answering.contains { if case .choice(_, .listening, _) = $0 { return true }; return false })
        #expect(answering.allSatisfy {
            if case .recording = $0 { return false }
            if case .transcribing = $0 { return false }
            return $0 != .hidden
        })
        #expect(h.system.openedURLs.map(\.0) == ["https://inbox.example.org/"])
    }

    @Test func aChosenActionThatIsStillRunningUpdatesItsAnswerWhenItFinishes() async throws {
        let deploy = VoiceCommandScript(name: "Deploy", say: ["ship"], run: ["/bin/deploy", "{text}"])
        let notify = VoiceCommandScript(name: "Notify", say: ["ship"], run: ["/bin/notify", "{text}"])
        let h = try Harness(places: [], scripts: [deploy, notify])
        h.system.scriptResult = .stillRunning
        await h.dictate("run ship staging")
        #expect(h.prompt?.title == "Which action?")
        await h.dictate("two")
        let started = try #require(h.history.entries().first)
        #expect(started.outcome == .commandStarted)
        #expect(started.result.hasPrefix("Selected Notify for \u{201C}run ship staging\u{201D}: "))
        #expect(h.system.scriptRuns.map(\.arguments) == [["staging"]])
        h.system.finishLate?(.finished(status: 1, lastError: "boom"))
        await h.settle { h.history.entries().first?.outcome == .commandFailed }
        let finished = try #require(h.history.entries().first)
        #expect(finished.outcome == .commandFailed)
        #expect(finished.id == started.id)
        #expect(finished.result == started.result)
    }

    @Test func aClickedRowThatIsStillLookingUpTabsIsDroppedWhenANewDictationStarts() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        let gate = Gate()
        h.system.whileReadingTabs = { await gate.wait() }
        h.controller.chooseVoiceCommand(choice: prompt.id, candidate: prompt.rows[1].identity)
        await waitFor { gate.entered }
        #expect(gate.entered)
        h.engine.text = "hello"
        await h.press("right_command")
        gate.open()
        await h.pause()
        await h.settle { h.history.entries().contains { $0.outcome == .commandCancelled } }
        #expect(h.system.openedURLs.isEmpty)
        #expect(!h.hud.states.contains(.commandDone(summary: "Work Mail")))
        #expect(!h.history.entries().contains { $0.outcome == .commandNeedsChoice })
        #expect(h.history.entries().contains { $0.outcome == .commandCancelled })
        h.controller.cancel()
    }

    @Test func anAbandonedClickNeverHidesTheResultOfANewerDictation() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        let gate = Gate()
        h.system.whileReadingTabs = { await gate.wait() }
        h.controller.chooseVoiceCommand(choice: prompt.id, candidate: prompt.rows[1].identity)
        await waitFor { gate.entered }
        #expect(gate.entered)
        await h.dictate("hello", trigger: "right_command")
        let newer = try #require(h.hud.last)
        #expect(newer != .hidden)
        #expect(waiting(newer) == nil)
        gate.open()
        await h.pause()
        #expect(h.system.openedURLs.isEmpty)
        #expect(h.hud.last == newer)
    }

    enum ClickStop: CaseIterable, Sendable { case voiceCommandsTurnedOff, screenLocked, systemSleeping }

    @Test(arguments: ClickStop.allCases)
    func aClickedRowThatIsStillLookingUpTabsStopsWhenVoiceCommandsCanNoLongerRun(_ stop: ClickStop) async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        let gate = Gate()
        h.system.whileReadingTabs = { await gate.wait() }
        h.controller.chooseVoiceCommand(choice: prompt.id, candidate: prompt.rows[1].identity)
        await waitFor { gate.entered }
        #expect(gate.entered)
        switch stop {
        case .voiceCommandsTurnedOff:
            var settings = Settings.defaults
            settings.stt = .init(engine: "fixed", eviction: .frugal)
            h.controller.updateSettings(settings)
        case .screenLocked:
            h.controller.handleScreenLocked()
        case .systemSleeping:
            h.controller.handleSystemSleep()
        }
        gate.open()
        await h.pause()
        await h.settle { h.history.entries().map(\.outcome) == [.commandCancelled] }
        #expect(h.system.openedURLs.isEmpty)
        #expect(!h.hud.states.contains(.commandDone(summary: "Work Mail")))
        #expect(h.history.entries().map(\.outcome) == [.commandCancelled])
        #expect(waiting(h.hud.last) == nil)
    }

    @Test func aSpokenAnswerStillLookingUpTabsStopsWhenTheSystemSleeps() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        _ = try #require(h.prompt)
        let gate = Gate()
        h.system.whileReadingTabs = { await gate.wait() }
        h.engine.text = "two"
        await h.press()
        h.controller.handleCommit()
        await waitFor { gate.entered }
        #expect(gate.entered)
        h.controller.handleSystemSleep()
        gate.open()
        await h.controller.dictationTask?.value
        await h.pause()
        #expect(h.system.openedURLs.isEmpty)
        #expect(!h.hud.states.contains(.commandDone(summary: "Work Mail")))
    }

    @Test func aCommandStillTranscribingWhenTheSystemSleepsNeverRuns() async throws {
        let h = try Harness(places: [personal, work])
        let gate = Gate()
        h.engine.whileTranscribing = { await gate.wait() }
        h.engine.text = "open mail"
        await h.press()
        h.controller.handleCommit()
        await waitFor { gate.entered }
        #expect(gate.entered)
        h.controller.handleSystemSleep()
        gate.open()
        await h.controller.dictationTask?.value
        await h.pause()
        #expect(h.system.openedURLs.isEmpty)
        #expect(h.prompt == nil)
        #expect(!h.hud.states.contains { if case .choice = $0 { true } else { false } })

        h.engine.whileTranscribing = nil
        await h.dictate("open mail")
        #expect(h.prompt != nil)
    }

    @Test func aSpokenCommandRecordsTheReplacementsThatShapedIt() async throws {
        let h = try Harness(places: [personal], replacements: [.init(heard: "male", replace: "mail", regex: false)])
        await h.dictate("open male")
        #expect(h.system.openedURLs.map(\.0) == ["https://mail.example.net/"])
        h.usage.flush()
        #expect(h.usage.snapshot().rules["mode:\(Mode.voiceCommandsId)|l|male"]?.count == 1)
    }

    @Test func aCommandThatRanNothingOrAskedWhichOneDoesNotCountItsReplacements() async throws {
        let h = try Harness(
            places: [personal, work],
            replacements: [.init(heard: "male", replace: "mail", regex: false), .init(heard: "zork", replace: "nowhere", regex: false)])
        await h.dictate("open zork")
        await h.dictate("open male")
        #expect(h.prompt != nil)
        h.usage.flush()
        #expect(h.usage.snapshot().rules["mode:\(Mode.voiceCommandsId)|l|zork"] == nil)
        #expect(h.usage.snapshot().rules["mode:\(Mode.voiceCommandsId)|l|male"] == nil)
    }

    @Test func aChoiceThatCannotBeClaimedIsClosedInTheRunnerToo() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        _ = try #require(h.runner.claimChoice())
        await h.press()
        #expect(h.runner.pendingChoice == nil)
        #expect(h.prompt == nil)
        h.controller.cancel()
    }

    @Test func clickingARowRunsItAndCompletesTheQuestionInHistory() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        h.controller.chooseVoiceCommand(choice: prompt.id, candidate: prompt.rows[1].identity)
        await h.settle { h.hud.lastShown == .commandDone(summary: "Work Mail") && h.history.entries().first?.outcome == .command }
        #expect(h.system.openedURLs.map(\.0) == ["https://inbox.example.org/"])
        #expect(h.hud.lastShown == .commandDone(summary: "Work Mail"))
        let entries = h.history.entries()
        #expect(entries.count == 1)
        let entry = try #require(entries.first)
        #expect(entry.outcome == .command)
        #expect(entry.result.hasPrefix("Selected Work Mail for \u{201C}open mail\u{201D}: "))
        h.controller.chooseVoiceCommand(choice: prompt.id, candidate: prompt.rows[0].identity)
        await h.pause()
        #expect(h.system.openedURLs.count == 1)
    }

    @Test func clickingDuringAnAnswerRunsOnlyTheClickedRow() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        h.engine.text = "two"
        await h.press()
        h.controller.handleCommit()
        h.controller.chooseVoiceCommand(choice: prompt.id, candidate: prompt.rows[0].identity)
        await h.controller.dictationTask?.value
        await h.settle { h.hud.lastShown == .commandDone(summary: "Personal Mail") }
        #expect(h.system.openedURLs.map(\.0) == ["https://mail.example.net/"])
        #expect(h.hud.lastShown == .commandDone(summary: "Personal Mail"))
    }

    private let channel = VoiceCommandScript(name: "Channel", run: ["/bin/channel", "{text}"])

    private func offering(_ labels: String...) -> ScriptRun {
        .finished(status: 0, lastError: nil,
                  report: ScriptReport(options: labels.enumerated().map { .init(value: "C\($0.offset + 1)", label: $0.element) }))
    }

    @Test func aScriptsOptionsAreAnsweredByVoiceAndHandedBackToIt() async throws {
        let h = try Harness(places: [], scripts: [channel])
        h.system.scriptResult = offering("#general", "#random")
        await h.dictate("run channel gen")
        let prompt = try #require(waiting(h.hud.last))
        #expect(prompt.title == "Which one?")
        #expect(prompt.rows.map(\.name) == ["#general", "#random"])
        h.system.scriptResult = .finished(status: 0, lastError: nil,
                                          report: ScriptReport(message: .init(level: .done, text: "Opened #random")))
        await h.dictate("two")
        #expect(h.system.scriptChoices == [nil, "C2"])
        #expect(h.system.scriptRuns.map(\.arguments) == [["gen"], ["gen"]])
        #expect(h.hud.lastShown == .commandDone(summary: "Opened #random", detail: "Channel"))
        #expect(h.history.entries().first?.reported == "Opened #random")
    }

    @Test func aClickedOptionThatAsksAgainShowsTheNewQuestion() async throws {
        let h = try Harness(places: [], scripts: [channel])
        h.system.scriptResult = offering("#general", "#random")
        await h.dictate("run channel gen")
        let first = try #require(h.prompt)
        h.system.scriptResult = offering("#random-dev", "#random-ops")
        h.controller.chooseVoiceCommand(choice: first.id, candidate: first.rows[1].identity)
        await h.settle { waiting(h.hud.last).map { $0.id != first.id } == true }
        let second = try #require(waiting(h.hud.last))
        #expect(second.id != first.id)
        #expect(second.rows.map(\.name) == ["#random-dev", "#random-ops"])
        #expect(h.prompt?.id == second.id)
        let entries = h.history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.result.hasPrefix("Selected #random for \u{201C}run channel gen\u{201D}: Asked to choose: ") == true)
    }

    enum ClickFinish: CaseIterable { case normal, late, stopped }

    @Test(arguments: ClickFinish.allCases)
    func scriptedTakeDryRunRefusesBothPendingAndRunningClickedChoices(finish: ClickFinish) async throws {
        let h = try Harness(places: [], scripts: [channel])
        h.system.scriptResult = offering("#general", "#random")
        await h.dictate("run channel gen")
        let prompt = try #require(h.prompt)
        let entries = h.history.entries()
        try #require(entries.count == 1)
        let clip = h.supportDir.appendingPathComponent("preview.wav")
        try Data("RIFF".utf8).write(to: clip)
        let engines = ScriptedEngines()
        h.controller.engineForTake = engines.engine(for:)
        let runner = ScriptedTakeRunner(target: h.controller, capture: h.capture, engines: engines)
        let request = ScriptedTakeRequest(id: "dry", wav: clip.path, mode: "Email", caller: getpid(), issued: Date(), dryRun: true)
        let before = h.controller.takeStarts
        let pending = try #require(await runner.run(request))
        #expect(!pending.ok)
        #expect(pending.problem == "\(Branding.appName) is showing or running something. Try again when it is idle.")
        #expect(h.prompt == prompt)
        #expect(h.history.entries() == entries)
        #expect(h.controller.takeStarts == before)

        let gate = Gate()
        h.system.suspendScript = { await gate.wait() }
        let done = ScriptRun.finished(status: 0, lastError: nil, report: ScriptReport(message: .init(level: .done, text: "Opened #random")))
        h.system.scriptResult = finish == .late ? .stillRunning : done
        h.controller.chooseVoiceCommand(choice: prompt.id, candidate: prompt.rows[1].identity)
        try #require(await waitFor { gate.entered })
        defer { gate.open() }
        h.controller.hud.present(.hidden)
        #expect(h.hud.last == .hidden)
        #expect(h.prompt == nil)
        let running = try #require(await runner.run(request))
        #expect(!running.ok)
        #expect(running.problem == pending.problem)
        #expect(h.controller.takeStarts == before)
        h.controller.waitForHistoryWrites()
        #expect(h.history.entries() == entries)

        if finish == .stopped {
            h.controller.handleSystemSleep()
            let stopped = try #require(await runner.run(request))
            #expect(stopped.ok)
            #expect(h.controller.takeStarts == before + 1)
            gate.open()
            await h.settle { h.history.entries() != entries }
            return
        }

        gate.open()
        if finish == .late {
            await h.settle { h.history.entries().first?.outcome == .commandStarted }
            h.controller.clearPassiveHUD()
            let late = try #require(await runner.run(request))
            #expect(!late.ok)
            #expect(late.problem == pending.problem)
            #expect(h.controller.takeStarts == before)
            #expect(h.history.entries().first?.outcome == .commandStarted)
            h.system.finishLate?(done)
        }
        await h.settle { h.history.entries().first?.reported == "Opened #random" }
        #expect(h.history.entries().count == 1)
        #expect(h.history.entries().first?.id == entries.first?.id)
        #expect(h.history.entries().first?.outcome == .command)
        #expect(h.hud.last == .commandDone(summary: "Opened #random", detail: "Channel"))
        h.controller.clearPassiveHUD()
        #expect(h.controller.isQuiescentForScriptedDryRun)
        let accepted = try #require(await runner.run(request))
        #expect(accepted.ok)
    }

    enum ScriptStop: CaseIterable { case turnOff, lockScreen }

    private func stop(_ stop: ScriptStop, _ h: Harness) {
        switch stop {
        case .turnOff:
            var settings = h.controller.settings
            settings.features.setEnabled(false, for: .voiceCommands)
            h.controller.updateSettings(settings)
        case .lockScreen:
            h.controller.handleScreenLocked()
        }
    }

    @Test(arguments: ScriptStop.allCases)
    func optionsAreNotOfferedWhenVoiceCommandsStopWhileTheScriptRuns(_ how: ScriptStop) async throws {
        let h = try Harness(places: [], scripts: [channel])
        h.system.scriptResult = offering("#general", "#random")
        h.system.whileRunningScript = { [h] in stop(how, h) }
        await h.dictate("run channel gen")
        await h.settle { h.prompt == nil && h.runner.pendingChoice == nil && waiting(h.hud.last) == nil }
        #expect(h.prompt == nil)
        #expect(h.runner.pendingChoice == nil)
        #expect(waiting(h.hud.last) == nil)
    }

    @Test(arguments: ScriptStop.allCases)
    func aClickedRerunDoesNotAskAgainWhenVoiceCommandsStopWhileItRuns(_ how: ScriptStop) async throws {
        let h = try Harness(places: [], scripts: [channel])
        h.system.scriptResult = offering("#general", "#random")
        await h.dictate("run channel gen")
        let first = try #require(h.prompt)
        h.system.scriptResult = offering("#random-dev", "#random-ops")
        h.system.whileRunningScript = { [h] in stop(how, h) }
        h.controller.chooseVoiceCommand(choice: first.id, candidate: first.rows[1].identity)
        await h.settle { h.system.scriptChoices == [nil, "C2"] && h.prompt == nil && waiting(h.hud.last) == nil }
        #expect(h.system.scriptChoices == [nil, "C2"])
        #expect(h.prompt == nil)
        #expect(h.runner.pendingChoice == nil)
        #expect(waiting(h.hud.last) == nil)
    }

    enum Click: CaseIterable { case row, askAgainThenRow, cancel }

    @Test(arguments: Click.allCases)
    func aClickedChoiceReportsItsResultForTheTakeThatAsked(_ click: Click) async throws {
        let h = try Harness(places: [], scripts: [channel])
        let sink = UsageWiringTests.Collected()
        let usage = UsageChannel(sink: sink)
        h.controller.attach(usage: usage)
        h.system.scriptResult = offering("#general", "#random")
        await h.dictate("run channel gen")
        let first = try #require(h.prompt)
        let done = ScriptRun.finished(status: 0, lastError: nil, report: ScriptReport(message: .init(level: .done, text: "Opened #random")))
        let expected: [UsageCommandResult]
        switch click {
        case .row:
            h.system.scriptResult = done
            h.controller.chooseVoiceCommand(choice: first.id, candidate: first.rows[1].identity)
            expected = [.done]
        case .askAgainThenRow:
            h.system.scriptResult = offering("#random-dev", "#random-ops")
            h.controller.chooseVoiceCommand(choice: first.id, candidate: first.rows[1].identity)
            await h.settle { waiting(h.hud.last).map { $0.id != first.id } == true }
            let second = try #require(h.prompt)
            h.system.scriptResult = done
            h.controller.chooseVoiceCommand(choice: second.id, candidate: second.rows[0].identity)
            expected = [.needsChoice, .done]
        case .cancel:
            h.controller.cancelVoiceCommandChoice(choice: first.id)
            expected = [.cancelled]
        }
        await h.settle { sink.events.withLock { $0.count } >= 1 + expected.count }
        let events = await sink.drained(through: usage)
        let take = try #require(sink.takes.first)
        #expect(take.command == .needsChoice)
        #expect(events.dropFirst() == ArraySlice(expected.map { UsageEvent.commandResult(take: take.id, $0) }))
    }

    @Test func theCancelButtonDismissesAndMarksTheQuestion() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        h.controller.cancelVoiceCommandChoice(choice: prompt.id)
        await h.settle { h.prompt == nil && h.history.entries().map(\.outcome) == [.commandCancelled] }
        #expect(h.prompt == nil)
        #expect(h.hud.last == .hidden)
        #expect(h.history.entries().map(\.outcome) == [.commandCancelled])
    }

    @Test func historyOffStillAsksButWritesNothing() async throws {
        let h = try Harness(places: [personal, work], historyEnabled: false)
        await h.dictate("open mail")
        await h.dictate("two")
        #expect(h.history.entries().isEmpty)
        #expect(h.system.openedURLs.count == 1)
    }

    @Test func goBackReturnsToTheAppOfTheOriginalCommand() async throws {
        let h = try Harness(places: [personal, work])
        h.system.running.append(VoiceCommandCatalog.App(name: "TextEdit", bundleId: "com.apple.TextEdit"))
        await h.dictate("open mail")
        await h.dictate("two")
        #expect(h.runner.backTarget == VoiceCommandOrigin(bundleId: "com.apple.TextEdit", pid: 1))
    }

    private func help(_ state: HUDState?) -> SpokenHelp? {
        if case .help(let help) = state { return help }
        return nil
    }

    @Test(arguments: ["What can I say?", "please show commands"])
    func askingForHelpInDictationShowsItAndInsertsNothing(text: String) async throws {
        let h = try Harness(places: [])
        await h.dictate(text, trigger: "right_command")
        let shown = try #require(help(h.hud.last))
        #expect(shown.title == "Email")
        #expect(h.captured.inserted.isEmpty)
        #expect(h.history.entries().isEmpty)
        #expect(h.controller.help.showing)
        #expect(h.controller.lastResult == text)
        #expect(shown.footnote == SpokenHelp.keptWords)
    }

    @Test func askingForHelpInVoiceCommandsKeepsNoWordsToPaste() async throws {
        let h = try Harness(places: [])
        await h.dictate("show commands")
        #expect(h.controller.lastResult == nil)
        #expect(try #require(help(h.hud.last)).footnote == nil)
    }

    @Test func aLongerSentenceAboutHelpIsDictatedAsUsual() async throws {
        let h = try Harness(places: [])
        await h.dictate("I wonder what I can say about this", trigger: "right_command")
        #expect(h.captured.inserted.count == 1)
        #expect(!h.hud.states.contains { help($0) != nil })
    }

    @Test func askingForHelpInVoiceCommandsRunsNothing() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("show commands")
        let shown = try #require(help(h.hud.last))
        #expect(shown.title == Mode.voiceCommands.name)
        #expect(shown.groups.map(\.heading) == [SpokenHelp.Heading.commands, SpokenHelp.Heading.saved])
        #expect(shown.group(SpokenHelp.Heading.saved).map(\.said) == ["open personal mail", "open work mail"])
        #expect(shown.group(SpokenHelp.Heading.commands).prefix(2).map(\.said) == ["open Safari", "switch to Ghostty"])
        #expect(shown.group(SpokenHelp.Heading.commands).suffix(2).map(\.said) == ["go back", "cancel"])
        #expect(h.system.openedURLs.isEmpty && h.system.opened.isEmpty)
    }

    private func helpCommands(_ h: Harness, readsReplies: Bool) async throws -> [SpokenHelp.Row] {
        let output = SpokenResultOutput(
            client: HTTPLLMClient(), permits: { _ in true }, speech: SpokenResultOutputTests.FakeSpeech(), silencer: SpeechSilencer(),
            settings: { SpokenResultSettings(enabled: readsReplies) }, connection: { _ in nil })
        h.controller.spokenUpdates = output
        await h.dictate("what can I say")
        withExtendedLifetime(output) {}
        return try #require(help(h.hud.last)).group(SpokenHelp.Heading.commands)
    }

    @Test func voiceCommandHelpOffersRepeatWhileRepliesAreReadAloud() async throws {
        let commands = try await helpCommands(try Harness(places: []), readsReplies: true)
        #expect(commands.first { $0.said == "repeat that" }?.note == "There\u{2019}s nothing to repeat yet")
        #expect(commands.contains { $0.said == "that sounded wrong" })
    }

    @Test func voiceCommandHelpLeavesRepeatOutWhileRepliesAreNotReadAloud() async throws {
        let commands = try await helpCommands(try Harness(places: []), readsReplies: false)
        #expect(!commands.contains { $0.said == "repeat that" || $0.said == "that sounded wrong" })
    }

    private func findRow(tabBrowsers: Set<String>) async throws -> SpokenHelp.Row? {
        let h = try Harness(places: [], findsInApps: true)
        h.config.findsInAppsEnabled = true
        h.system.tabBrowserIds = tabBrowsers
        await h.dictate("what can I say")
        return try #require(help(h.hud.last)).rows.first { $0.said.hasSuffix("\u{2026}") }
    }

    @Test func theFindExampleUsesARunningAppTheCommandReadsTabsFrom() async throws {
        let row = try await findRow(tabBrowsers: ["com.mitchellh.ghostty"])
        #expect(row == .init(said: "open Ghostty \u{2026}", effect: "Finds the open tab or window in Ghostty that best matches what you say."))
    }

    @Test func aRunningAppTheCommandReadsNoTabsFromIsNotPromisedTabs() async throws {
        let row = try await findRow(tabBrowsers: [])
        #expect(row == .init(said: "open Safari \u{2026}", effect: "Finds a window or sidebar item you name in Safari."))
    }

    @Test func aLongHelpListStaysOpenLongerThanAShortOne() async throws {
        let places = (1...(HelpPresenter.rowsPerBase * 2)).map { VoiceCommandPlace(name: "Place \($0)", target: .url("https://example.com/\($0)")) }
        let h = try Harness(places: places)
        await h.dictate("what can I say")
        let shown = try #require(help(h.hud.last))
        #expect(shown.rows.count > HelpPresenter.rowsPerBase * 2)
        #expect(h.controller.help.duration == HelpPresenter.duration(base: h.controller.help.seconds, rows: shown.rows.count))
        #expect(h.controller.help.duration > h.controller.help.seconds)
    }

    @Test func closingOrTheNextRecordingEndsHelp() async throws {
        let h = try Harness(places: [])
        await h.dictate("what can I say", trigger: "right_command")
        h.controller.help.dismiss()
        #expect(h.hud.last == .hidden)
        #expect(!h.controller.help.showing)

        await h.dictate("what can I say", trigger: "right_command")
        #expect(h.controller.help.showing)
        h.engine.text = "hello"
        await h.press("right_command")
        #expect(!h.controller.help.showing)
        #expect(help(h.hud.last) == nil)
    }

    @Test func helpGivesWayToAnotherSurfaceAndLeavesNothingBehind() async throws {
        let h = try Harness(places: [])
        h.controller.help.seconds = 0.05
        await h.dictate("what can I say", trigger: "right_command")
        #expect(h.controller.canClearHUD)

        h.controller.clearPassiveHUD()
        #expect(h.hud.last == .hidden)
        #expect(!h.controller.help.showing)
        let drawn = h.hud.states.count
        try await Task.sleep(for: .milliseconds(150))
        #expect(h.hud.states.count == drawn)
    }

    @Test func aFinishedDictationsMessageGivesWayToAnotherSurface() async throws {
        let h = try Harness(places: [])
        await h.dictate("hello there", trigger: "right_command")
        #expect(h.hud.last != .hidden)
        #expect(h.controller.canClearHUD)

        h.controller.clearPassiveHUD()
        #expect(h.hud.last == .hidden)
    }

    @Test func aQuestionOrARecordingNeverGivesWay() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let question = try #require(h.hud.last)
        #expect(!h.controller.canClearHUD)
        h.controller.clearPassiveHUD()
        #expect(h.hud.last == question)

        let recording = try Harness(places: [])
        await recording.press("right_command")
        let shown = recording.hud.last
        #expect(!recording.controller.canClearHUD)
        recording.controller.clearPassiveHUD()
        #expect(recording.hud.last == shown)
        recording.controller.cancel()
    }

    @Test func helpClosesOnItsOwnUnlessThePointerIsOverIt() async throws {
        let h = try Harness(places: [])
        h.controller.help.seconds = 0.05
        await h.dictate("what can I say", trigger: "right_command")
        h.controller.help.hover(true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(help(h.hud.last) != nil)
        h.controller.help.hover(false)
        await waitFor { h.hud.last == .hidden }
        #expect(h.hud.last == .hidden)
    }

    @Test func anotherMessageOverHelpEndsItAndKeepsItsOwnTimer() async throws {
        let h = try Harness(places: [])
        h.controller.help.seconds = 0.05
        await h.dictate("what can I say", trigger: "right_command")
        #expect(h.controller.help.showing)
        h.controller.newConfigProblems = { [.unusedKeys("settings.toml", [])] }
        h.controller.announceConfigProblems()
        #expect(!h.controller.help.showing)
        try await Task.sleep(for: .milliseconds(200))
        guard case .advisory = h.hud.last else {
            Issue.record("help's timer hid the newer message, got \(String(describing: h.hud.last))"); return
        }
    }

    @Test func settingsReplacedDuringATakeIsSaidOnceTheTakesResultHasShown() async throws {
        let h = try Harness(places: [])
        h.engine.text = "hello there"
        await h.press()
        h.controller.announceSettingsReplaced()
        #expect(!h.hud.states.contains(.advisory(message: HUDState.settingsReplaced)))
        h.controller.handleCommit()
        await h.controller.dictationTask?.value
        #expect(h.hud.last != .advisory(message: HUDState.settingsReplaced))
        await waitFor { h.hud.last == .advisory(message: HUDState.settingsReplaced) }
        #expect(h.hud.last == .advisory(message: HUDState.settingsReplaced))
        #expect(h.hud.states.filter { $0 == .advisory(message: HUDState.settingsReplaced) }.count == 1)
    }

    @Test func settingsReplacedDuringATakeThatIsCancelledIsSaidOnceTheTakeEnds() async throws {
        let h = try Harness(places: [])
        await h.press()
        h.controller.announceSettingsReplaced()
        #expect(!h.hud.states.contains(.advisory(message: HUDState.settingsReplaced)))
        h.controller.cancel()
        await h.controller.dictationTask?.value
        await waitFor { h.hud.last == .advisory(message: HUDState.settingsReplaced) }
        #expect(h.hud.last == .advisory(message: HUDState.settingsReplaced))
        #expect(h.hud.states.filter { $0 == .advisory(message: HUDState.settingsReplaced) }.count == 1)
    }

    private static let notSaved = ConfigFileIssue.notSaved(SettingsStore.fileName, detail: "disk full")
    private static let notSavedShown = HUDState.error(message: notSaved.oneLine, action: nil)

    @MainActor private final class Problems {
        var current: [ConfigFileIssue] = []
        var tracker = ConfigProblemAnnouncement()
        func wire(_ controller: DictationController) { controller.newConfigProblems = { self.tracker.next(current: self.current) } }
    }

    private func settle(_ h: Harness, _ problems: Problems, _ current: [ConfigFileIssue]) {
        problems.current = current
        h.controller.announceConfigProblems()
    }

    private func waitForHUD(_ h: Harness, _ done: () -> Bool) async throws {
        await waitFor { done() }
    }

    @Test(arguments: [true, false])
    func aConfigProblemDuringATakeIsSaidOnceAfterTheTakesResultOnlyIfItStillStands(_ stillStands: Bool) async throws {
        let h = try Harness(places: [])
        h.controller.hideScale = 0.025
        let problems = Problems()
        problems.wire(h.controller)
        h.engine.text = "hello there"
        await h.press()
        settle(h, problems, [Self.notSaved])
        #expect(!h.hud.states.contains(Self.notSavedShown))
        if !stillStands { settle(h, problems, []) }
        h.controller.handleCommit()
        await h.controller.dictationTask?.value

        try await waitForHUD(h) { h.hud.last == (stillStands ? Self.notSavedShown : .hidden) }
        #expect(h.hud.states.filter { $0 == Self.notSavedShown }.count == (stillStands ? 1 : 0))
        if !stillStands { #expect(h.hud.last == .hidden) }
    }

    @Test func aConfigProblemDuringATakeThatEndsOnAQuestionBecomesTheQuestionsNote() async throws {
        let h = try Harness(places: [personal, work])
        let problems = Problems()
        problems.wire(h.controller)
        h.engine.text = "open mail"
        await h.press()
        settle(h, problems, [Self.notSaved])
        h.controller.handleCommit()
        await h.controller.dictationTask?.value

        let prompt = try #require(h.prompt)
        try await waitForHUD(h) { h.hud.last == .choice(prompt, status: .waiting(note: Self.notSaved.oneLine)) }
        #expect(h.hud.last == .choice(prompt, status: .waiting(note: Self.notSaved.oneLine)))
        #expect(h.prompt == prompt)
    }

    @Test func aConfigProblemDuringATakeThatEndsInHelpIsSaidOnceHelpCloses() async throws {
        let h = try Harness(places: [])
        h.controller.help.seconds = 0.05
        let problems = Problems()
        problems.wire(h.controller)
        h.engine.text = "what can I say"
        await h.press("right_command")
        settle(h, problems, [Self.notSaved])
        h.controller.handleCommit()
        await h.controller.dictationTask?.value
        #expect(h.hud.last?.spokenHelp != nil)

        try await waitForHUD(h) { h.hud.last == Self.notSavedShown }
        #expect(h.hud.states.filter { $0 == Self.notSavedShown }.count == 1)
    }

    @Test func aHeldProblemFixedAndBackBeforeTheResultHidesIsSaidOnce() async throws {
        let h = try Harness(places: [])
        h.controller.hideScale = 0.05
        let problems = Problems()
        problems.wire(h.controller)
        h.engine.text = "hello there"
        await h.press()
        settle(h, problems, [Self.notSaved])
        h.controller.handleCommit()
        await h.controller.dictationTask?.value
        settle(h, problems, [])
        settle(h, problems, [Self.notSaved])

        try await waitForHUD(h) { h.hud.states.contains(Self.notSavedShown) && h.hud.last == .hidden }
        try await Task.sleep(for: .milliseconds(300))
        #expect(h.hud.states.filter { $0 == Self.notSavedShown }.count == 1)
    }

    @Test func helpStaysWhileVoiceOverIsRunning() async throws {
        let h = try Harness(places: [])
        h.controller.help.seconds = 0.05
        h.controller.help.voiceOverRunning = { true }
        await h.dictate("what can I say", trigger: "right_command")
        try await Task.sleep(for: .milliseconds(150))
        #expect(help(h.hud.last) != nil)
    }

    @Test func askingForHelpAtAChoiceKeepsTheChoiceAndSaysHowToAnswer() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        await h.dictate("what can I say")
        #expect(h.prompt?.id == prompt.id)
        guard case .choice(_, .waiting(let note?, _, _), _) = h.hud.last else {
            Issue.record("expected the choice with a note, got \(String(describing: h.hud.last))"); return
        }
        #expect(note == VoiceCommandRunner.choiceHelp)
        #expect(h.system.openedURLs.isEmpty)
    }

    private static let notACommand = "Not a command. Say \u{201C}open\u{201D} "
        + "an app or place, \u{201C}switch to\u{201D} one that\u{2019}s already open, \u{201C}run\u{201D} a script or shortcut, "
        + "or \u{201C}go back\u{201D}."
    private static let retryNote = "Choose 1\u{2013}2, say \u{201C}cancel\u{201D}, or give a new command."
    nonisolated private static let secureTarget = TargetSnapshot(bundleId: "com.apple.TextEdit", pid: 1, isSecureField: true)
    nonisolated private static let movedTarget = TargetSnapshot(bundleId: "com.example.Other", pid: 2)

    @Test func aSoundAlikePrefixAsksWhichPlaceAndKeepsTheOriginalHeardText() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("Witch too mail")
        #expect(h.prompt != nil)
        let entry = try #require(h.history.entries().first)
        #expect(entry.heard == "Witch too mail")
        #expect(entry.transformed == "Witch too mail")
        #expect(entry.outcome == .commandNeedsChoice)
        await h.dictate("two")
        #expect(h.system.openedURLs.isEmpty)
        #expect(h.hud.last == .error(
            message: "No matching tab is open. Say \u{201C}open Work Mail\u{201D} to open the saved link.", action: nil))
    }

    @Test func anUnrecognizedCommandShowsAShortTitleAndWhatTheSpeechModelHeard() async throws {
        let h = try Harness(places: [personal, work], replacements: [.init(heard: "stitch", replace: "snitch", regex: false)])
        await h.dictate("stitch  to\nMail")
        #expect(h.hud.last == .error(message: "Command not recognized", action: nil,
                                     heard: HeardExcerpt(heard: "stitch to Mail")))
        #expect(h.captured.inserted.isEmpty)
        #expect(h.system.openedURLs.isEmpty)
        let entry = try #require(h.history.entries().first)
        #expect(entry.heard == "stitch  to\nMail")
        #expect(entry.transformed == "snitch  to\nMail")
        #expect(entry.failureReason == Self.notACommand)
        #expect(entry.outcome == .commandFailed)
    }

    @Test func aDestinationThatMatchesNothingAlsoShowsWhatTheSpeechModelHeard() async throws {
        let h = try Harness(places: [personal, work], replacements: [.init(heard: "banana", replace: "kiwi", regex: false)])
        await h.dictate("switch to  banana")
        #expect(h.hud.last == .error(
            message: "No matching app, place, or window found for \u{201C}kiwi\u{201D}.", action: nil,
            heard: HeardExcerpt(heard: "switch to banana")))
    }

    @Test func aScriptThatMatchesNothingAlsoShowsWhatTheSpeechModelHeard() async throws {
        let h = try Harness(places: [], scripts: [VoiceCommandScript(name: "Zorblex", run: ["/bin/echo"])])
        await h.dictate("run sorb legs")
        #expect(h.hud.last == .error(
            message: "No script or shortcut is called \u{201C}sorb legs\u{201D}.", action: nil,
            heard: HeardExcerpt(heard: "run sorb legs")))
    }

    @Test func aSecureTargetShowsOnlyTheTitle() async throws {
        let h = try Harness(places: [personal, work], target: Self.secureTarget)
        await h.dictate("stitch to Mail")
        #expect(h.hud.last == .error(message: "Command not recognized", action: nil))
        #expect(h.hud.last?.voiceOverAnnouncement == "Command not recognized")
    }

    @Test func aTargetThatMovesDuringTheFieldReadShowsTheExcerptAndKeepsHistory() async throws {
        let h = try Harness(places: [personal, work], target: Self.movedTarget)
        await h.dictate("stitch to Mail")
        #expect(h.hud.last == .error(message: "Command not recognized", action: nil,
                                     heard: HeardExcerpt(heard: "stitch to Mail")))
        #expect(!h.history.entries().isEmpty)
    }

    @Test func aPasswordFieldFocusedDuringRecordingHidesTheExcerptAndSkipsHistory() async throws {
        let reads = SnapshotCounter()
        let h = try Harness(places: [personal, work], snapshot: {
            TargetSnapshot(bundleId: "com.apple.TextEdit", pid: 1, isSecureField: reads.next() >= 1)
        })
        await h.dictate("stitch to Mail")
        #expect(h.hud.last == .error(message: "Command not recognized", action: nil))
        #expect(h.history.entries().isEmpty)
    }

    private final class SnapshotCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int { lock.withLock { defer { count += 1 }; return count } }
    }

    @Test func historyOffStillShowsTheExcerpt() async throws {
        let h = try Harness(places: [personal, work], historyEnabled: false)
        await h.dictate("stitch to Mail")
        #expect(h.hud.last == .error(message: "Command not recognized", action: nil,
                                     heard: HeardExcerpt(heard: "stitch to Mail")))
        #expect(h.history.entries().isEmpty)
    }

    @Test func anUnrecognizedAnswerReplacesTheNoteWithWhatWasHeardAndKeepsTheList() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        await h.dictate("tube")
        #expect(h.hud.last == .choice(prompt, status: .waiting(note: nil, heard: HeardExcerpt(heard: "tube"))))
        #expect(h.history.entries().first?.result == Self.retryNote)
        await h.dictate("seven")
        #expect(h.hud.last == .choice(prompt, status: .waiting(note: Self.retryNote)))
        await h.dictate("2")
        #expect(h.system.openedURLs.map(\.0) == ["https://inbox.example.org/"])
    }

    @Test func anEarlierExcerptIsNeverRestoredByALaterTake() async throws {
        let h = try Harness(places: [personal, work])
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        await h.dictate("tube")
        await h.press()
        #expect(h.hud.last.map { if case .choice(prompt, .listening, _) = $0 { true } else { false } } == true)
        h.controller.cancel()
        #expect(h.hud.last == .choice(prompt, status: .waiting(note: nil)))
        await h.dictate("tube")
        await h.dictate("   ")
        guard case .choice(prompt, .waiting(_, let heard, _), _)? = h.hud.last else { Issue.record("expected the list"); return }
        #expect(heard == nil)
        await h.dictate("tube")
        await h.dictate("cancel")
        #expect(h.hud.last == .hidden)
    }

    @Test func aSecureTargetKeepsTheOrdinaryRetryNote() async throws {
        let h = try Harness(places: [personal, work], target: Self.secureTarget)
        await h.dictate("open mail")
        let prompt = try #require(h.prompt)
        await h.dictate("tube")
        #expect(h.hud.last == .choice(prompt, status: .waiting(note: Self.retryNote)))
    }
}
