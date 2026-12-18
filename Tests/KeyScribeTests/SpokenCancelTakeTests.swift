import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct SpokenCancelTakeTests {
    private final class FixedEngine: SpeechEngine, @unchecked Sendable {
        let id = "fixed"
        let displayName = "Fixed"
        let supportsRecognitionBias = false
        let transcript: String
        init(_ transcript: String) { self.transcript = transcript }
        func loadIfNeeded() async throws {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String { transcript }
        func evict() async {}
    }

    private final class FakeAudio: AudioCapturing, @unchecked Sendable {
        private let url: URL
        init(url: URL) { self.url = url }
        func start(sampleRate: Int) async throws -> URL { url }
        func stop() -> URL? { url }
    }

    private final class HUDSpy: HUDPresenting {
        var states: [HUDState] = []
        func render(_ state: HUDState) { states.append(state) }
    }

    @MainActor private final class Inserts { var texts: [String] = [] }

    private func run(_ transcript: String, spokenEdits: Bool = true, others: [Mode] = []) async -> (
        inserts: [String], hud: [HUDState], history: [HistoryEntry], pasteLast: String?
    ) {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-spoken-cancel-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try? FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        var mode = Mode(id: "m", name: "M")
        mode.commands.liveEdits = spokenEdits
        try? ModeStore.write(mode, to: modesDir)
        for other in others { try? ModeStore.write(other, to: modesDir) }
        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        let history = HistoryStore(supportDir: supportDir)
        let hud = HUDSpy()
        let inserts = Inserts()
        let controller = DictationController(
            settings: settings, provider: try! SpeechEngineProvider(engines: [FixedEngine(transcript)], activeId: "fixed"),
            config: ConfigCache(supportDir: supportDir), history: history, hud: hud, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { _, _, _, text, _ in inserts.texts.append(text); return true },
            submitKey: { _ in },
            snapshot: { TargetSnapshot(bundleId: "test.bundle", pid: 4242, focusedWindowId: "cg:99", fieldSecurity: .normal) },
            micStatus: { .granted }, accessibilityGranted: { true })
        controller.setNextModeOverride(id: "m")
        controller.handleStart()
        await controller.captureBringUpTask?.value
        controller.handleCommit()
        await controller.dictationTask?.value
        await waitFor { !history.entries(limit: nil).isEmpty || !controller.isBusy }
        controller.waitForHistoryWrites()
        return (inserts.texts, hud.states, history.entries(limit: nil), controller.lastResult)
    }

    @Test(arguments: [("Draft the memo for Sam. Never mind.", true), ("Draft the memo for Sam. Cancel.", false)])
    func cancelAsTheLastSentenceInsertsNothingAndKeepsTheWords(transcript: String, spokenEdits: Bool) async {
        let result = await run(transcript, spokenEdits: spokenEdits)
        #expect(result.inserts.isEmpty)
        #expect(result.hud.contains(.advisory(message: "Cancelled. Nothing inserted.")))
        #expect(result.history.map(\.outcome) == [.cancelled])
        #expect(result.history.first?.heard == transcript)
        #expect(result.history.first?.facts?.isEmpty ?? true)
        #expect(result.pasteLast == transcript)
    }

    @Test func aCancelledTakeFollowsTheHistoryChoiceOfTheModeItsWordsSwitchedTo() async {
        var email = Mode(id: "email", name: "Email")
        email.triggerPhrases = ["as an email"]
        email.excludeFromHistory = true
        let transcript = "Tell Sam the revised amount as an email. Cancel."
        let result = await run(transcript, others: [email])
        #expect(result.inserts.isEmpty)
        #expect(result.hud.contains(.advisory(message: "Cancelled. Nothing inserted.")))
        #expect(result.history.isEmpty)
        #expect(result.pasteLast == transcript)
    }

    @Test func theSpokenEditsHelpListsOnlyWhatTheToggleControls() {
        let said = ModeEditorView.editingPhrasesHelp.parts.flatMap(\.phrases).map(\.said)
        #expect(said.contains("scratch that"))
        #expect(!said.contains { $0.hasSuffix("cancel") })
    }

    @Test func eachModeSaysWhatItDidNotDo() {
        var commands = Mode(id: "c", name: "C"); commands.output = .voiceCommand
        var agent = Mode(id: "a", name: "A"); agent.output = .agent
        var answers = Mode(id: "q", name: "Q"); answers.output = .speak
        #expect(DictationController.cancelledLine(for: commands) == "Cancelled. Nothing ran.")
        #expect(DictationController.cancelledLine(for: agent) == "Cancelled. Nothing sent.")
        #expect(DictationController.cancelledLine(for: answers) == "Cancelled. Nothing asked.")
        var edits = Mode(id: "e", name: "E"); edits.source = .selection; edits.output = .replaceSelection
        #expect(DictationController.cancelledLine(for: edits) == "Cancelled. Nothing changed.")
        #expect(DictationController.cancelledLine(for: Mode(id: "d", name: "D")) == "Cancelled. Nothing inserted.")
    }

    @Test(arguments: ["Cancel.", "If that fails, never mind."])
    func cancelAloneOrAfterACommaIsDictated(transcript: String) async {
        let result = await run(transcript)
        #expect(result.inserts == [transcript + " "])
    }
}
