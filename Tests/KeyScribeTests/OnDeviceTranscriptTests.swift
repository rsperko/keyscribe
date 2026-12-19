import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct OnDeviceTranscriptTests {
    private typealias Prepared = ModelPreparationWiringTests.Prepared
    private typealias Model = ModelPreparationWiringTests.Engine

    private struct ThrowingEngine: SpeechEngine {
        struct InferenceFailed: Error {}
        let id = "throwing"
        let displayName = "Throwing Model"
        let supportsRecognitionBias = false
        func loadIfNeeded() async throws {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String { throw InferenceFailed() }
        func evict() async {}
    }

    private struct HangingEngine: SpeechEngine {
        let release: Signal
        let id = "hanging"
        let displayName = "Hanging Model"
        let supportsRecognitionBias = false
        func loadIfNeeded() async throws {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String {
            await release.wait()
            return "late"
        }
        func evict() async {}
    }

    private final class Host: OnDeviceTranscriptHost, EngineKeeperHost {
        let captureEngine: any SpeechEngine
        var activeEngine: any SpeechEngine { transcriptStandIn ?? captureEngine }
        var transcriptStandIn: (any SpeechEngine)?
        var usableStandIn: (any SpeechEngine)?
        let takeMayUseStandIn = true
        var capturedRecognitionBias: Bool?
        let transcribingHUD = HUDState.transcribing(mode: "Test")
        let waitingHUD = HUDState.loadingModel(mode: "Test")
        var modelLoadedForTesting: (() -> Void)?
        var loadFailures: [String] = []
        var recordModelLoadFailure: @MainActor (String, Bool, String) -> Void {
            { id, _, _ in self.loadFailures.append(id) }
        }
        var recordedModelWait = false
        var recordedTranscription = false
        var fingerprint: TextFingerprint?
        var settle: () async -> Void = {}

        let isBusy = false
        let isCapturingAudio = false
        let engineSettings = Settings.defaults
        let warmupPlan = ResolvedConfig(
            modes: [], dictionary: DictionarySet(), replacements: ReplacementsSet(), connections: ConnectionSet(), fragments: [:])
        var activeProviderEngine: any SpeechEngine { captureEngine }

        init(_ engine: any SpeechEngine) { captureEngine = engine }
        func setCapturedRecognitionBias(_ enabled: Bool) { capturedRecognitionBias = enabled }
        func recognitionBiasEnabled(for engine: any SpeechEngine) -> Bool { engine.supportsRecognitionBias }
        func settleModeAndTarget() async { await settle() }
        func scheduleLoadingModelHUD() -> Task<Void, Never> { Task {} }
        func awaitSelfTestClearance() async {}
        func recognitionBiasTerms() -> [String] { [] }
        func startClipboardPrefetch() -> Task<Void, Never>? { nil }
        func modelDisplayName(_ engine: any SpeechEngine) -> String { engine.displayName }
        func recordModelWait(since start: DispatchTime) { recordedModelWait = true }
        func recordTranscription(since start: DispatchTime) { recordedTranscription = true }
        func recordRawFingerprint(_ fingerprint: TextFingerprint) { self.fingerprint = fingerprint }
        func whenIdle(_ work: @escaping () -> Void) { work() }
        func releaseWarmCapture() {}
    }

    @MainActor
    private final class Fixture {
        let source: OnDeviceTranscript
        let host: Host
        let engines = EngineKeeper(warmupClip: nil)
        let transcriber = Transcriber()
        let audio: TakeAudio

        init(_ engine: any SpeechEngine, reading: SpeechPresenceReading? = nil) throws {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("ks-transcript-\(UUID()).wav")
            try Data("RIFF".utf8).write(to: url)
            audio = TakeAudio(url: url, audioSeconds: 1, samples: nil, reading: reading)
            host = Host(engine)
            source = OnDeviceTranscript(engines: engines, transcriber: transcriber, hud: HUDChannel(hud: nil))
            source.host = host
            engines.host = host
            engines.isUsable = { _ in true }
            engines.installIncomplete = { _ in false }
            engines.isReady = { _ in true }
        }

        deinit { try? FileManager.default.removeItem(at: audio.url) }

        var wavExists: Bool { FileManager.default.fileExists(atPath: audio.url.path) }

        func acquire(modeSettled: Bool = true) async -> TranscriptOutcome {
            await source.acquire(audio, modeSettled: modeSettled)
        }
    }

    private let speech = SpeechPresenceReading(presence: .speech, peak: 0.5, latencyMs: 0, modelUsed: true)

    @Test(arguments: ["hello there [END]", "[BLANK_AUDIO]"])
    func returnsTheCleanedRawAndRemovesTheWAV(response: String) async throws {
        let engine = ScriptedEngine(base: ScriptedTakeTests.Engine(), transcript: response)
        let fixture = try Fixture(engine, reading: speech)
        let outcome = await fixture.acquire()
        guard case .heard(let raw) = outcome else { Issue.record("Expected cleaned raw"); return }
        #expect(raw == (response == "[BLANK_AUDIO]" ? "" : "hello there"))
        #expect(fixture.host.fingerprint == .of(raw))
        #expect(fixture.host.recordedModelWait && fixture.host.recordedTranscription)
        #expect(!fixture.wavExists)
    }

    @Test func emptyEngineOutputOnSpeechReturnsTheEngineFailure() async throws {
        let engine = ScriptedEngine(base: ScriptedTakeTests.Engine(), transcript: "")
        let fixture = try Fixture(engine, reading: speech)
        let outcome = await fixture.acquire()
        guard case .heardButNoText(let model) = outcome else { Issue.record("Expected heard-but-no-text"); return }
        #expect(model == engine.displayName)
        #expect(fixture.host.fingerprint == .of(""))
        #expect(!fixture.wavExists)
    }

    @Test func engineThrowReturnsFailureAndOnlyRecordsTheModelWait() async throws {
        let fixture = try Fixture(ThrowingEngine())
        let outcome = await fixture.acquire()
        guard case .failed(.failed) = outcome else { Issue.record("Expected transcription failure"); return }
        #expect(fixture.host.recordedModelWait)
        #expect(!fixture.host.recordedTranscription)
        #expect(fixture.host.fingerprint == nil)
        #expect(!fixture.wavExists)
    }

    @Test func occupiedGateReturnsBusy() async throws {
        let fixture = try Fixture(ScriptedTakeTests.Engine())
        let gate = fixture.transcriber.gate
        let release = Signal("transcript gate release")
        defer { release.fire() }
        let previous = Task {
            try await gate.run(seconds: 300) {
                await release.wait()
                return "previous"
            }
        }
        try #require(await waitFor { await gate.isBusy })
        let outcome = await fixture.acquire()
        guard case .failed(.busy) = outcome else { Issue.record("Expected busy"); return }
        #expect(!fixture.wavExists)
        release.fire()
        #expect(try await previous.value == "previous")
    }

    @Test func twoLoadFailuresReturnModelLoadFailure() async throws {
        let engine = Model("whisper", "Selected", prepared: Prepared(), failedLoads: 2)
        let fixture = try Fixture(engine)
        let outcome = await fixture.acquire()
        guard case .failed(.modelLoadFailed) = outcome else { Issue.record("Expected model load failure"); return }
        #expect(engine.loads == 2 && engine.transcribes == 0)
        #expect(fixture.host.loadFailures == [engine.id])
        #expect(!fixture.wavExists)
    }

    @Test func failedPreparationUsesTheStandIn() async throws {
        let prepared = Prepared()
        let selected = Model("whisper", "Selected", prepared: prepared, failedLoads: 1)
        let standIn = Model("apple", "Stand-in", prepared: prepared)
        let fixture = try Fixture(selected)
        fixture.host.usableStandIn = standIn
        fixture.engines.isReady = { prepared.contains($0.id) }
        fixture.engines.prepare(selected)
        try #require(await waitFor { fixture.engines.preparation.failed.contains(selected.id) })

        let outcome = await fixture.acquire()
        guard case .heard(let raw) = outcome else { Issue.record("Expected stand-in transcript"); return }
        #expect(raw == "words from Stand-in")
        #expect(fixture.host.transcriptStandIn?.id == standIn.id)
        #expect(selected.loads == 1 && selected.transcribes == 0)
        #expect(standIn.transcribes == 1)
    }

    @Test func failedPreparationWithoutAStandInReturnsModelNotReady() async throws {
        let prepared = Prepared()
        let selected = Model("whisper", "Selected", prepared: prepared, failedLoads: 1)
        let fixture = try Fixture(selected)
        fixture.engines.isReady = { prepared.contains($0.id) }
        fixture.engines.prepare(selected)
        try #require(await waitFor { fixture.engines.preparation.failed.contains(selected.id) })

        let outcome = await fixture.acquire()
        guard case .failed(.modelNotReady(let name)) = outcome else { Issue.record("Expected model not ready"); return }
        #expect(name == "Selected")
        #expect(selected.transcribes == 0)
        #expect(!fixture.wavExists)
    }

    @Test func inferencePastTheDeadlineReturnsTimedOut() async throws {
        let release = Signal("hanging engine release")
        defer { release.fire() }
        let fixture = try Fixture(HangingEngine(release: release))
        fixture.transcriber.timeoutOverride = 0.2
        let outcome = await fixture.acquire()
        guard case .failed(.timedOut) = outcome else { Issue.record("Expected timeout"); return }
        #expect(fixture.host.recordedModelWait)
        #expect(!fixture.host.recordedTranscription)
        #expect(!fixture.wavExists)
    }

    @Test func cancellationWhileSettlingBeforeFailureAbandonsTheTake() async throws {
        let fixture = try Fixture(ThrowingEngine())
        let settling = Signal("settling before failure")
        let release = Signal("finish settling")
        defer { release.fire() }
        fixture.host.settle = {
            settling.fire()
            await release.wait()
        }
        let task = Task { await fixture.acquire(modeSettled: false) }
        defer { task.cancel() }
        try #require(await waitFor { settling.hasFired })
        #expect(!fixture.wavExists)
        #expect(fixture.host.recordedModelWait)
        task.cancel()
        release.fire()
        guard case .abandoned = await task.value else { Issue.record("Expected abandoned take"); return }
    }

    @Test func terminalFailuresKeepTheirMessageActionAndUsage() {
        let rows: [(TranscriptFailure, String, HUDErrorAction?, UsageFailure)] = [
            (.modelNotReady("Whisper Large v3"), "Whisper Large v3 isn’t ready yet", .openSpeechModels, .speechModel),
            (.modelLoadFailed, "Could not load the speech model", nil, .speechModel),
            (.modelLoadTimedOut, "Loading the speech model timed out", nil, .speechModel),
            (.busy, "Still finishing the previous dictation", nil, .busy),
            (.timedOut, "Transcription timed out", nil, .transcription),
            (.failed, "Transcription failed", nil, .transcription),
        ]
        for (failure, message, action, usageFailure) in rows {
            #expect(failure.message == message)
            #expect(failure.action == action)
            #expect(failure.usageFailure == usageFailure)
        }
    }
}
