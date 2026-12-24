import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct RewriteRecordWiringTests {
    enum Path: CaseIterable, Sendable {
        case used, error, deadline, cutOff, skip, lateReply, reasoningLookup, cancel, cancelAfterSkip
        case noService, noModel, refused, password, wholeReplacement, blank, dryRun, command

        var historyReason: String? {
            switch self {
            case .deadline: RewriteService.deadlineReason(seconds: 0.2)
            case .error, .dryRun: "Service refused the request."
            case .noModel: "This AI service has no rewrite model, so your local version was kept."
            case .refused: "This AI service isn't available in this app, so your local version was kept."
            case .cutOff: ProviderTransportError.limitBeforeAnswer(reasoningEvidence: true).rewriteFailureReason
            default: nil
            }
        }

        var skipped: Bool { [.skip, .lateReply, .reasoningLookup, .cancelAfterSkip].contains(self) }
        var cancelled: Bool { [.cancel, .cancelAfterSkip].contains(self) }
        var delivered: Bool { !cancelled && ![.dryRun, .command, .blank].contains(self) }
        var unsent: Bool { [.noModel, .refused].contains(self) }
        var cloud: Bool { !unsent && ![.noService, .password, .wholeReplacement, .blank, .command].contains(self) }
    }

    private struct Model: LLMClient {
        struct Failure: RewriteFailureReporting { let rewriteFailureReason = "Service refused the request." }
        let path: Path
        let requested = Signal("rewrite request")
        let preconnected = Signal("preconnect")
        let reasoning = Signal("reasoning lookup")
        let release = Signal("release late rewrite")
        let returned = Signal("late model reply")

        func complete(system: String, user: String, connection: Connection) async throws -> String {
            requested.fire()
            switch path {
            case .error, .dryRun: throw Failure()
            case .cutOff: throw ProviderTransportError.limitBeforeAnswer(reasoningEvidence: true)
            case .lateReply:
                await release.wait()
                returned.fire()
            case .deadline, .skip, .cancel, .cancelAfterSkip:
                try await Task.sleep(for: .seconds(300))
            default: break
            }
            return "Model text."
        }

        func preconnect(connection: Connection) async { preconnected.fire() }

        func reasoningOutcome(for connection: Connection) async -> ReasoningOutcome? {
            if path == .reasoningLookup {
                reasoning.fire()
                await release.wait()
            }
            return nil
        }
    }

    struct Row: Sendable {
        let path: Path
        let divert: Bool
    }

    nonisolated static let rows = Path.allCases.map { Row(path: $0, divert: false) }
        + [Path.used, .error, .skip, .noModel].map { Row(path: $0, divert: true) }

    @Test(arguments: rows)
    func allReadersAgreeOnTheSameTake(_ row: Row) async throws {
        let path = row.path
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let modes = directory.appendingPathComponent("modes")
        try FileManager.default.createDirectory(at: modes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var mode = path == .command ? Mode.voiceCommands : Mode(id: "notes", name: "Notes")
        mode.trailing = .none
        if path != .noService { mode.aiRewrite = .init(connection: "c", prompt: "Tidy it.") }
        if path == .wholeReplacement || path == .blank {
            mode.replacements = .init(includeGlobal: false, rules: [
                .init(heard: path == .blank ? #"local\s+"# : "local text", replace: path == .blank ? "" : "/do", regex: path == .blank),
                .init(heard: "text", replace: "", regex: false),
            ])
        }
        try ModeStore.write(mode, to: modes)
        let connection = Connection(id: "c", name: "Service", provider: .gemini, model: path == .noModel ? " " : "m", keyRef: "k")
        try ConnectionStore.write(.init(connections: [connection]), to: directory)
        var settings = Settings.defaults
        settings.stt = .init(engine: "fixed", eviction: .frugal)
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        let engine = DictationPipelineWiringTests.FixedEngine(text: "local text")
        let provider = try SpeechEngineProvider(engines: [engine], activeId: engine.id)
        let history = HistoryStore(supportDir: directory)
        let clip = directory.appendingPathComponent("recording.wav")
        try Data("RIFF".utf8).write(to: clip)
        let model = Model(path: path)
        defer { model.release.fire() }
        var delivery: InsertionDecision?
        var deliveredText: String?
        let controller = DictationController(
            settings: settings, provider: provider, config: ConfigCache(supportDir: directory),
            history: history, hud: nil, permits: { _ in path != .refused },
            audio: DictationPipelineWiringTests.FakeAudio(url: clip),
            presenceDetector: DictationPipelineWiringTests.ScriptedPresence { .speech },
            insert: { decision, _, _, text, _ in delivery = decision; deliveredText = text; return true },
            snapshot: { TargetSnapshot(bundleId: "test.bundle", isSecureField: path == .password) },
            micStatus: { .granted }, accessibilityGranted: { !row.divert }, llmClient: model,
            voiceCommands: CloudTranscriptTests.AbandoningCommand(), warmupClip: nil)
        let sink = UsageWiringTests.Collected()
        let usage = UsageChannel(sink: sink)
        controller.attach(usage: usage)
        if path == .deadline { controller.rewriteDeadlineSecondsOverride = 0.2 }
        controller.rewriteEscapeDelayOverride = .zero
        if path == .dryRun {
            try #require(controller.pressForScriptedTake(modeId: mode.id, dryRun: true) != nil)
        } else {
            controller.setNextModeOverride(id: mode.id)
            controller.handleStart()
        }
        await controller.captureBringUpTask?.value
        controller.handleCommit(scripted: path == .dryRun)
        let take = try #require(controller.dictationTask)
        if path.skipped || path.cancelled {
            let reached = path == .reasoningLookup ? model.reasoning : model.requested
            try #require(await waitFor { reached.hasFired })
            if path.skipped { controller.insertLocalTranscriptNow() }
            if path.cancelled { controller.cancel() }
            if path == .lateReply || path == .reasoningLookup { model.release.fire() }
        }
        await take.value
        if path == .lateReply { try #require(await waitFor { model.returned.hasFired }) }
        try #require(await waitFor { !controller.isBusy })
        controller.waitForHistoryWrites()
        _ = await sink.drained(through: usage)
        check(row, history.entries(), controller.hud.lastPresented, sink.takes, controller.lastRecord)
        #expect(model.requested.hasFired == path.cloud)
        if path == .used { #expect(await waitFor { model.preconnected.hasFired }) }
        if path.unsent { #expect(!model.preconnected.hasFired) }
        let fallback: FallbackReason? = row.divert ? .accessibilityDenied : path == .password ? .secureField : nil
        #expect(delivery == (path.delivered ? fallback.map { .clipboardFallback(reason: $0) } ?? .insert : nil))
        let text = path == .used ? "Model text." : path == .wholeReplacement ? "/do" : "local text"
        #expect(deliveredText == (path.delivered ? text : nil))
        if path == .dryRun { #expect(controller.scriptedTakeMarks.dryRunOutput?.text == text) }
    }

    private func check(_ row: Row, _ entries: [HistoryEntry], _ hud: HUDState?, _ takes: [UsageTake], _ record: DictationRecord?) {
        let path = row.path
        let reason = path.historyReason
        let fallback = path.skipped || reason != nil
        let copied: FallbackReason? = row.divert ? .accessibilityDenied : path == .password ? .secureField : nil
        let insertion = copied.map(DictationOutcome.copied) ?? .inserted
        let expected: (HistoryEntry.Outcome?, UsageTake.Outcome?, DictationRecord.Outcome?) = switch path {
        case .cancel, .cancelAfterSkip: (nil, .cancelled(afterRelease: true), nil)
        case .dryRun: (nil, nil, .localFallback)
        case .command: (.command, .command, .command)
        case .password: (nil, .copied, .copied)
        case .blank: (nil, .noSpeech, .noSpeech)
        default: fallback ? (.localFallback, .localFallback, .localFallback)
            : row.divert ? (.copied, .copied, .copied) : (.inserted, .inserted, .inserted)
        }
        #expect(entries.map(\.outcome) == [expected.0].compactMap { $0 })
        #expect(takes.map(\.outcome) == [expected.1].compactMap { $0 })
        #expect(record?.outcome == expected.2)
        #expect(entries.first?.fallbackReason == (expected.0 == nil ? nil : reason))
        #expect(entries.first?.cloudInvolved == expected.0.map { _ in path.cloud })
        #expect(takes.first?.rewrite?.result == ((!path.cloud && !path.unsent) || path == .dryRun ? nil
            : path.skipped ? .skipped : path.cancelled ? .unfinished : fallback ? .fellBack : .used))
        #expect(record?.fallbackReason == (path.cancelled ? nil : path.skipped ? "skipped by the user"
            : reason ?? copied.map { String(describing: $0) }))
        #expect(record?.cloudInvolved == expected.2.map { _ in path.cloud })
        #expect((entries.first?.prompt != nil) == (expected.0 != nil && path.cloud))
        if path.unsent { #expect(record?.stageMillis[.rewrite] == nil) }
        if path.skipped { #expect(record?.fingerprints[.llmOut] == nil) }
        if path.cancelled {
            #expect(hud == .hidden)
        } else if path == .dryRun {
            #expect(hud == nil)
        } else if path == .command {
            #expect(hud == .commandDone(summary: "Ran"))
        } else if path.skipped, case .rewriteSkipped(let outcome, "Notes", let seconds, _)? = hud {
            #expect(outcome == insertion)
            #expect(entries.first?.rewriteSkippedMs == Int((seconds * 1000).rounded()))
        } else if fallback {
            #expect(!path.skipped)
            #expect(hud == .localFallback(outcome: insertion, mode: "Notes", reason: reason, connectionId: "c"))
        } else {
            #expect(hud == .complete(outcome: path == .blank ? .noSpeech : insertion, mode: "Notes"))
        }
        if !path.skipped || path.cancelled { #expect(entries.first?.rewriteSkippedMs == nil) }
    }
}
