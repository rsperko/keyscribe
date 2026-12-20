import Foundation
import KeyScribeKit
import os

@MainActor
protocol OnDeviceTranscriptHost: AnyObject {
    var activeEngine: any SpeechEngine { get }
    var captureEngine: any SpeechEngine { get }
    var transcriptStandIn: (any SpeechEngine)? { get set }
    func setCapturedRecognitionBias(_ enabled: Bool)
    var takeMayUseStandIn: Bool { get }
    var usableStandIn: (any SpeechEngine)? { get }
    func recognitionBiasEnabled(for engine: any SpeechEngine) -> Bool
    var transcribingHUD: HUDState { get }
    var waitingHUD: HUDState { get }
    func settleModeAndTarget() async
    func scheduleLoadingModelHUD() -> Task<Void, Never>
    func awaitSelfTestClearance() async
    func recognitionBiasTerms() -> [String]
    func startClipboardPrefetch() -> Task<Void, Never>?
    var recordModelLoadFailure: @MainActor (String, Bool, String) -> Void { get }
    func modelDisplayName(_ engine: any SpeechEngine) -> String
    var modelLoadedForTesting: (() -> Void)? { get }
    func recordModelWait(since start: DispatchTime)
    func recordTranscription(since start: DispatchTime)
    func recordRawFingerprint(_ fingerprint: TextFingerprint)
}

@MainActor
final class OnDeviceTranscript: TranscriptSource {
    private struct SelectedModelNotReady: Error {}
    private static let modelLoadDeadlineSeconds: Double = 300
    private let log = Logger(subsystem: "com.keyscribe.app", category: "dictation")
    private let engines: EngineKeeper
    private let transcriber: Transcriber
    private let hud: HUDChannel
    weak var host: OnDeviceTranscriptHost?

    init(engines: EngineKeeper, transcriber: Transcriber, hud: HUDChannel) {
        self.engines = engines
        self.transcriber = transcriber
        self.hud = hud
    }

    func acquire(_ audio: TakeAudio, modeSettled: Bool, release _: TakeRelease) async -> TranscriptOutcome {
        await acquire(audio, modeSettled: modeSettled)
    }

    func acquire(_ audio: TakeAudio, modeSettled: Bool) async -> TranscriptOutcome {
        let (url, audioSeconds, samples, reading) = (audio.url, audio.audioSeconds, audio.samples, audio.reading)
        guard let host else {
            try? FileManager.default.removeItem(at: url)
            return .abandoned
        }
        var transcribesWithoutTheMode = !modeSettled
        var engine = host.activeEngine
        if host.transcriptStandIn != nil { hud.present(host.transcribingHUD) }
        let recovery = Transcriber.RecoveryProgress()

        let rawFromEngine: String
        // Load the model OUTSIDE the bounded transcribe. A CoreML/MLX compile is a one-time cost (632 MB
        // measured ~140 s even from a compiled cache), so counting it against the transcribe deadline
        // (≥30 s) both false-times-out a healthy load and leaves the gate `Busy` (the abandoned load keeps
        // running) until it settles. Awaiting the single warm load (started at press) keeps the deadline
        // on inference.
        func loadOnce(_ engine: any SpeechEngine) async throws {
            try await runWithDeadline(seconds: Self.modelLoadDeadlineSeconds) { [task = engines.warm(engine)] in
                try await task.value
            }
        }
        func loadWithRetry(_ engine: any SpeechEngine) async throws {
            do {
                try await loadOnce(engine)
            } catch {
                if Task.isCancelled || error is DeadlineExceeded { throw error }
                engines.invalidateWarm(engine.id)
                log.notice("model load failed, retrying once (\(engine.id, privacy: .public)): \(LoggedError.kind(error), privacy: .public) \(error, privacy: .private)")
                try await loadOnce(engine)
            }
        }
        func useForTake(_ next: any SpeechEngine, standIn: Bool) async {
            host.transcriptStandIn = standIn ? next : nil
            engines.protect(next)
            let bias = host.recognitionBiasEnabled(for: next)
            host.setCapturedRecognitionBias(bias)
            if bias && transcribesWithoutTheMode {
                await host.settleModeAndTarget()
                transcribesWithoutTheMode = false
            }
            engine = next
            if Task.isCancelled { return }
            if case .loadingModel? = hud.lastPresented { hud.present(host.waitingHUD) } else { hud.present(host.transcribingHUD) }
        }
        func loadSelected(standInAllowed: Bool) async throws {
            let route = engines.preparation.commitLoad(
                selected: engine.id, standIn: false, ready: engines.isReady(engine) == true)
            var preparationFailed = route == .preparationFailed
            if route == .awaitPreparation, let preparation = engines.preparationEnd(for: engine.id) {
                preparationFailed = !(await preparation.value)
                try Task.checkCancellation()
            }
            if preparationFailed {
                let standIn = standInAllowed ? host.usableStandIn : nil
                guard ModelPreparation.afterPreparation(succeeded: false, standInUsable: standIn != nil) == .standIn,
                      let standIn else { throw SelectedModelNotReady() }
                await useForTake(standIn, standIn: true)
                try Task.checkCancellation()
                do {
                    return try await loadWithRetry(standIn)
                } catch where !Task.isCancelled {
                    host.recordModelLoadFailure(standIn.id, error is DeadlineExceeded, String(describing: error))
                    throw SelectedModelNotReady()
                }
            }
            try await loadWithRetry(engine)
        }
        func settledBeforeFailing() async -> Bool {
            if transcribesWithoutTheMode { await host.settleModeAndTarget() }
            return !Task.isCancelled
        }
        func failModelLoadTerminal(_ error: Error, _ engine: any SpeechEngine) async -> TranscriptOutcome {
            try? FileManager.default.removeItem(at: url)
            engines.invalidateWarm(engine.id)
            let timedOut = error is DeadlineExceeded
            host.recordModelLoadFailure(engine.id, timedOut, String(describing: error))
            log.error("model load \(timedOut ? "timed out" : "failed", privacy: .public) (\(engine.id, privacy: .public)): \(LoggedError.kind(error), privacy: .public) \(error, privacy: .private)")
            guard await settledBeforeFailing() else { return .abandoned }
            return .failed(timedOut ? .modelLoadTimedOut : .modelLoadFailed)
        }
        let modelWaitStart = DispatchTime.now()
        // A resident model resolves loadOnce() in ~0 ms; a cold load can run seconds (~140 s for a big ANE
        // model). Rather than leave the HUD on "Transcribing" — a lie during a load — name the wait once
        // it exceeds ~1 s. Cancelled on resolution; guarded on machine.state so a cancel can't render it stale.
        let loadingHUD = host.scheduleLoadingModelHUD()
        do {
            if host.transcriptStandIn != nil {
                do {
                    try await loadWithRetry(engine)
                } catch where !Task.isCancelled {
                    host.recordModelLoadFailure(engine.id, error is DeadlineExceeded, String(describing: error))
                    log.error("stand-in load failed (\(engine.id, privacy: .public)), waiting for the selected model: \(LoggedError.kind(error), privacy: .public) \(error, privacy: .private)")
                    engines.invalidateWarm(engine.id)
                    await useForTake(host.captureEngine, standIn: false)
                    try Task.checkCancellation()
                    try await loadSelected(standInAllowed: false)
                }
            } else {
                try await loadSelected(standInAllowed: host.takeMayUseStandIn)
            }
        } catch {
            loadingHUD.cancel()
            if Task.isCancelled { try? FileManager.default.removeItem(at: url); return .abandoned }
            if error is SelectedModelNotReady {
                try? FileManager.default.removeItem(at: url)
                log.error("\(host.captureEngine.id, privacy: .public) did not get ready for this take")
                guard await settledBeforeFailing() else { return .abandoned }
                return .failed(.modelNotReady(host.modelDisplayName(host.captureEngine)))
            }
            return await failModelLoadTerminal(error, engine)
        }
        host.modelLoadedForTesting?()
        loadingHUD.cancel()
        // A load that finished as the cancel landed still returns success; rendering now would re-show a
        // dismissed HUD.
        if Task.isCancelled { try? FileManager.default.removeItem(at: url); return .abandoned }
        // Flip back to Transcribing for the inference that follows. A no-op (render dedupes) unless the
        // loading-model state was actually shown during a slow load.
        hud.present(host.transcribingHUD)
        host.recordModelWait(since: modelWaitStart)

        let transcribeStart = DispatchTime.now()
        let clipboardSnapshot = host.startClipboardPrefetch()
        do {
            await host.awaitSelfTestClearance()
            if Task.isCancelled { try? FileManager.default.removeItem(at: url); return .abandoned }
            rawFromEngine = try await transcriber.transcribe(
                audioSeconds: audioSeconds ?? 0, biasTerms: host.recognitionBiasTerms(), engine: engine, url: url, samples: samples,
                reading: reading, recovery: recovery)
            transcriber.resetBusyStreak()
        } catch is SingleFlightDeadline.Busy {
            try? FileManager.default.removeItem(at: url)
            transcriber.noteBusyRejection()
            if Task.isCancelled { return .abandoned }
            log.error("transcribe rejected — previous transcription still running (\(engine.id, privacy: .public))")
            guard await settledBeforeFailing() else { return .abandoned }
            return .failed(.busy)
        } catch is DeadlineExceeded {
            try? FileManager.default.removeItem(at: url)
            // A user cancel cancels this task too; cancel() already handled the terminal state, so a
            // late deadline/error must not stomp the next dictation's HUD/effects/state.
            if Task.isCancelled { return .abandoned }
            // The deadline landed during the retry: the engine already returned nothing on a take with
            // speech in it, so this is that silent failure — not a timeout to hand the user. The
            // abandoned call keeps the gate closed exactly as it does for any other deadline.
            if let trimmedSeconds = recovery.retryTrimmedSeconds {
                self.transcriber.logRecovery(
                    engine: engine, audioSeconds: audioSeconds ?? 0, reading: reading,
                    decision: Transcriber.RecoveryDecision(
                        attempted: true, outcome: "retry-deadline", trimmedSeconds: trimmedSeconds))
                guard await settledBeforeFailing() else { return .abandoned }
                return .heardButNoText(model: engine.displayName)
            }
            log.error("transcribe timed out (\(engine.id, privacy: .public))")
            guard await settledBeforeFailing() else { return .abandoned }
            return .failed(.timedOut)
        } catch {
            try? FileManager.default.removeItem(at: url)
            if Task.isCancelled { return .abandoned }
            log.error("transcribe failed (\(engine.id, privacy: .public)): \(LoggedError.kind(error), privacy: .public) \(error, privacy: .private)")
            guard await settledBeforeFailing() else { return .abandoned }
            return .failed(.failed)
        }
        try? FileManager.default.removeItem(at: url)
        host.recordTranscription(since: transcribeStart)
        await clipboardSnapshot?.value
        if transcribesWithoutTheMode {
            if Task.isCancelled { return .abandoned }
            await host.settleModeAndTarget()
        }
        // A no-speech clip an engine renders as a whole-utterance annotation (Whisper's `[BLANK_AUDIO]` /
        // `(water running)`) collapses to "" here, so routing/history/outcome see empty and short-circuit to
        // .noSpeech instead of pasting the marker. A bracketed marker riding real speech (Whisper Small's
        // trailing ` [END]`) is trimmed off the boundary, leaving the genuine transcript.
        let raw = OutputCleanup.strippingBoundaryAnnotation(OutputCleanup.blankingNonSpeechAnnotation(rawFromEngine))
        host.recordRawFingerprint(.of(raw))

        // Cancelled during STT: bail before routing, rewrite, insertion, or history. cancel() already
        // ended effects and hid the HUD — a stale task must not run the cloud rewrite, touch the
        // target, or mutate routing state a newer dictation may now own.
        if Task.isCancelled { return .abandoned }

        // The engine produced nothing on a take the VAD model positively heard speech in — recovery either
        // didn't apply or didn't help. Say that, rather than the misleading "No speech detected" that blames
        // the user for the engine's silent failure. Tested on the raw response: an annotation the cleanup
        // above blanked is the engine asserting blank audio, and keeps the ordinary no-speech path.
        if rawFromEngine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let reading, reading.modelUsed, reading.presence == .speech {
            return .heardButNoText(model: engine.displayName)
        }
        return .heard(raw)
    }
}
