import Foundation
import Synchronization
import KeyScribeKit

@MainActor
protocol EngineKeeperHost: AnyObject {
    var isBusy: Bool { get }
    var isCapturingAudio: Bool { get }
    var engineSettings: Settings { get }
    var warmupPlan: ResolvedConfig { get }
    var activeProviderEngine: any SpeechEngine { get }
    func whenIdle(_ work: @escaping () -> Void)
    func releaseWarmCapture()
}

@MainActor
final class EngineKeeper {
    nonisolated static let bundledWarmupClip = Bundle.main.url(forResource: "model-selftest", withExtension: "wav")
    private static let selfTestPreloadTimeoutSeconds: Double = 300
    private static let selfTestTimeoutSeconds: Double = 30
    private static let selfTestSettlePollMs = 20
    private static let selfTestClearancePolls = 150

    weak var host: EngineKeeperHost?
    var selfTestClipOverride: URL?
    private let warmupClip: URL?
    private var warmTask: Task<Void, Error>?
    private var warmEngineId: String?
    private var warmClipTask: Task<Void, Never>?
    private var protectedIds: Set<String> = []
    private(set) var selfTestUsers = 0
    private var modelChecks = 0
    var isCheckingModel: Bool { modelChecks > 0 || checkGate != nil }
    private var idleTask: Task<Void, Never>?
    private var idleEngine: (any SpeechEngine)?
    private var lastUse: (engineId: String, uptime: Double)?
    nonisolated static let preparationStallSeconds: Double = 480
    var isReady: (any SpeechEngine) -> Bool? = { ModelReadiness.isReady($0) }
    var readinessSettled: @Sendable () async -> Void = { await CoreMLCompileCache.shared.settleCompiled() }
    var preparationStallSeconds = EngineKeeper.preparationStallSeconds
    var isUsable: @MainActor (any SpeechEngine) -> Bool = { InstalledEngineFilter.shouldRun(engineId: $0.id) }
    var installIncomplete: (any SpeechEngine) -> Bool = { $0.verifyInstalled(in: KeyScribePaths.modelsDir) == false }
    var onPreparationChange: (() -> Void)?
    var onPreparationFailed: ((_ id: String, _ error: Error, _ runsHealthCheck: Bool) -> Void)?
    private(set) var preparation = ModelPreparation()
    private var preparationEnd: Task<Bool, Never>?

    init(warmupClip: URL?) {
        self.warmupClip = warmupClip
    }

    private var isBusy: Bool { host?.isBusy ?? false }

    func protect(_ engine: any SpeechEngine) {
        protectedIds.insert(engine.id)
    }

    func releaseProtection() {
        protectedIds.removeAll()
    }

    // Returns the load alone, which is all a commit awaits. The warm-up clip follows it but is skipped once
    // a commit is under way: it would only queue a full inference ahead of the user's own on the engine lock.
    @discardableResult
    func warm(_ engine: any SpeechEngine) -> Task<Void, Error> {
        if warmEngineId == engine.id, let task = warmTask { return task }
        let load = Task { try await engine.loadIfNeeded() }
        warmEngineId = engine.id
        warmTask = load
        warmClipTask?.cancel()
        warmClipTask = nil
        if let clip = warmupClip, engine.benefitsFromWarmupClip, let host {
            let biasTerms = Self.warmupBiasTerms(settings: host.engineSettings, engine: engine, plan: host.warmupPlan)
            // Cancelled with the warm it belongs to: a clip that outlives an eviction would reload the model.
            warmClipTask = Task { @MainActor [weak self] in
                guard (try? await load.value) != nil, !Task.isCancelled,
                      let host = self?.host, !host.isBusy || host.isCapturingAudio else { return }
                _ = try? await engine.transcribe(wavURL: clip, biasTerms: biasTerms)
            }
        }
        return load
    }

    static func warmupBiasTerms(settings: Settings, engine: any SpeechEngine, plan: ResolvedConfig) -> [String] {
        guard settings.stt.recognitionBiasEnabled(
            engineId: engine.id, supportsRecognitionBias: engine.supportsRecognitionBias) else { return [] }
        return plan.recognitionBiasTerms(for: nil)
    }

    func invalidateWarm(_ engineId: String) {
        guard warmEngineId == engineId else { return }
        warmTask = nil
        warmEngineId = nil
        warmClipTask?.cancel()
        warmClipTask = nil
    }

    func evictSwitchedAway(_ engine: any SpeechEngine) {
        guard !protectedIds.contains(engine.id) else {
            host?.whenIdle { [weak self] in
                guard let self else { return }
                self.invalidateWarm(engine.id)
                Task { await engine.evict() }
            }
            return
        }
        invalidateWarm(engine.id)
        Task { await engine.evict() }
    }

    func evictForSettings(_ engine: any SpeechEngine) async {
        guard !protectedIds.contains(engine.id) else {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                guard let host else { cont.resume(); return }
                host.whenIdle { [weak self] in
                    guard let self else { cont.resume(); return }
                    self.invalidateWarm(engine.id)
                    Task {
                        await engine.evict()
                        cont.resume()
                    }
                }
            }
            return
        }
        invalidateWarm(engine.id)
        await engine.evict()
    }

    func evictUnderMemoryPressure(_ engine: any SpeechEngine) {
        evictNow(engine)
    }

    private func evictNow(_ engine: any SpeechEngine) {
        invalidateWarm(engine.id)
        Task { await engine.evict() }
    }

    func selfTest(
        _ engine: any SpeechEngine, gate: SingleFlightDeadline,
        timeoutSeconds: Double = EngineKeeper.selfTestTimeoutSeconds,
        preloadTimeoutSeconds: Double = EngineKeeper.selfTestPreloadTimeoutSeconds
    ) async -> Bool? {
        modelChecks += 1
        defer { modelChecks -= 1 }
        let clip = selfTestClipOverride ?? ModelSelfTestRunner.clipURL
        return await ModelSelfTestRunner.verify(engine, clipURL: clip) { url, biasTerms in
            guard await !gate.isBusy else { throw ModelSelfTestRunner.Skipped() }
            try await runWithDeadline(seconds: preloadTimeoutSeconds) { try await engine.loadIfNeeded() }
            return try await self.selfTestTranscribe(engine, url: url, biasTerms: biasTerms, gate: gate, timeoutSeconds: timeoutSeconds)
        }
    }

    private func selfTestTranscribe(
        _ engine: any SpeechEngine, url: URL, biasTerms: [String], gate: SingleFlightDeadline, timeoutSeconds: Double
    ) async throws -> String {
        guard !isBusy else { throw ModelSelfTestRunner.Skipped() }
        selfTestUsers += 1
        defer { selfTestUsers -= 1 }
        do {
            return try await gate.run(seconds: timeoutSeconds) {
                try await engine.transcribe(wavURL: url, biasTerms: biasTerms)
            }
        } catch is SingleFlightDeadline.Busy {
            throw ModelSelfTestRunner.Skipped()
        } catch {
            for _ in 0..<Self.selfTestClearancePolls where await gate.isBusy {
                try? await Task.sleep(for: .milliseconds(Self.selfTestSettlePollMs))
            }
            throw error
        }
    }

    enum Listening: Equatable { case heard(String, checker: String), busy, cancelled, unavailable }

    var checkTimeout = EngineKeeper.selfTestTimeoutSeconds
    private var checkGate: SingleFlightDeadline?

    func listen(_ engine: any SpeechEngine, wav: URL, gate: SingleFlightDeadline) async -> Listening {
        guard !isBusy else { return .busy }
        modelChecks += 1
        defer { modelChecks -= 1 }
        do { try await warm(engine).value } catch { return .unavailable }
        guard !isBusy else { return .busy }
        let earlier = checkGate
        checkGate = gate
        defer { if !isBusy { applyEvictionAfterDictation(engine: engine) } }
        do {
            let heard = try await gate.run(seconds: checkTimeout) { try await engine.transcribe(wavURL: wav, biasTerms: []) }
            if checkGate === gate { checkGate = nil }
            return .heard(heard, checker: engine.id)
        } catch is SingleFlightDeadline.Busy {
            checkGate = earlier
            return .busy
        } catch {
            releaseCheckGateWhenSettled(gate)
            return Task.isCancelled ? .cancelled : .unavailable
        }
    }

    private func releaseCheckGateWhenSettled(_ gate: SingleFlightDeadline) {
        Task { @MainActor [weak self] in
            while await gate.isBusy { try? await Task.sleep(for: .milliseconds(Self.selfTestSettlePollMs)) }
            if self?.checkGate === gate { self?.checkGate = nil }
        }
    }

    func checkHolds(_ gate: SingleFlightDeadline) async -> Bool {
        guard checkGate === gate else { return false }
        return await gate.isBusy
    }

    // A check's transcription can outlive its deadline or a cancellation the engine ignores, and the gate stays
    // closed until it really returns. A commit waits for that with no limit of its own: the engine is serialized,
    // so nothing could transcribe sooner, and the recording is kept until the user cancels.
    func awaitSelfTestClearance(on gate: SingleFlightDeadline) async {
        for _ in 0..<Self.selfTestClearancePolls where selfTestUsers > 0 {
            try? await Task.sleep(for: .milliseconds(Self.selfTestSettlePollMs))
        }
        while !Task.isCancelled, checkGate === gate, await gate.isBusy {
            try? await Task.sleep(for: .milliseconds(Self.selfTestSettlePollMs))
        }
    }

    func preload(_ engine: any SpeechEngine) {
        guard ModelPreparation.slowFirstLoad(engine.id) else { return preloadForTier(engine) }
        switch isReady(engine) {
        case false?: prepare(engine)
        case true?: preloadForTier(engine)
        case nil:
            Task { @MainActor [weak self] in
                await self?.readinessSettled()
                guard let self else { return }
                if self.isReady(engine) == false { self.prepare(engine) } else { self.preloadForTier(engine) }
            }
        }
    }

    private func preloadForTier(_ engine: any SpeechEngine) {
        guard let host, EvictionPolicy.shouldPreloadModel(mode: host.engineSettings.stt.eviction) else { return }
        let load = warm(engine)
        // The tier and the active engine are read after the load: either can change while it runs, and a
        // superseded preload must not replace the current engine's idle eviction.
        Task { @MainActor [weak self] in
            guard (try? await load.value) != nil, let self, let host = self.host, !host.isBusy,
                  self.warmTask == load, host.activeProviderEngine.id == engine.id else { return }
            self.applyEvictionAfterDictation(engine: engine)
        }
    }

    func prepare(_ engine: any SpeechEngine) {
        guard let host, preparation.shouldPrepare(engine.id, ready: isReady(engine) ?? true) else { return }
        host.whenIdle { [weak self] in self?.startPreparation(engine) }
    }

    func preparationEnd(for id: String) -> Task<Bool, Never>? {
        preparation.running == id ? preparationEnd : nil
    }

    private enum PreparationOutcome: Sendable {
        case loaded
        case failed(Error)
        case stalled
    }

    struct PreparationStalled: Error {}

    private final class Progress: Sendable {
        private let last = Mutex(ContinuousClock.now)
        func touch() { last.withLock { $0 = .now } }
        var lastSeen: ContinuousClock.Instant { last.withLock { $0 } }
    }

    private final class FirstOutcome: Sendable {
        private let waiter = Mutex<CheckedContinuation<PreparationOutcome, Never>?>(nil)
        func wait(_ continuation: CheckedContinuation<PreparationOutcome, Never>) { waiter.withLock { $0 = continuation } }
        func resume(_ outcome: PreparationOutcome) {
            waiter.withLock { continuation in
                continuation?.resume(returning: outcome)
                continuation = nil
            }
        }
    }

    private func startPreparation(_ engine: any SpeechEngine) {
        guard let host, host.activeProviderEngine.id == engine.id, isUsable(engine),
              preparation.shouldPrepare(engine.id, ready: isReady(engine) ?? true) else { return }
        preparation.start(engine.id)
        onPreparationChange?()
        let repair = installIncomplete(engine)
        let progress = Progress()
        let load = Task { () -> Error? in
            do {
                if repair {
                    try await engine.load { _ in progress.touch() }
                } else {
                    try await engine.loadIfNeeded()
                }
                return nil
            } catch {
                return error
            }
        }
        let stall = Duration.milliseconds(Int(preparationStallSeconds * 1000))
        preparationEnd = Task { @MainActor [weak self] in
            let first = FirstOutcome()
            let outcome = await withCheckedContinuation { continuation in
                first.wait(continuation)
                let watchdog = Task {
                    while !Task.isCancelled {
                        let due = progress.lastSeen + stall
                        if ContinuousClock.now >= due { return first.resume(.stalled) }
                        try? await Task.sleep(until: due)
                    }
                }
                Task {
                    let failure = await load.value
                    watchdog.cancel()
                    first.resume(failure.map(PreparationOutcome.failed) ?? .loaded)
                }
            }
            self?.finishPreparation(engine, outcome: outcome, load: load, installIncomplete: repair)
            if case .loaded = outcome { return true }
            return false
        }
    }

    private func finishPreparation(
        _ engine: any SpeechEngine, outcome: PreparationOutcome, load: Task<Error?, Never>, installIncomplete: Bool
    ) {
        let succeeded = if case .loaded = outcome { true } else { false }
        preparation.finish(engine.id, succeeded: succeeded)
        preparationEnd = nil
        onPreparationChange?()
        guard let host else { return }
        switch outcome {
        case .loaded:
            if host.activeProviderEngine.id == engine.id {
                host.whenIdle { [weak self] in self?.applyEvictionAfterDictation(engine: engine) }
            }
        case .failed(let error):
            invalidateWarm(engine.id)
            onPreparationFailed?(engine.id, error, !installIncomplete)
        case .stalled:
            onPreparationFailed?(engine.id, PreparationStalled(), false)
            Task { @MainActor [weak self] in
                let lateFailure = await load.value
                guard let self, let host = self.host else { return }
                if let lateFailure {
                    self.onPreparationFailed?(engine.id, lateFailure, !installIncomplete)
                    return
                }
                if host.activeProviderEngine.id == engine.id {
                    host.whenIdle { [weak self] in self?.applyEvictionAfterDictation(engine: engine) }
                } else {
                    self.evictSwitchedAway(engine)
                }
            }
        }
        let active = host.activeProviderEngine
        if active.id != engine.id { prepare(active) }
    }

    // Evicts the engine the dictation actually used (the captured one), not whatever is active now —
    // a mid-dictation switch leaves provider.active pointing at a different, unloaded engine.
    func applyEvictionAfterDictation(engine: any SpeechEngine, temporary: Bool = false) {
        guard let host else { return }
        let selected = host.activeProviderEngine
        let used = temporary && engine.id != selected.id ? selected : engine
        if used.id != engine.id {
            evictNow(engine)
        } else {
            lastUse = (engine.id, ProcessInfo.processInfo.systemUptime)
        }
        let settings = host.engineSettings
        let idle = settings.stt.evictionIdleSeconds.map(Double.init)
        switch EvictionPolicy.afterDictation(mode: settings.stt.eviction, idleSeconds: idle) {
        case .keepLoaded: break
        case .evictNow:
            if lastUse?.engineId == used.id { evictNow(used) }
            // Frugal (the only tier that evicts immediately) opens the mic only while dictating, so dispose
            // the warm capture unit the commit path left stopped-but-realized — including when the user
            // switched to Frugal mid-dictation, where reconcileCaptureWarmth deferred to this terminal.
            host.releaseWarmCapture()
        case .scheduleIdleCheck(let after):
            guard SpeechModelCatalog.entry(for: used.id)?.systemManaged != true else { return }
            if lastUse?.engineId == used.id { scheduleIdleEviction(after: used.id == engine.id ? after : 0, engine: used) }
        }
    }

    func cancelIdleEviction() {
        idleTask?.cancel()
    }

    func rescheduleIdleEviction() {
        guard !isBusy, let engine = idleEngine else { return }
        scheduleIdleEviction(after: 0, engine: engine)
    }

    private func scheduleIdleEviction(after: Double, engine active: any SpeechEngine) {
        guard let host, let lastUse, lastUse.engineId == active.id else { return }
        idleTask?.cancel()
        idleEngine = active
        let mode = host.engineSettings.stt.eviction
        let idle = host.engineSettings.stt.evictionIdleSeconds.map(Double.init)
        let usedAt = lastUse.uptime
        idleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(after))
            guard let self, !Task.isCancelled, !self.isBusy else { return }
            let now = ProcessInfo.processInfo.systemUptime
            switch EvictionPolicy.onIdleCheck(mode: mode, lastUsedAt: usedAt, now: now, idleSeconds: idle) {
            case .evictNow:
                self.invalidateWarm(active.id)
                await active.evict()
                // Only Fastest holds the mic warm, and it never reaches evictNow — so any idle eviction
                // (Balanced past its window, or a tier switched to Frugal) also disposes the warm unit.
                self.host?.releaseWarmCapture()
                self.idleEngine = nil
            case .scheduleIdleCheck(let again): self.scheduleIdleEviction(after: again, engine: active)
            case .keepLoaded: self.idleEngine = nil
            }
        }
    }
}
