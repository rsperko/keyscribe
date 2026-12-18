import AppKit
import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

// Pipeline integration tests use the real controller and mock OS edges; the opt-in local model test
// uses the real HTTP client.
@MainActor
struct DictationPipelineWiringTests {
    private final class FixedEngine: SpeechEngine, @unchecked Sendable {
        let id: String
        let displayName = "Fixed"
        let supportsRecognitionBias: Bool
        private let text: String
        private let lock = NSLock()
        private var _lastBiasTerms: [String] = []
        private var _evictions = 0
        var evictions: Int { lock.withLock { _evictions } }
        var lastBiasTerms: [String] { lock.withLock { _lastBiasTerms } }
        init(text: String, supportsRecognitionBias: Bool = false, id: String = "fixed") {
            self.id = id
            self.text = text
            self.supportsRecognitionBias = supportsRecognitionBias
        }
        func loadIfNeeded() async throws {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String {
            lock.withLock { _lastBiasTerms = biasTerms }
            return text
        }
        func evict() async { lock.withLock { _evictions += 1 } }
    }

    private final class FakeAudio: AudioCapturing, @unchecked Sendable {
        private let url: URL
        init(url: URL) { self.url = url }
        func start(sampleRate: Int) async throws -> URL { url }
        func stop() -> URL? { url }
    }

    private actor EchoLLM: LLMClient {
        private(set) var lastUser = ""
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            lastUser = user
            guard let start = user.range(of: "<content>\n"),
                  let end = user.range(of: "\n</content>") else { return user }
            return String(user[start.upperBound..<end.lowerBound])
        }
    }

    private actor SpyLLM: LLMClient {
        private(set) var called = false
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            called = true
            return user
        }
    }

    private struct DropTokenLLM: LLMClient {
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            "completely rewritten with no tokens"
        }
    }

    private struct BoundaryTrimmingLLM: LLMClient {
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            "Hello."
        }
    }

    private final class HangingLLM: LLMClient, @unchecked Sendable {
        let started: Signal
        let release: Signal
        init(started: Signal, release: Signal) { self.started = started; self.release = release }
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            started.fire()
            await release.wait()
            return user
        }
    }

    private struct InstructionValueLLM: LLMClient {
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            guard let start = user.range(of: "<instructions>\n"),
                  let end = user.range(of: "\n</instructions>"),
                  let tokenRange = user.range(
                    of: #"⟦SN:REDACT:\d+⟧"#, options: .regularExpression, range: start.upperBound..<end.lowerBound)
            else { return "no token found" }
            return "Dear \(user[tokenRange]),"
        }
    }

    private actor CancellableLLM: LLMClient {
        private(set) var started = false
        private(set) var cancelled = false
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            started = true
            do { try await Task.sleep(for: .seconds(30)) } catch { cancelled = true; throw error }
            return "late reply"
        }
    }

    private actor InsertSpy {
        private(set) var method: Mode.Insertion?
        private(set) var paste: ClipboardPaste?
        private(set) var text: String?
        func record(_ m: Mode.Insertion, _ p: ClipboardPaste, _ t: String) { method = m; paste = p; text = t }
    }

    private actor SubmitSpy {
        private(set) var keys: [Mode.Submit] = []
        func record(_ s: Mode.Submit) { keys.append(s) }
    }

    private actor KeystrokeSpy {
        private(set) var value: ClipboardKeystroke?
        func set(_ k: ClipboardKeystroke) { value = k }
    }

    @MainActor
    private struct ReasoningReportingLLM: LLMClient {
        let outcome: ReasoningOutcome
        func complete(system: String, user: String, connection: Connection) async throws -> String { "Drafted." }
        func reasoningOutcome(for connection: Connection) async -> ReasoningOutcome? { outcome }
    }

    private struct ExhaustedLLM: LLMClient {
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            throw ProviderTransportError.limitBeforeAnswer(reasoningEvidence: true)
        }
    }

    private final class HUDSpy: HUDPresenting {
        private(set) var states: [HUDState] = []
        func render(_ state: HUDState) { states.append(state) }
        var offersLocalTranscript: Bool {
            if case .rewriting(_, _, _, _, true, _)? = states.last { return true }
            return false
        }
    }

    private static let readsBeforeSubmit = 3

    @MainActor private final class FocusSequence {
        private var calls = 0
        func next() -> TargetSnapshot {
            defer { calls += 1 }
            return TargetSnapshot(
                bundleId: calls < readsBeforeSubmit ? "test.bundle" : "other.bundle", fieldSecurity: .normal)
        }
    }

    @MainActor private final class WindowSwitchSequence {
        private var calls = 0
        func next() -> TargetSnapshot {
            defer { calls += 1 }
            return TargetSnapshot(
                bundleId: "test.bundle", focusedWindowId: calls < readsBeforeSubmit ? "w1" : "w2", fieldSecurity: .normal)
        }
    }

    @MainActor private final class SnapshotReads {
        private let sameUntil: Int
        private var calls = 0
        init(sameUntil: Int) { self.sameUntil = sameUntil }
        func next() -> TargetSnapshot {
            defer { calls += 1 }
            return TargetSnapshot(bundleId: calls < sameUntil ? "notes.bundle" : "chrome.bundle", fieldSecurity: .normal)
        }
    }

    @MainActor private final class ClipboardReads { var count = 0 }

    private struct Result {
        let lastResult: String?
        let clipboardReadCount: Int
        let outcome: HistoryEntry.Outcome?
        let insertedText: String?
        let insertionMethod: Mode.Insertion?
        let insertedPaste: ClipboardPaste?
        let submits: [Mode.Submit]
        let llm: any LLMClient
        let historyEntry: HistoryEntry?
        let lastHUD: HUDState?
        let recordedBiasTerms: [String]
        let usage: ReplacementUsage
    }

    private func run(
        transcript: String, mode: Mode, connection: Connection? = nil,
        llm: any LLMClient = DropTokenLLM(), permits: @escaping @Sendable (Connection) -> Bool = { _ in true },
        accessibility: Bool = true,
        captureSelection: @escaping (ClipboardKeystroke) async -> String? = { _ in nil },
        clipboard: String? = nil,
        recognitionBiasEnabled: Bool? = nil,
        engineSupportsRecognitionBias: Bool = false,
        updateSettingsAfterStart: ((inout Settings) -> Void)? = nil
    ) async -> Result {
        await run(transcript: transcript, modes: [mode], defaultModeId: mode.id,
                  connection: connection, llm: llm, permits: permits, accessibility: accessibility,
                  captureSelection: captureSelection, clipboard: clipboard,
                  recognitionBiasEnabled: recognitionBiasEnabled,
                  engineSupportsRecognitionBias: engineSupportsRecognitionBias,
                  updateSettingsAfterStart: updateSettingsAfterStart)
    }

    private func run(
        transcript: String, modes: [Mode], defaultModeId: String, connection: Connection? = nil,
        llm: any LLMClient = DropTokenLLM(), permits: @escaping @Sendable (Connection) -> Bool = { _ in true },
        accessibility: Bool = true,
        captureSelection: @escaping (ClipboardKeystroke) async -> String? = { _ in nil },
        clipboard: String? = nil,
        recognitionBiasEnabled: Bool? = nil,
        engineSupportsRecognitionBias: Bool = false,
        insertSucceeds: Bool = true,
        historyEnabled: Bool = true,
        snapshotProvider: (@MainActor () -> TargetSnapshot)? = nil,
        triggerKey: String? = nil,
        features: [Feature] = [],
        answers: SpokenAnswerOutput? = nil,
        updateSettingsAfterStart: ((inout Settings) -> Void)? = nil
    ) async -> Result {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-wiring-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try? FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }

        for mode in modes { try? ModeStore.write(mode, to: modesDir) }
        if let connection {
            try? ConnectionStore.write(ConnectionSet(connections: [connection]), to: supportDir)
        }

        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        if let recognitionBiasEnabled {
            settings.stt.recognitionBiasDisabledEngines = recognitionBiasEnabled ? [] : ["fixed"]
        }
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        settings.history.enabled = historyEnabled
        for feature in features { settings.features.setEnabled(true, for: feature) }

        let engine = FixedEngine(text: transcript, supportsRecognitionBias: engineSupportsRecognitionBias)
        let provider = try! SpeechEngineProvider(engines: [engine], activeId: "fixed")
        let history = HistoryStore(supportDir: supportDir)
        let usage = ReplacementUsageStore(supportDir: supportDir)
        let insertSpy = InsertSpy()
        let submitSpy = SubmitSpy()
        let hudSpy = HUDSpy()
        let clipboardReads = ClipboardReads()
        let config = ConfigCache(supportDir: supportDir)
        config.answersEnabled = features.contains(.askAboutSelection)
        let controller = DictationController(
            settings: settings, provider: provider, config: config,
            history: history, replacementUsage: usage, hud: hudSpy, permits: permits,
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { _, method, paste, text, _ in await insertSpy.record(method, paste, text); return insertSucceeds },
            submitKey: { await submitSpy.record($0) },
            captureSelection: captureSelection,
            clipboard: { clipboardReads.count += 1; return clipboard },
            snapshot: snapshotProvider ?? { TargetSnapshot(bundleId: "test.bundle", fieldSecurity: .normal) },
            micStatus: { .granted },
            accessibilityGranted: { accessibility },
            llmClient: llm)

        controller.answers = answers
        if triggerKey == nil { controller.setNextModeOverride(id: defaultModeId) }
        controller.handleStart(triggerKey: triggerKey)
        if let updateSettingsAfterStart {
            updateSettingsAfterStart(&settings)
            controller.updateSettings(settings)
        }
        await controller.captureBringUpTask?.value
        controller.handleCommit()
        await controller.dictationTask?.value
        controller.waitForHistoryWrites()
        let entry = historyEnabled ? history.entries().first : nil
        usage.flush()
        return Result(
            lastResult: controller.lastResult, clipboardReadCount: clipboardReads.count, outcome: entry?.outcome,
            insertedText: await insertSpy.text, insertionMethod: await insertSpy.method,
            insertedPaste: await insertSpy.paste,
            submits: await submitSpy.keys, llm: llm, historyEntry: entry,
            lastHUD: hudSpy.states.last { $0 != .hidden }, recordedBiasTerms: engine.lastBiasTerms, usage: usage.snapshot())
    }

    private func firstHistoryEntry(in history: HistoryStore) async -> HistoryEntry? {
        await waitFor { !history.entries().isEmpty }
        return history.entries().first
    }

    private func mode(
        id: String, liveEdits: Bool = false, privacy: Bool = false,
        replacements: [ReplacementsSet.Rule] = [], connectionId: String? = nil,
        insertion: Mode.Insertion = .paste, trailing: Mode.Trailing = .none, submit: Mode.Submit = .none,
        prompt: String = "Rewrite it.", triggerPhrases: [String] = [],
        context: Mode.ContextOptIn = .init(), source: Mode.Source = .dictation
    ) -> Mode {
        var m = Mode(id: id, name: id)
        m.source = source
        m.commands = .init(liveEdits: liveEdits, privacy: privacy)
        m.replacements = .init(includeGlobal: false, rules: replacements)
        m.insertion = insertion
        m.trailing = trailing
        m.submit = submit
        m.triggerPhrases = triggerPhrases
        if let connectionId { m.aiRewrite = .init(connection: connectionId, prompt: prompt, context: context) }
        return m
    }


    @Test func aHistoryEntryRecordsWhereAndHowTheTextWasDelivered() async {
        let out = await run(transcript: "hello", mode: mode(id: "code"))
        let entry = out.historyEntry
        #expect(entry?.targetApp == "test.bundle")
        #expect(entry?.deliveryAttempted == "paste")
        #expect(entry?.stageMillis?["transcribe"] != nil)
        #expect(entry?.stageMillis?["insert"] != nil)
        #expect(entry?.appVersion?.isEmpty == false)
        #expect(entry?.osVersion?.isEmpty == false)
    }

    @Test func aDivertedDictationRecordsWhyItWasCopied() async {
        let out = await run(transcript: "hello", mode: mode(id: "code"), accessibility: false)
        #expect(out.outcome == .copied)
        #expect(out.historyEntry?.deliveryAttempted == "clipboard (accessibilityDenied)")
    }

    @Test func switchingAppsMidDictationRecordsTheAppTheTextWasMeantFor() async {
        let reads = SnapshotReads(sameUntil: Self.readsBeforeSubmit - 1)
        let out = await run(transcript: "hello", modes: [mode(id: "code")], defaultModeId: "code",
                            snapshotProvider: { reads.next() })
        #expect(out.outcome == .copied)
        #expect(out.historyEntry?.targetApp == "notes.bundle")
        #expect(out.historyEntry?.deliveryAttempted == "clipboard (appChanged)")
    }

    @Test func aPressRecordsWhyTheOtherModesOnItsKeyLost() async {
        var slack = mode(id: "slack")
        slack.triggerKeys = [Mode.TriggerKey(key: "right_option")]
        var ide = mode(id: "ide")
        ide.triggerKeys = [Mode.TriggerKey(key: "right_option")]
        ide.constraints = [Mode.Constraint(bundleId: "test.bundle")]
        let out = await run(transcript: "hello", modes: [slack, ide], defaultModeId: "", triggerKey: "right_option")
        #expect(out.historyEntry?.modeName == "ide")
        let verdicts = Dictionary(
            uniqueKeysWithValues: (out.historyEntry?.shortcutCandidates ?? []).map { ($0.id, $0.verdict) })
        #expect(verdicts == ["slack": .lessSpecific, "ide": .chosen])
    }

    @Test func aOneShotPickRecordsNoKeyTrace() async {
        let out = await run(transcript: "hello", mode: mode(id: "code"))
        #expect(out.historyEntry?.shortcutCandidates == nil)
    }

    @Test func aDeliveredDictationCountsEachReplacementThatChangedItOnce() async {
        let m = mode(id: "code", replacements: [
            ReplacementsSet.Rule(heard: "cat", replace: "dog", regex: false),
            ReplacementsSet.Rule(heard: "unused", replace: "x", regex: false),
        ])
        let out = await run(transcript: "a cat and a cat", mode: m)
        #expect(out.lastResult == "a dog and a dog")
        #expect(out.usage.rules["mode:code|l|cat"]?.count == 1)
        #expect(out.usage.rules["mode:code|l|unused"] == nil)
    }

    @Test func replacementUseIsCountedWithHistoryOff() async {
        let m = mode(id: "code", replacements: [ReplacementsSet.Rule(heard: "cat", replace: "dog", regex: false)])
        let out = await run(transcript: "a cat", modes: [m], defaultModeId: m.id, historyEnabled: false)
        #expect(out.historyEntry == nil)
        #expect(out.usage.rules["mode:code|l|cat"]?.count == 1)
    }

    @Test func aWholeUtteranceReplacementCountsItsRule() async {
        let m = mode(id: "code", replacements: [ReplacementsSet.Rule(heard: "slash resume", replace: "/resume", regex: false)])
        let out = await run(transcript: "Slash resume.", mode: m)
        #expect(out.lastResult == "/resume")
        #expect(out.usage.rules["mode:code|l|slash resume"]?.count == 1)
    }

    @Test func aRuleThatChangedTextOnlyInsideWordsIsRecordedAsSuchAndIsNotAUse() async {
        let m = mode(id: "code", replacements: [ReplacementsSet.Rule(heard: "p[iy]e?", replace: "pi<CR>", regex: true)])
        let out = await run(transcript: "I copy the pieces", mode: m)
        let entry = out.usage.rules[#"mode:code|r|p[iy]e?"#]
        #expect(entry?.count == 0)
        #expect(entry?.health?.insideWord == 1)
        #expect(entry?.health?.returnOmitted == 1)
    }

    @Test func aMatchThatChangedNothingIsNotAUse() async {
        let m = mode(id: "code", replacements: [ReplacementsSet.Rule(heard: "(hello)", replace: "$1", regex: true)])
        let out = await run(transcript: "say hello there", mode: m)
        #expect(out.usage.rules[#"mode:code|r|(hello)"#] == nil)
    }

    @Test func aDictationThatFailedToLandCountsNothing() async {
        let m = mode(id: "code", replacements: [ReplacementsSet.Rule(heard: "cat", replace: "dog", regex: false)])
        let out = await run(transcript: "a cat", modes: [m], defaultModeId: m.id, insertSucceeds: false)
        #expect(out.outcome == .failed)
        #expect(out.usage.rules.isEmpty)
    }

    @Test func verbatimSurvivesTheTextStagesOnTheNoLLMPath() async {
        let m = mode(id: "code", liveEdits: true,
                     replacements: [ReplacementsSet.Rule(heard: "cat", replace: "dog", regex: false)])
        let out = await run(transcript: "a cat begin verbatim a cat end verbatim", mode: m)
        #expect(out.lastResult == "a dog a cat")
    }

    @Test func trimTrailingPunctuationDoesNotEatARestoredVerbatimSpan() async {
        var m = mode(id: "cmd", liveEdits: true)
        m.trimTrailingPunctuation = true
        let out = await run(transcript: "run begin verbatim ls -la. end verbatim", mode: m)
        #expect(out.lastResult == "run ls -la.")
    }

    @Test func trimTrailingPunctuationStillTrimsUnprotectedText() async {
        var m = mode(id: "cmd")
        m.trimTrailingPunctuation = true
        let out = await run(transcript: "list the files.", mode: m)
        #expect(out.lastResult == "list the files")
    }

    @Test func transformedRecordsLocalOutputEvenWhenLocalIsANoOp() async {
        let out = await run(transcript: "hello world", mode: mode(id: "plain"))
        #expect(out.lastResult == "hello world")
        #expect(out.historyEntry?.heard == "hello world")
        #expect(out.historyEntry?.transformed == "hello world")
    }

    @Test func theSpokenEditsThatRanAreShownOnCompletionAndKeptInHistory() async {
        let out = await run(transcript: "first insert new line second", mode: mode(id: "plain", liveEdits: true))
        #expect(out.lastResult == "first\nsecond")
        #expect(out.historyEntry?.facts == [HistoryEntry.Fact(label: "Spoken edits", value: "new line")])
        #expect(out.lastHUD?.secondaryText == "plain. Spoken edits: new line")
    }

    @Test func aDictationWithoutSpokenEditsRecordsNone() async {
        let out = await run(transcript: "scratch that lottery ticket", mode: mode(id: "plain", liveEdits: true))
        #expect(out.historyEntry?.facts == nil)
        #expect(out.lastHUD?.secondaryText == "plain")
    }

    @Test func transformedRecordsLocalOutputWhenLocalChangedIt() async {
        let m = mode(id: "code", replacements: [ReplacementsSet.Rule(heard: "cat", replace: "dog", regex: false)])
        let out = await run(transcript: "a cat", mode: m)
        #expect(out.lastResult == "a dog")
        #expect(out.historyEntry?.transformed == "a dog")
    }

    @Test func aConnectionTheBuildRefusesKeepsTheLocalTextWithoutCallingTheLLM() async {
        let m = mode(id: "polish", connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "hello world", mode: m, connection: conn, llm: SpyLLM(), permits: { _ in false })

        #expect(await (out.llm as! SpyLLM).called == false)
        #expect(out.outcome == .localFallback)
        #expect(out.lastResult == "hello world")
    }

    @Test func verbatimAndRedactionAreTokenizedBeforeTheLLMThenRestored() async {
        let m = mode(id: "polish", liveEdits: true, privacy: true, connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "begin verbatim Mr Smith end verbatim email alice@example.com",
            mode: m, connection: conn, llm: EchoLLM())

        #expect(out.lastResult == "Mr Smith email alice@example.com")
        #expect(out.outcome == .inserted)
        let sent = await (out.llm as! EchoLLM).lastUser
        #expect(sent.contains("⟦SN:VERB:1⟧"))
        #expect(sent.contains("⟦SN:REDACT:1⟧"))
        #expect(!sent.contains("Mr Smith"))
        #expect(!sent.contains("alice@example.com"))
    }

    @Test func pauseCommasAroundVerbatimAreCleanedEndToEnd() async {
        let m = mode(id: "polish", liveEdits: true, connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "make sure the begin verbatim, new line, end verbatim, change is in place",
            mode: m, connection: conn, llm: EchoLLM())

        #expect(out.lastResult == "make sure the new line change is in place")
        let sent = await (out.llm as! EchoLLM).lastUser
        #expect(sent.contains("⟦SN:VERB:1⟧"))
        #expect(!sent.contains("new line"))
    }

    @Test func clipboardContentsAreTokenizedBeforeTheLLMThenRestored() async {
        let m = mode(id: "polish", liveEdits: true, connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "the token is insert clipboard contents thanks",
            mode: m, connection: conn, llm: EchoLLM(), clipboard: "sk-secret-123")

        #expect(out.lastResult == "the token is sk-secret-123 thanks")
        #expect(out.outcome == .inserted)
        let sent = await (out.llm as! EchoLLM).lastUser
        #expect(sent.contains("⟦SN:CLIP:1⟧"))
        #expect(!sent.contains("sk-secret-123"))
        #expect(out.clipboardReadCount == 1)
    }

    @Test func clipboardNotReadWhenCommandAbsent() async {
        let out = await run(
            transcript: "just some ordinary dictated words",
            mode: mode(id: "plain", liveEdits: true), clipboard: "SECRET")
        #expect(out.clipboardReadCount == 0)
        #expect(out.lastResult == "just some ordinary dictated words")
    }

    @Test func clipboardNotReadWhenPhraseIsInsideVerbatim() async {
        let out = await run(
            transcript: "begin verbatim insert clipboard contents end verbatim",
            mode: mode(id: "plain", liveEdits: true), clipboard: "SECRET")
        #expect(out.clipboardReadCount == 0)
        #expect(out.lastResult == "insert clipboard contents")
    }

    @Test func whisperPeriodBeforePasteIsFoldedEndToEnd() async {
        let out = await run(
            transcript: "Read through the directory. insert clipboard contents. Decide whether this makes any sense.",
            mode: mode(id: "plain", liveEdits: true), clipboard: "agent_notes/foo/")
        #expect(out.lastResult == "Read through the directory agent_notes/foo/. Decide whether this makes any sense.")
    }

    @Test func twoClipboardCommandsSurviveTheGateInARewrite() async {
        let m = mode(id: "polish", liveEdits: true, connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "first insert clipboard contents then insert clipboard contents",
            mode: m, connection: conn, llm: EchoLLM(), clipboard: "PASTE")
        #expect(out.outcome == .inserted)
        #expect(out.lastResult == "first PASTE then PASTE")
    }

    @Test func scratchedVerbatimTokenIsNotRequiredByTheGate() async {
        let m = mode(id: "polish", liveEdits: true, connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "begin verbatim secret sauce end verbatim scratch that. final text",
            mode: m, connection: conn, llm: DropTokenLLM())
        #expect(out.outcome == .inserted)
        #expect(out.lastResult == "completely rewritten with no tokens")
    }

    @Test func scratchedClipboardTokenIsNotRequiredByTheGate() async {
        let m = mode(id: "polish", liveEdits: true, connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "the path is insert clipboard contents scratch that. use this instead",
            mode: m, connection: conn, llm: DropTokenLLM(), clipboard: "SECRET")
        #expect(out.outcome == .inserted)
        #expect(out.lastResult == "completely rewritten with no tokens")
        #expect(out.clipboardReadCount == 1)
        #expect(!(out.lastResult ?? "").contains("SECRET"))
    }

    @Test func liveEditsModeRepairsLLMTrimmedBoundaryNewlinesAndTabs() async {
        let m = mode(id: "polish", liveEdits: true, connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "\n\thello\n", mode: m, connection: conn, llm: BoundaryTrimmingLLM())
        #expect(out.lastResult == "\n\tHello.\n")
        #expect(out.insertedText == "\n\tHello.\n")
    }

    @Test func boundaryNewlinesRestoredRegardlessOfLiveEdits() async {
        let m = mode(id: "polish", liveEdits: false, connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "\n\thello\n", mode: m, connection: conn, llm: BoundaryTrimmingLLM())
        #expect(out.lastResult == "\n\tHello.\n")
        #expect(out.insertedText == "\n\tHello.\n")
    }

    @Test func clipboardContentsInsertLiterallyOnTheNoLLMPath() async {
        let m = mode(id: "plain", liveEdits: true)
        let out = await run(
            transcript: "paste it insert clipboard contents done", mode: m, clipboard: "https://ex.com/a?b=c")
        #expect(out.lastResult == "paste it https://ex.com/a?b=c done")
    }

    @Test func emptyClipboardLeavesThePhraseLiteral() async {
        let m = mode(id: "plain", liveEdits: true)
        let out = await run(transcript: "insert clipboard contents", mode: m, clipboard: nil)
        #expect(out.lastResult == "insert clipboard contents")
    }

    @Test func droppedTokensFallBackToRestoredLocalText() async {
        let m = mode(id: "polish", liveEdits: true, privacy: true, connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "begin verbatim Mr Smith end verbatim email alice@example.com",
            mode: m, connection: conn, llm: DropTokenLLM())

        #expect(out.lastResult == "Mr Smith email alice@example.com")
        #expect(out.outcome == .localFallback)
    }

    @Test func escapeHatchInsertReportsCloudInvolvementTruthfully() async {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-wiring-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try? FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }

        let m = mode(id: "polish", connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        try? ModeStore.write(m, to: modesDir)
        try? ConnectionStore.write(ConnectionSet(connections: [conn]), to: supportDir)

        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)

        let engine = FixedEngine(text: "draft the memo")
        let provider = try! SpeechEngineProvider(engines: [engine], activeId: "fixed")
        let history = HistoryStore(supportDir: supportDir)
        let insertSpy = InsertSpy()
        let started = Signal(), release = Signal()
        let controller = DictationController(
            settings: settings, provider: provider, config: ConfigCache(supportDir: supportDir),
            history: history, hud: HUDSpy(), permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { _, method, paste, text, _ in await insertSpy.record(method, paste, text); return true },
            snapshot: { TargetSnapshot(bundleId: "test.bundle", fieldSecurity: .normal) },
            micStatus: { .granted }, accessibilityGranted: { true },
            llmClient: HangingLLM(started: started, release: release))

        controller.setNextModeOverride(id: "polish")
        controller.handleStart()
        await controller.captureBringUpTask?.value
        controller.handleCommit()
        await started.wait()
        controller.insertLocalTranscriptNow()
        release.fire()
        await controller.dictationTask?.value

        let entry = await firstHistoryEntry(in: history)
        #expect(entry?.cloudInvolved == true)
        #expect(entry?.outcome == .localFallback)
        #expect(await insertSpy.text == "draft the memo")
    }

    private struct RewriteRig {
        let controller: DictationController
        let history: HistoryStore
        let inserts: InsertSpy
        let llm: CancellableLLM
        let hud: HUDSpy
        let supportDir: URL
    }

    private func rewriteRig(deadline: Double? = nil, escapeDelay: Duration? = nil) -> RewriteRig {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-wiring-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try? FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        try? ModeStore.write(mode(id: "polish", connectionId: "c"), to: modesDir)
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        try? ConnectionStore.write(ConnectionSet(connections: [conn]), to: supportDir)
        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        let provider = try! SpeechEngineProvider(engines: [FixedEngine(text: "draft the memo")], activeId: "fixed")
        let history = HistoryStore(supportDir: supportDir)
        let inserts = InsertSpy()
        let llm = CancellableLLM()
        let hud = HUDSpy()
        let controller = DictationController(
            settings: settings, provider: provider, config: ConfigCache(supportDir: supportDir),
            history: history, hud: hud, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { _, method, paste, text, _ in await inserts.record(method, paste, text); return true },
            snapshot: { TargetSnapshot(bundleId: "test.bundle", fieldSecurity: .normal) },
            micStatus: { .granted }, accessibilityGranted: { true },
            llmClient: llm)
        controller.rewriteDeadlineSecondsOverride = deadline
        controller.rewriteEscapeDelayOverride = escapeDelay
        return RewriteRig(controller: controller, history: history, inserts: inserts, llm: llm, hud: hud, supportDir: supportDir)
    }

    private func startRewrite(_ rig: RewriteRig) async {
        rig.controller.setNextModeOverride(id: "polish")
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await waitFor { await rig.llm.started }
        #expect(await rig.llm.started)
    }

    private func awaitCancelled(_ llm: CancellableLLM) async -> Bool {
        await waitFor { await llm.cancelled }
        return await llm.cancelled
    }

    @Test func insertWithoutRewritingCancelsTheRequestInFlight() async {
        let rig = rewriteRig()
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        await startRewrite(rig)
        rig.controller.insertLocalTranscriptNow()
        #expect(await awaitCancelled(rig.llm))
        _ = await firstHistoryEntry(in: rig.history)
        #expect(await rig.inserts.text == "draft the memo")
    }

    @Test func theTriggerInsertsWithoutRewritingOnceThatIsOffered() async {
        let rig = rewriteRig(escapeDelay: .zero)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        await startRewrite(rig)
        await waitFor { rig.hud.offersLocalTranscript }
        #expect(rig.hud.offersLocalTranscript)
        rig.controller.handleStart()
        #expect(await awaitCancelled(rig.llm))
        _ = await firstHistoryEntry(in: rig.history)
        #expect(await rig.inserts.text == "draft the memo")
    }

    @Test func aStartOnlyPressNeverSkipsTheRewrite() async {
        let rig = rewriteRig(escapeDelay: .zero)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        await startRewrite(rig)
        await waitFor { rig.hud.offersLocalTranscript }
        #expect(rig.hud.offersLocalTranscript)
        rig.controller.handleStart(triggerKey: "option+command+j", pressStyle: .startOnly)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!(await rig.llm.cancelled))
        #expect(await rig.inserts.text == nil)
        rig.controller.insertLocalTranscriptNow()
        #expect(await awaitCancelled(rig.llm))
    }

    @Test func aStopPressWhileIdleDoesNothing() async {
        let rig = rewriteRig()
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        rig.controller.handleCommit()
        #expect(!rig.controller.isBusy)
        #expect(rig.controller.lastRecord == nil)
        #expect(rig.hud.states.isEmpty)
    }

    @Test func aSkippedRewriteIsRecordedAsSkippedWithHowLongItRan() async {
        let rig = rewriteRig(escapeDelay: .milliseconds(200))
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        await startRewrite(rig)
        await waitFor { rig.hud.offersLocalTranscript }
        rig.controller.handleStart()
        #expect(await awaitCancelled(rig.llm))
        await rig.controller.dictationTask?.value
        let entry = await firstHistoryEntry(in: rig.history)
        #expect(entry?.outcome == .localFallback)
        #expect(entry?.fallbackReason == nil)
        let skipped = entry?.rewriteSkippedMs ?? 0
        #expect(skipped >= 200)
        #expect(entry?.stageMillis?["rewrite"] == skipped)
        guard case .rewriteSkipped(.inserted, _, let seconds)? = rig.hud.states.last else {
            Issue.record("expected the skipped state, got \(String(describing: rig.hud.states.last))"); return
        }
        #expect(Int((seconds * 1000).rounded()) == skipped)
    }

    @Test func aRewriteThatFailsOnItsOwnIsNotRecordedAsSkipped() async {
        let rig = rewriteRig(deadline: 0.05)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        await startRewrite(rig)
        await rig.controller.dictationTask?.value
        let entry = await firstHistoryEntry(in: rig.history)
        #expect(entry?.outcome == .localFallback)
        #expect(entry?.rewriteSkippedMs == nil)
        #expect(entry?.fallbackReason != nil)
    }

    @Test func theTriggerDuringARewriteDoesNothingBeforeInsertWithoutRewritingIsOffered() async {
        let rig = rewriteRig(escapeDelay: .seconds(3600))
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        await startRewrite(rig)
        rig.controller.handleStart()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!(await rig.llm.cancelled))
        #expect(await rig.inserts.text == nil)
        rig.controller.cancel()
        await rig.controller.dictationTask?.value
    }

    @Test func escapeDuringARewriteCancelsTheRequestAndInsertsNothing() async {
        let rig = rewriteRig()
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        await startRewrite(rig)
        rig.controller.cancel()
        #expect(await awaitCancelled(rig.llm))
        await rig.controller.dictationTask?.value
        #expect(await rig.inserts.text == nil)
    }

    @Test func aRewritePastTheDeadlineInsertsLocalAndRecordsTheLimit() async {
        let rig = rewriteRig(deadline: 0.2)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        rig.controller.setNextModeOverride(id: "polish")
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        let entry = await firstHistoryEntry(in: rig.history)
        #expect(entry?.outcome == .localFallback)
        #expect(entry?.fallbackReason == RewriteService.deadlineReason(seconds: 0.2))
        #expect(await rig.inserts.text == "draft the memo")
        #expect(await awaitCancelled(rig.llm))
    }

    @Test func aRewriteRecordsWhereReasoningLanded() async {
        let m = mode(id: "polish", connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .openaiCompatible, model: "kimi-k3", keyRef: "k",
                              baseUrl: "http://127.0.0.1:1/v1")
        let out = await run(
            transcript: "draft the memo", mode: m, connection: conn,
            llm: ReasoningReportingLLM(outcome: ReasoningOutcome(kind: .lowestAccepted, level: "low")))
        #expect(out.outcome == .inserted)
        #expect(out.historyEntry?.reasoning == "Low — the lowest this model accepts")
    }

    @Test func aRewriteThatRanOutOfRoomSaysWhyInTheHUD() async {
        let m = mode(id: "polish", connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(transcript: "draft the memo", mode: m, connection: conn, llm: ExhaustedLLM())
        let reason = ProviderTransportError.limitBeforeAnswer(reasoningEvidence: true).rewriteFailureReason
        #expect(out.outcome == .localFallback)
        #expect(out.historyEntry?.fallbackReason == reason)
        guard case .localFallback(.inserted, _, let shown, let connectionID)? = out.lastHUD else {
            Issue.record("expected the fallback HUD, got \(String(describing: out.lastHUD))")
            return
        }
        #expect(shown == reason)
        #expect(connectionID == "c")
        #expect(out.lastHUD?.secondaryText == "The model reached its output limit while reasoning.")
    }

    @Test func aReasoningSettingThatCouldNotBeAppliedIsAnnouncedOncePerLaunch() async {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-wiring-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try? FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        try? ModeStore.write(mode(id: "polish", connectionId: "c"), to: modesDir)
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        try? ConnectionStore.write(ConnectionSet(connections: [conn]), to: supportDir)
        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        let hud = HUDSpy()
        let outcome = ReasoningOutcome(kind: .uncontrolledReasoning)
        let controller = DictationController(
            settings: settings,
            provider: try! SpeechEngineProvider(engines: [FixedEngine(text: "draft the memo")], activeId: "fixed"),
            config: ConfigCache(supportDir: supportDir), history: HistoryStore(supportDir: supportDir),
            hud: hud, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { _, _, _, _, _ in true },
            snapshot: { TargetSnapshot(bundleId: "test.bundle", fieldSecurity: .normal) },
            micStatus: { .granted }, accessibilityGranted: { true },
            llmClient: ReasoningReportingLLM(outcome: outcome))
        let notice = outcome.titledNotice(service: "C", model: "m")
        func noticesShown() -> Int {
            hud.states.filter { if case .complete(.inserted, _, let shown?, _) = $0 { shown == notice } else { false } }.count
        }
        for _ in 0..<2 {
            controller.setNextModeOverride(id: "polish")
            controller.handleStart()
            await controller.captureBringUpTask?.value
            controller.handleCommit()
            await controller.dictationTask?.value
        }
        #expect(noticesShown() == 1)
        #expect(!hud.states.contains { if case .advisory = $0 { true } else { false } })
    }

    @Test func rewritesWaitAsLongAsTheDeadlineButConnectionTestsStayShort() {
        let rewriteTimeouts = HTTPLLMClient().session.configuration
        #expect(rewriteTimeouts.timeoutIntervalForRequest >= RewriteService.defaultDeadlineSeconds)
        #expect(rewriteTimeouts.timeoutIntervalForResource >= RewriteService.defaultDeadlineSeconds)
        let tester = ConnectionTester().client as? HTTPLLMClient
        #expect(tester?.session.configuration.timeoutIntervalForResource ?? .infinity <= 60)
    }

    @Test func dictionaryRecoveryCorrectsTranscriptWhenDictionaryHasTerms() async {
        var m = mode(id: "plain")
        m.dictionary = .init(includeGlobal: false, words: ["ChargeBee"])
        let out = await run(transcript: "charge bee", mode: m)
        #expect(out.lastResult == "ChargeBee")
    }

    @Test func dictionaryRecoverySkippedWhenDictionaryEmpty() async {
        let m = mode(id: "plain")
        let out = await run(transcript: "charge bee", mode: m)
        #expect(out.lastResult == "charge bee")
    }

    @Test func recognitionBiasReachesBiasCapableEngineByDefault() async {
        var m = mode(id: "plain")
        m.dictionary = .init(includeGlobal: false, words: ["ChargeBee"])
        let out = await run(
            transcript: "hello", mode: m,
            engineSupportsRecognitionBias: true)
        #expect(out.recordedBiasTerms == ["ChargeBee"])
    }

    @Test func disablingRecognitionBiasSuppressesBiasTermsForBiasCapableEngine() async {
        var m = mode(id: "plain")
        m.dictionary = .init(includeGlobal: false, words: ["ChargeBee"])
        let out = await run(
            transcript: "hello", mode: m,
            recognitionBiasEnabled: false,
            engineSupportsRecognitionBias: true)
        #expect(out.recordedBiasTerms.isEmpty)
    }

    @Test func biaslessEngineNeverReceivesBiasTerms() async {
        var m = mode(id: "plain")
        m.dictionary = .init(includeGlobal: false, words: ["ChargeBee"])
        let out = await run(
            transcript: "hello", mode: m,
            engineSupportsRecognitionBias: false)
        #expect(out.recordedBiasTerms.isEmpty)
    }

    @Test func dictionaryRecoveryAlsoRunsForBiasCapableEngine() async {
        var m = mode(id: "plain")
        m.dictionary = .init(includeGlobal: false, words: ["ChargeBee"])
        let out = await run(
            transcript: "charge bee", mode: m,
            engineSupportsRecognitionBias: true)
        #expect(out.lastResult == "ChargeBee")
    }

    @Test func privacyModeForcesAllContextOffEvenWhenTheModeRequestsIt() async {
        let m = mode(id: "secure", privacy: true, connectionId: "c",
                     context: .init(app: true, precedingText: true))
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(transcript: "draft the memo", mode: m, connection: conn, llm: EchoLLM())

        let sent = await (out.llm as! EchoLLM).lastUser
        #expect(!sent.contains("<context>"))
        #expect(!sent.contains("test.bundle"))
        #expect(out.historyEntry?.contextCategories == [])
        #expect(out.historyEntry?.redaction == true)
    }

    @Test func historyPromptStoresTokensNotTheOriginalRedactedSpan() async {
        let m = mode(id: "secure", privacy: true, connectionId: "c")
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(transcript: "email alice@example.com", mode: m, connection: conn, llm: EchoLLM())

        #expect(out.lastResult == "email alice@example.com")
        #expect(out.historyEntry?.redaction == true)
        let prompt = out.historyEntry?.prompt ?? ""
        #expect(prompt.contains("⟦SN:REDACT:1⟧"))
        #expect(!prompt.contains("alice@example.com"))
    }

    @Test func phaseBTriggerPhraseRoutesToThatModeAndStripsThePhrase() async {
        let plain = mode(id: "plain")
        let coder = mode(id: "coder",
                         replacements: [ReplacementsSet.Rule(heard: "function", replace: "func", regex: false)],
                         triggerPhrases: ["in code mode"])
        let out = await run(transcript: "define a function in code mode",
                            modes: [plain, coder], defaultModeId: plain.id)
        #expect(out.lastResult == "define a func")
    }

    @Test func phaseBRouteToCloudModeIsLocalOnlyInASecureField() async {
        let plain = mode(id: "plain")
        let pig = mode(id: "pig", connectionId: "c", triggerPhrases: ["as pig latin"])
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let spy = SpyLLM()
        let out = await run(
            transcript: "my password is hunter2 as pig latin",
            modes: [plain, pig], defaultModeId: plain.id, connection: conn, llm: spy,
            snapshotProvider: { TargetSnapshot(bundleId: "test.bundle", fieldSecurity: .secure) })
        #expect(await spy.called == false)
        #expect(out.lastResult == "my password is hunter2")
    }


    @Test func selectionRewriteFailureAbortsWithoutTouchingTheSelection() async {
        let m = mode(id: "edit", privacy: true, connectionId: "c", source: .selection)
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "make it formal", mode: m, connection: conn, llm: DropTokenLLM(),
            captureSelection: { _ in "reach me at bob@example.com" })

        #expect(out.insertedText == nil)
        #expect(out.lastResult == nil)
        #expect(out.historyEntry == nil)
        #expect(out.lastHUD == .error(message: "Rewrite failed — selection unchanged", action: nil))
    }

    private actor AnswerLLM: LLMClient {
        private(set) var systems: [String] = []
        private(set) var users: [String] = []
        let reply: String
        let error: (any Error)?
        init(reply: String = "Reply by Friday.", error: (any Error)? = nil) {
            self.reply = reply
            self.error = error
        }
        func complete(system: String, user: String, connection: Connection) async throws -> String {
            systems.append(system)
            users.append(user)
            if let error { throw error }
            return reply
        }
    }

    private func askMode() -> Mode {
        var m = mode(id: "ask", privacy: true, connectionId: "c", prompt: "Answer it.", source: .selection)
        m.output = .speak
        return m
    }

    @Test func anAnswerIsSpokenAndRecordedWithoutTouchingTheTarget() async throws {
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let llm = AnswerLLM(reply: "Write to ⟦SN:REDACT:1⟧ by Friday.")
        let speech = SpokenResultOutputTests.FakeSpeech()
        let answers = SpokenAnswerOutput(speech: speech, silencer: SpeechSilencer(), voice: { nil })
        let out = await run(
            transcript: "what do I need to do", modes: [askMode()], defaultModeId: "ask", connection: conn, llm: llm,
            captureSelection: { _ in "Please email bob@example.com the report by Friday." },
            features: [.askAboutSelection], answers: answers)

        #expect(speech.spoken.map(\.text) == ["Write to bob@example.com by Friday."])
        #expect(out.insertedText == nil)
        #expect(out.outcome == .answered)
        #expect(out.historyEntry?.result == "Write to bob@example.com by Friday.")
        #expect(out.historyEntry?.stageMillis?["selection"] != nil)
        let user = try #require(await llm.users.first)
        #expect(!user.contains("bob@example.com"))
        #expect(await llm.systems.first?.contains("read aloud") == true)
    }

    @Test func whatCanISayAboutASelectionIsAskedAsAQuestion() async throws {
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let llm = AnswerLLM(reply: "Thank them and confirm Friday.")
        let speech = SpokenResultOutputTests.FakeSpeech()
        let answers = SpokenAnswerOutput(speech: speech, silencer: SpeechSilencer(), voice: { nil })
        let out = await run(
            transcript: "What can I say?", modes: [askMode()], defaultModeId: "ask", connection: conn, llm: llm,
            captureSelection: { _ in "Can you make Friday?" }, features: [.askAboutSelection], answers: answers)

        #expect(speech.spoken.map(\.text) == ["Thank them and confirm Friday."])
        #expect(out.outcome == .answered)
        #expect(await llm.users.first?.contains("What can I say?") == true)
    }

    @Test func showCommandsInAModeThatAnswersShowsItsHelp() async {
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let llm = AnswerLLM()
        let answers = SpokenAnswerOutput(speech: SpokenResultOutputTests.FakeSpeech(), silencer: SpeechSilencer(), voice: { nil })
        let out = await run(
            transcript: "show commands", modes: [askMode()], defaultModeId: "ask", connection: conn, llm: llm,
            captureSelection: { _ in "Can you make Friday?" }, features: [.askAboutSelection], answers: answers)

        guard case .help = out.lastHUD else { Issue.record("expected help, got \(String(describing: out.lastHUD))"); return }
        #expect(await llm.users.isEmpty)
        #expect(out.lastResult == "show commands")
    }

    @Test func aCutOffAnswerIsReportedAndNothingIsSpoken() async {
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let speech = SpokenResultOutputTests.FakeSpeech()
        let answers = SpokenAnswerOutput(speech: speech, silencer: SpeechSilencer(), voice: { nil })
        let out = await run(
            transcript: "summarize this", modes: [askMode()], defaultModeId: "ask", connection: conn,
            llm: AnswerLLM(error: ProviderTransportError.truncated),
            captureSelection: { _ in "A long page." }, features: [.askAboutSelection], answers: answers)

        #expect(speech.spoken.isEmpty)
        #expect(out.insertedText == nil)
        #expect(out.lastHUD == .error(message: "The answer was too long and was cut off", action: nil))
    }

    @Test func aFailedAnswerSaysWhy() async {
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let speech = SpokenResultOutputTests.FakeSpeech()
        let answers = SpokenAnswerOutput(speech: speech, silencer: SpeechSilencer(), voice: { nil })
        let out = await run(
            transcript: "summarize this", modes: [askMode()], defaultModeId: "ask", connection: conn,
            llm: AnswerLLM(error: ProviderTransportError.missingBaseURL),
            captureSelection: { _ in "A long page." }, features: [.askAboutSelection], answers: answers)

        #expect(speech.spoken.isEmpty)
        #expect(out.lastHUD == .error(
            message: "Couldn\u{2019}t get an answer. \(ProviderTransportError.missingBaseURL.rewriteFailureReason)", action: nil))
    }

    @Test func withoutASelectionNothingIsAskedOrSpoken() async {
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let llm = AnswerLLM()
        let speech = SpokenResultOutputTests.FakeSpeech()
        let answers = SpokenAnswerOutput(speech: speech, silencer: SpeechSilencer(), voice: { nil })
        let out = await run(
            transcript: "summarize this", modes: [askMode()], defaultModeId: "ask", connection: conn, llm: llm,
            features: [.askAboutSelection], answers: answers)

        #expect(await llm.systems.isEmpty)
        #expect(speech.spoken.isEmpty)
        #expect(out.lastHUD == .error(message: "Select some text first", action: nil))
    }

    @Test func answersStayOffUntilTheirFeatureIsOn() async {
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let llm = AnswerLLM()
        let speech = SpokenResultOutputTests.FakeSpeech()
        let answers = SpokenAnswerOutput(speech: speech, silencer: SpeechSilencer(), voice: { nil })
        let out = await run(
            transcript: "summarize this", modes: [askMode()], defaultModeId: "ask", connection: conn, llm: llm,
            captureSelection: { _ in "A page." }, answers: answers)

        #expect(await llm.systems.isEmpty)
        #expect(speech.spoken.isEmpty)
        #expect(out.outcome != .answered)
    }

    @Test func turningAnswersOffMidTakeStopsTheAnswer() async {
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let llm = AnswerLLM()
        let speech = SpokenResultOutputTests.FakeSpeech()
        let answers = SpokenAnswerOutput(speech: speech, silencer: SpeechSilencer(), voice: { nil })
        let out = await run(
            transcript: "summarize this", modes: [askMode()], defaultModeId: "ask", connection: conn, llm: llm,
            captureSelection: { _ in "A page." }, features: [.askAboutSelection], answers: answers,
            updateSettingsAfterStart: { $0.features.setEnabled(false, for: .askAboutSelection) })

        #expect(await llm.systems.isEmpty)
        #expect(speech.spoken.isEmpty)
        #expect(out.insertedText == nil)
        #expect(out.lastHUD == .error(message: DictationController.answersOff, action: nil))
    }

    @Test func selectionRewriteInsertsTheRewrittenSelection() async {
        let m = mode(id: "edit", connectionId: "c", source: .selection)
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "make it formal", mode: m, connection: conn, llm: EchoLLM(),
            captureSelection: { _ in "the original text" })

        #expect(out.lastResult == "the original text")
        #expect(out.insertedText == "the original text")
        #expect(out.outcome == .inserted)
    }

    @Test func selectionInstructionIsRedactedBeforeReachingTheLLM() async {
        let m = mode(id: "edit", privacy: true, connectionId: "c", source: .selection)
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "change the recipient to jane@example.com", mode: m, connection: conn, llm: EchoLLM(),
            captureSelection: { _ in "Dear Sir or Madam" })

        #expect(out.outcome == .inserted)
        let sent = await (out.llm as! EchoLLM).lastUser
        #expect(!sent.contains("jane@example.com"))
        #expect(sent.contains("⟦SN:REDACT:"))
    }

    @Test func selectionInstructionTokenCanBeUsedInTheRewrittenSelection() async {
        let m = mode(id: "edit", privacy: true, connectionId: "c", source: .selection)
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let out = await run(
            transcript: "change the recipient to jane@example.com", mode: m, connection: conn,
            llm: InstructionValueLLM(),
            captureSelection: { _ in "Dear Sir or Madam" })

        #expect(out.outcome == .inserted)
        #expect(out.lastResult == "Dear jane@example.com,")
    }


    @Test func defaultModeInsertsWithTheNativeCommandChord() async {
        let out = await run(transcript: "hello", mode: mode(id: "plain"))
        #expect(out.insertedPaste?.keystroke == .paste)
        #expect(out.insertedPaste?.syncsClipboard == false)
    }

    @Test func thePasteChordReachesTheInsertKeystroke() async {
        var m = mode(id: "vm")
        m.pasteKey = "control+shift+v"
        let out = await run(transcript: "hello", mode: m)
        #expect(out.insertedPaste?.keystroke == (try? ClipboardKeystroke(parsing: "control+shift+v")))
        #expect(out.insertedPaste?.syncsClipboard == true)
    }

    @Test func theCopyChordReachesTheSelectionCaptureKeystroke() async {
        var m = mode(id: "vm-edit", connectionId: "c", source: .selection)
        m.copyKey = "control+shift+c"
        let conn = Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")
        let seen = KeystrokeSpy()
        _ = await run(
            transcript: "make it formal", mode: m, connection: conn, llm: EchoLLM(),
            captureSelection: { key in await seen.set(key); return "the original text" })
        #expect(await seen.value == (try? ClipboardKeystroke(parsing: "control+shift+c")))
    }

    @Test func clipboardSyncReachesTheInsertPathWithoutChangingTheChord() async {
        var m = mode(id: "rdp")
        m.clipboardSync = true
        let out = await run(transcript: "hello", mode: m)
        #expect(out.insertedPaste?.keystroke == .paste)
        #expect(out.insertedPaste?.syncsClipboard == true)
    }

    @Test func thePasteSettleReachesTheInsertPath() async {
        var m = mode(id: "slow")
        m.pasteSettleMs = 250
        let out = await run(transcript: "hello", mode: m)
        #expect(out.insertedPaste?.settleMs == 250)
    }

    @Test func theClipboardRestoreDelayReachesTheInsertPath() async {
        let out = await run(transcript: "hello", mode: mode(id: "plain"),
                            updateSettingsAfterStart: { $0.insertion.clipboardRestoreMs = 1200 })
        #expect(out.insertedPaste?.restoreMs == 1200)
    }

    @Test func unconfiguredSettingsCarryTheDefaultRestoreDelay() async {
        let out = await run(transcript: "hello", mode: mode(id: "plain"))
        #expect(out.insertedPaste?.restoreMs == Settings.Insertion.defaultClipboardRestoreMs)
    }

    @Test func consumptionDrivenRestoreIsOffUnlessTheFlagIsSet() async {
        let out = await run(transcript: "hello", mode: mode(id: "plain"))
        #expect(out.insertedPaste?.restoreOnRead == false)
    }

    @Test func theFlagTurnsOnTheConsumptionDrivenRestore() async {
        let out = await run(transcript: "hello", mode: mode(id: "plain"),
                            updateSettingsAfterStart: { $0.features.setEnabled(true, for: .consumptionDrivenRestore) })
        #expect(out.insertedPaste?.restoreOnRead == true)
    }


    @Test func trailingSpaceRidesInsideTheInsert() async {
        let out = await run(transcript: "hello", mode: mode(id: "t", trailing: .space))
        #expect(out.insertedText == "hello ")
        #expect(out.lastResult == "hello")          // lastResult is the transcript; suffix is insert-only
    }

    @Test func trailingNewlineRidesInsideTheInsert() async {
        let out = await run(transcript: "hello", mode: mode(id: "t", trailing: .newline))
        #expect(out.insertedText == "hello\n")
    }

    @Test func submitKeystrokeFiresOnAVerifiedInsert() async {
        let out = await run(transcript: "send it", mode: mode(id: "s", submit: .cmdReturn))
        #expect(out.outcome == .inserted)
        #expect(out.submits == [.cmdReturn])
    }

    @Test func submitNeverFiresOnClipboardFallback() async {
        let out = await run(transcript: "send it", mode: mode(id: "s", submit: .return), accessibility: false)
        #expect(out.outcome == .copied)
        #expect(out.submits.isEmpty)
        #expect(out.insertedText == "send it")       // trailing/insert still happens; only submit is gated
    }

    @Test func silentPasteFailureReportsFailedAndSkipsSubmit() async {
        let out = await run(
            transcript: "send it", modes: [mode(id: "s", submit: .return)], defaultModeId: "s",
            insertSucceeds: false)
        #expect(out.outcome == .failed)
        #expect(out.submits.isEmpty)
        #expect(out.lastResult == "send it")   // still recoverable via "Paste last dictation"
    }

    @Test func submitSkippedWhenFocusMovesBeforeReturn() async {
        let focus = FocusSequence()   // "test.bundle" for capture + finishInsertion, then "other.bundle"
        let out = await run(
            transcript: "send it", modes: [mode(id: "s", submit: .return)], defaultModeId: "s",
            snapshotProvider: { focus.next() })
        #expect(out.outcome == .inserted)   // the text DID land; only the submit is suppressed
        #expect(out.submits.isEmpty)
    }

    @Test func submitSkippedWhenWindowSwitchesWithinSameApp() async {
        let focus = WindowSwitchSequence()
        let out = await run(
            transcript: "send it", modes: [mode(id: "s", submit: .return)], defaultModeId: "s",
            snapshotProvider: { focus.next() })
        #expect(out.outcome == .inserted)
        #expect(out.submits.isEmpty)
    }

    @Test func insertionMethodIsHonoredAndTrailingAndSubmitCompose() async {
        let out = await run(transcript: "done", mode: mode(id: "m", insertion: .type, trailing: .space, submit: .return))
        #expect(out.insertionMethod == .type)
        #expect(out.insertedText == "done ")
        #expect(out.submits == [.return])
    }

    @Test func trailingAndSubmitRoundTripThroughTOML() async {
        let out = await run(transcript: "x", mode: mode(id: "rt", trailing: .newline, submit: .shiftReturn))
        #expect(out.insertedText == "x\n")
        #expect(out.submits == [.shiftReturn])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUN_OMLX_TEST"] == "1"))
    func realLocalModelRewriteCompletesThroughTheGate() async {
        let env = ProcessInfo.processInfo.environment
        let key = env["OMLX_KEY"] ?? ""
        let model = env["OMLX_MODEL"] ?? "Qwen3-Coder-30B-A3B-Instruct-4bit"
        let base = env["OMLX_BASE"] ?? "http://127.0.0.1:11234/v1"

        var conn = Connection(id: "omlx", name: "oMLX", provider: .openaiCompatible, model: model, keyRef: "omlx")
        conn.baseUrl = base
        let client = HTTPLLMClient(keyProvider: { _ in .found(key) })

        let m = mode(id: "formal", connectionId: "omlx",
                     prompt: "Rewrite the text to be more formal and grammatical. Return ONLY the rewritten text.")
        let out = await run(
            transcript: "hey whats up i wanna know the status of the thing",
            mode: m, connection: conn, llm: client)

        #expect(out.lastResult?.isEmpty == false)
        #expect(out.outcome == .inserted)            // gate passed → a real rewrite was inserted (not fallback)
    }

    @Test func scriptedTakesRunOneAfterAnotherAndInsertTheTextTheyCarry() async throws {
        let supportDir = FileManager.default.temporaryDirectory.appendingPathComponent("keyscribe-scripted-\(UUID().uuidString)", isDirectory: true)
        let modesDir = supportDir.appendingPathComponent("modes", isDirectory: true)
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        try ModeStore.write(mode(id: "plain"), to: modesDir)
        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        let provider = try SpeechEngineProvider(engines: [FixedEngine(text: "what the engine heard")], activeId: "fixed")
        let inserted = InsertSpy()
        let capture = ScriptedCapture(FakeAudio(url: supportDir.appendingPathComponent("capture.wav")))
        let engines = ScriptedEngines()
        let controller = DictationController(
            settings: settings, provider: provider, config: ConfigCache(supportDir: supportDir), history: HistoryStore(supportDir: supportDir),
            hud: HUDSpy(), permits: { _ in true }, audio: capture,
            insert: { _, method, paste, text, _ in await inserted.record(method, paste, text); return true },
            snapshot: { TargetSnapshot(bundleId: "test.bundle", fieldSecurity: .normal) }, micStatus: { .granted }, accessibilityGranted: { true })
        controller.engineForTake = engines.engine(for:)
        let runner = ScriptedTakeRunner(target: controller, capture: capture, engines: engines, agentModesOnly: false, pause: .milliseconds(5))
        let clip = supportDir.appendingPathComponent("clip.wav")
        try Data("RIFF".utf8).write(to: clip)
        let first = try #require(await runner.run(ScriptedTakeRequest(id: "a", wav: clip.path, transcript: "first take", mode: "plain", caller: getpid(), issued: Date())))
        #expect(first.ok)
        #expect(await inserted.text == "first take")
        let second = try #require(await runner.run(ScriptedTakeRequest(id: "b", wav: clip.path, transcript: "second take", mode: "plain", caller: getpid(), issued: Date())))
        #expect(second.ok, "\(second.problem ?? "")")
        #expect(await inserted.text == "second take")
    }

    private final class ScriptedAgentTransport: AgentTransport {
        private(set) var calls = 0
        func enqueue(_ command: AgentCommand, for session: String, instance: String?, waitsForInstance: Bool) { calls += 1 }
        func isLive(session: String) -> Bool { true }
        func isLive(instance: String) -> Bool { true }
        func liveness(sessions: Set<String>, instances: Set<String>) -> AgentLiveness { .init(sessions: sessions, instances: instances) }
        func withdraw(_ id: String) -> Bool { false }
        func forget(session: String) {}
        func rehello(session: String) { calls += 1 }
        func silence(agents: Set<String>) { calls += 1 }
    }

    private struct ScriptedPresence: SpeechPresenceDetecting {
        let presence: @Sendable () async -> SpeechPresence
        func read(samples: [Float]?, url: URL, sampleRate: Int) async -> SpeechPresenceReading {
            .init(presence: await presence(), peak: 0, latencyMs: 0, modelUsed: false)
        }
    }

    @Test(arguments: ["insert", "agent", "selection", "command", "noSpeech"])
    func scriptedTakeDryRunReportsFinalTextWithoutOutput(destination: String) async throws {
        let supportDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let modesDir = supportDir.appendingPathComponent("modes")
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        var selectedMode = Mode(id: "preview", name: "Preview")
        switch destination {
        case "agent": selectedMode = .agentMode
        case "command": selectedMode = .voiceCommands
        case "selection": selectedMode.source = .selection; selectedMode.output = .replaceSelection
        default: break
        }
        selectedMode.replacements = .init(includeGlobal: false, rules: [.init(heard: "draft", replace: "write", regex: false)])
        try ModeStore.write(selectedMode, to: modesDir)
        let clip = supportDir.appendingPathComponent("clip.wav")
        try Data("RIFF".utf8).write(to: clip)
        var settings = Settings.defaults
        settings.history.enabled = true
        settings.features.setEnabled(true, for: .agents)
        settings.features.setEnabled(true, for: .voiceCommands)
        settings.duringDictation = .init(otherAudio: .mute, keepDisplayAwake: true, sounds: true)
        let provider = try SpeechEngineProvider(engines: [FixedEngine(text: "draft a memo")], activeId: "fixed")
        let capture = ScriptedCapture(FakeAudio(url: clip))
        let engines = ScriptedEngines()
        let history = HistoryStore(supportDir: supportDir)
        let hud = HUDSpy()
        let inserted = InsertSpy()
        var cues = 0
        var ducks = 0
        var clipboardReads = 0
        var sessionLocked = false
        let effects = DuringDictationEffects(
            defaultOutputDeviceID: { 1 }, setDuck: { _, _ in ducks += 1; return true },
            loadStartCueSound: { NSSound(named: "Pop") }, playSound: { _, _ in cues += 1 })
        let config = ConfigCache(supportDir: supportDir)
        config.agentsEnabled = true
        config.voiceCommandsEnabled = true
        let transport = ScriptedAgentTransport()
        let hub = AgentHub(transport: transport, discovery: [], accessibilityTrusted: { false })
        let controller = DictationController(
            settings: settings, provider: provider, config: config, history: history,
            hud: hud, permits: { _ in true }, audio: capture,
            presenceDetector: ScriptedPresence { destination == "noSpeech" ? .noSpeech : .speech }, effects: effects,
            insert: { _, method, paste, text, _ in await inserted.record(method, paste, text); return true },
            captureSelection: { _ in clipboardReads += 1; return "selected text" },
            snapshot: { TargetSnapshot(bundleId: "test.bundle", fieldSecurity: .normal) }, micStatus: { .granted }, accessibilityGranted: { true },
            prefetchClipboard: { clipboardReads += 1 }, isSessionLocked: { sessionLocked })
        controller.agents = hub
        let agentCallsBeforeTake = transport.calls
        controller.engineForTake = engines.engine(for:)
        controller.rememberResult("previous dictation")
        let runner = ScriptedTakeRunner(target: controller, capture: capture, engines: engines, pause: .milliseconds(5))
        let request = ScriptedTakeRequest(id: "dry", wav: clip.path, mode: selectedMode.name, caller: getpid(), issued: Date(), dryRun: true)
        let result = try #require(await runner.run(request))
        if destination == "noSpeech" {
            #expect(!result.ok)
            #expect(result.outcome == "noSpeech")
            #expect(result.problem != nil)
            #expect(result.text == nil)
        } else {
            try #require(result.ok, "\(result.problem ?? "")")
            let text = ["selection", "command"].contains(destination) ? "draft a memo" : "write a memo"
            #expect(result.mode == selectedMode.name)
            #expect(result.engine == "fixed")
            #expect(result.destination == destination)
            #expect(result.text == text)
            #expect(result.outcome == "dryRun")
            #expect(ScriptedTakeCLI.line(for: result, json: false) == "agent-take: dry run — \(selectedMode.name) — fixed — \(destination): \(text)")
        }
        let json = ScriptedTakeCLI.line(for: result, json: true)
        #expect(try JSONDecoder().decode(ScriptedTakeResult.self, from: Data(json.utf8)) == result)
        #expect(result.receipt == nil)
        #expect(controller.scriptedTakeMarks.receipts == 0)
        #expect(controller.scriptedTakeMarks.acted == 0)
        #expect(transport.calls == agentCallsBeforeTake)
        #expect(await inserted.text == nil)
        #expect(clipboardReads == 0)
        #expect(history.entries().isEmpty)
        #expect(result.history == nil)
        #expect(controller.lastResult == "previous dictation")
        #expect(hud.states.isEmpty)
        #expect(cues == 0)
        #expect(ducks == 0)
        sessionLocked = true
        let refused = try #require(await runner.run(request))
        #expect(refused.problem == "The take never started recording.")
        #expect(hud.states.isEmpty)

        sessionLocked = false
        controller.setNextModeOverride(id: selectedMode.id)
        controller.acknowledgeNextMode()
        let shown = HUDState.ready(mode: selectedMode.name)
        #expect(hud.states == [shown])
        let before = controller.takeStarts
        let blocked = try #require(await runner.run(request))
        #expect(!blocked.ok)
        #expect(blocked.problem == "\(Branding.appName) is showing or running something. Try again when it is idle.")
        #expect(controller.takeStarts == before)
        #expect(hud.states == [shown])
        controller.clearPassiveHUD()
        #expect(hud.states == [shown, .hidden])
        #expect(controller.isQuiescentForScriptedDryRun)
    }

    @Test func scriptedTakeDryRunIgnoresARealTriggerRelease() async throws {
        let supportDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let modesDir = supportDir.appendingPathComponent("modes")
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        try ModeStore.write(mode(id: "plain"), to: modesDir)
        let clip = supportDir.appendingPathComponent("clip.wav")
        try Data("RIFF".utf8).write(to: clip)
        let provider = try SpeechEngineProvider(engines: [FixedEngine(text: "preview")], activeId: "fixed")
        let capture = ScriptedCapture(FakeAudio(url: clip))
        let controller = DictationController(
            settings: .defaults, provider: provider, config: ConfigCache(supportDir: supportDir), history: nil,
            hud: nil, permits: { _ in true }, audio: capture, presenceDetector: ScriptedPresence { .speech },
            snapshot: { TargetSnapshot(bundleId: "test.bundle", fieldSecurity: .normal) }, micStatus: { .granted }, accessibilityGranted: { true })
        capture.arm(clip)
        let id = try #require(controller.pressForScriptedTake(modeId: "plain", dryRun: true))
        try #require(await waitFor { controller.scriptedTakeState(id) == .recording })
        controller.handleCommit()
        #expect(controller.scriptedTakeState(id) == .recording)
        controller.releaseForScriptedTake(id)
        await controller.finishScriptedTake(id)
        #expect(controller.scriptedTakeMarks.dryRunOutput?.text == "preview")
    }

    @Test func scriptedTakeDryRunReportsARewriteThatKeptTheLocalText() async throws {
        let supportDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let modesDir = supportDir.appendingPathComponent("modes")
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        try ModeStore.write(mode(id: "polish", connectionId: "c"), to: modesDir)
        try ConnectionStore.write(
            ConnectionSet(connections: [Connection(id: "c", name: "C", provider: .gemini, model: "m", keyRef: "k")]), to: supportDir)
        let clip = supportDir.appendingPathComponent("clip.wav")
        try Data("RIFF".utf8).write(to: clip)
        let provider = try SpeechEngineProvider(engines: [FixedEngine(text: "hello world")], activeId: "fixed")
        let capture = ScriptedCapture(FakeAudio(url: clip))
        let llm = SpyLLM()
        let controller = DictationController(
            settings: .defaults, provider: provider, config: ConfigCache(supportDir: supportDir), history: nil,
            hud: nil, permits: { _ in false }, audio: capture, presenceDetector: ScriptedPresence { .speech },
            snapshot: { TargetSnapshot(bundleId: "test.bundle", fieldSecurity: .normal) }, micStatus: { .granted }, accessibilityGranted: { true },
            llmClient: llm)
        let runner = ScriptedTakeRunner(target: controller, capture: capture, engines: ScriptedEngines(), pause: .milliseconds(5))
        let request = ScriptedTakeRequest(id: "dry", wav: clip.path, mode: "polish", caller: getpid(), issued: Date(), dryRun: true)
        let result = try #require(await runner.run(request))
        #expect(result.ok)
        #expect(result.outcome == "localFallback")
        #expect(result.text == "hello world")
        #expect(await llm.called == false)
    }

    private struct ScriptedCheckEngine: SpeechEngine {
        let id = "checker"
        let displayName = "Checker"
        let supportsRecognitionBias = false
        let loading = Signal("model check loading")
        let loaded = Signal("model check may finish loading")
        let transcribing = Signal("model check transcribing")
        let transcribed = Signal("model check may finish transcribing")

        func loadIfNeeded() async throws {
            loading.fire()
            await loaded.wait()
        }

        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String {
            transcribing.fire()
            await transcribed.wait()
            return "The quick brown fox."
        }

        func evict() async {}
    }

    @Test(arguments: [false, true])
    func scriptedTakeDryRunRefusesDuringModelCheck(listen: Bool) async throws {
        let supportDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let modesDir = supportDir.appendingPathComponent("modes")
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        try ModeStore.write(mode(id: "plain"), to: modesDir)
        let clip = supportDir.appendingPathComponent("clip.wav")
        try Data("RIFF".utf8).write(to: clip)
        let engine = ScriptedCheckEngine()
        let provider = try SpeechEngineProvider(engines: [engine], activeId: engine.id)
        let capture = ScriptedCapture(FakeAudio(url: clip))
        let controller = DictationController(
            settings: .defaults, provider: provider, config: ConfigCache(supportDir: supportDir), history: nil,
            hud: nil, permits: { _ in true }, audio: capture,
            snapshot: { TargetSnapshot(bundleId: "test.bundle", fieldSecurity: .normal) }, micStatus: { .granted }, accessibilityGranted: { true })
        controller.selfTestClipURLOverride = clip
        let runner = ScriptedTakeRunner(target: controller, capture: capture, engines: ScriptedEngines())
        let request = ScriptedTakeRequest(id: "check", wav: clip.path, mode: "plain", caller: getpid(), issued: Date(), dryRun: true)
        let check = Task {
            if listen {
                return await controller.listenToSpokenReply(wav: clip) == .heard("The quick brown fox.", checker: engine.id)
            }
            return await controller.selfTestForSettings(engine) == true
        }
        defer { engine.loaded.fire(); engine.transcribed.fire() }
        await engine.loading.wait()
        let loading = try #require(await runner.run(request))
        #expect(!loading.ok)
        #expect(loading.problem == "\(Branding.appName) is showing or running something. Try again when it is idle.")
        #expect(controller.takeStarts == 0)
        engine.loaded.fire()
        await engine.transcribing.wait()
        let transcribing = try #require(await runner.run(request))
        #expect(!transcribing.ok)
        #expect(transcribing.problem == loading.problem)
        #expect(controller.takeStarts == 0)
        engine.transcribed.fire()
        #expect(await check.value)
        #expect(controller.isQuiescentForScriptedDryRun)
    }

    @Test(arguments: [Eviction.fastest, .balanced])
    func scriptedTakeEngineOverrideLastsOnlyOneTake(tier: Eviction) async throws {
        let supportDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let modesDir = supportDir.appendingPathComponent("modes")
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }
        try ModeStore.write(mode(id: "plain"), to: modesDir)
        let clip = supportDir.appendingPathComponent("clip.wav")
        try Data("RIFF".utf8).write(to: clip)
        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: tier)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        let selected = FixedEngine(text: "selected engine")
        let alternate = FixedEngine(text: "override engine", id: "other")
        let provider = try SpeechEngineProvider(engines: [
            selected, alternate,
            FixedEngine(text: "uninstalled", id: "missing"),
        ], activeId: "fixed")
        let inserted = InsertSpy()
        let capture = ScriptedCapture(FakeAudio(url: clip))
        let engines = ScriptedEngines()
        let controller = DictationController(
            settings: settings, provider: provider, config: ConfigCache(supportDir: supportDir), history: nil,
            hud: nil, permits: { _ in true }, audio: capture,
            insert: { _, method, paste, text, _ in await inserted.record(method, paste, text); return true },
            snapshot: { TargetSnapshot(bundleId: "test.bundle", fieldSecurity: .normal) }, micStatus: { .granted }, accessibilityGranted: { true },
            activeEngineUsable: { $0.id != "missing" })
        controller.engineForTake = engines.engine(for:)
        let runner = ScriptedTakeRunner(target: controller, capture: capture, engines: engines, agentModesOnly: false)
        var request = ScriptedTakeRequest(id: "engine", wav: clip.path, mode: "plain", caller: getpid(), issued: Date(), engine: "other")
        let overridden = try #require(await runner.run(request))
        #expect(overridden.ok)
        #expect(overridden.engine == "other")
        #expect(await inserted.text == "override engine")
        #expect(provider.active.id == "fixed")
        #expect(await waitFor { alternate.evictions == 1 })
        #expect(selected.evictions == 0)

        request.engine = nil
        let next = try #require(await runner.run(request))
        #expect(next.ok)
        #expect(next.engine == "fixed")
        #expect(await inserted.text == "selected engine")

        request.engine = "fixed"
        controller.modelLoadedForTesting = {
            #expect(controller.pressForScriptedTake(modeId: "plain", dryRun: true) == nil)
        }
        let namedSelected = try #require(await runner.run(request))
        controller.modelLoadedForTesting = nil
        #expect(namedSelected.ok)
        #expect(namedSelected.engine == "fixed")
        #expect(selected.evictions == 0)
        #expect(alternate.evictions == 1)

        controller.clearPassiveHUD()
        request.dryRun = true
        request.engine = "other"
        let preview = try #require(await runner.run(request))
        try #require(preview.ok, "\(preview.problem ?? "")")
        #expect(preview.engine == "other")
        #expect(preview.text == "override engine")
        #expect(await waitFor { alternate.evictions == 2 })
        #expect(selected.evictions == 0)
        #expect(await inserted.text == "selected engine")

        do {
            var expiring = settings
            expiring.stt.eviction = .balanced
            expiring.stt.evictionIdleSeconds = 0
            controller.modelLoadedForTesting = { controller.updateSettings(expiring) }
            let overrideAfterSelected = try #require(await runner.run(request))
            controller.modelLoadedForTesting = nil
            try #require(overrideAfterSelected.ok, "\(overrideAfterSelected.problem ?? "")")
            #expect(await waitFor { alternate.evictions == 3 && selected.evictions == 1 })
        }

        request.engine = "unknown"
        let unknown = try #require(await runner.run(request))
        #expect(!unknown.ok)
        #expect(unknown.problem == "Unknown speech model: unknown.")
        request.engine = "missing"
        let uninstalled = try #require(await runner.run(request))
        #expect(!uninstalled.ok)
        #expect(uninstalled.problem == "The speech model missing is not installed.")
    }

}

struct WarmupBiasTermsTests {
    private struct Engine: SpeechEngine {
        let id: String
        let supportsRecognitionBias: Bool
        var displayName: String { id }
        func loadIfNeeded() async throws {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String { "" }
        func evict() async {}
    }

    @MainActor
    @Test func warmupBiasRespectsDisabledEngineGate() {
        var settings = Settings.defaults
        settings.stt.recognitionBiasDisabledEngines = ["fixed"]
        let config = ResolvedConfig(
            modes: [],
            dictionary: DictionarySet(words: ["Global"]),
            replacements: ReplacementsSet(),
            connections: ConnectionSet(),
            fragments: [:])

        let terms = DictationController.warmupBiasTerms(
            settings: settings,
            engine: Engine(id: "fixed", supportsRecognitionBias: true),
            plan: config)

        #expect(terms == [])
    }

    @MainActor
    @Test func warmupBiasUsesGlobalDictionaryWhenEnabled() {
        let config = ResolvedConfig(
            modes: [],
            dictionary: DictionarySet(words: ["Global"]),
            replacements: ReplacementsSet(),
            connections: ConnectionSet(),
            fragments: [:])

        let terms = DictationController.warmupBiasTerms(
            settings: .defaults,
            engine: Engine(id: "fixed", supportsRecognitionBias: true),
            plan: config)

        #expect(terms == ["Global"])
    }
}
