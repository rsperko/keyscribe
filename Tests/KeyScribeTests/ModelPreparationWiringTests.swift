import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct ModelPreparationWiringTests {
    struct LoadFailed: Error {}

    final class Prepared: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: Set<String> = []
        func insert(_ id: String) { lock.withLock { _ = ids.insert(id) } }
        func contains(_ id: String) -> Bool { lock.withLock { ids.contains(id) } }
    }

    final class Engine: SpeechEngine, @unchecked Sendable {
        let id: String
        let displayName: String
        let supportsRecognitionBias = false
        let supportsSampleInput = true
        let captureSampleRate: Int
        let releaseFirstLoad: Signal?
        let failedLoads: Int
        let prepared: Prepared
        private let lock = NSLock()
        private var counts = (loads: 0, transcribes: 0, evictions: 0)

        init(
            _ id: String, _ name: String, rate: Int = 16000, prepared: Prepared,
            releaseFirstLoad: Signal? = nil, failedLoads: Int = 0
        ) {
            self.id = id
            displayName = name
            captureSampleRate = rate
            self.prepared = prepared
            self.releaseFirstLoad = releaseFirstLoad
            self.failedLoads = failedLoads
        }

        var loads: Int { lock.withLock { counts.loads } }
        var transcribes: Int { lock.withLock { counts.transcribes } }
        var evictions: Int { lock.withLock { counts.evictions } }

        func loadIfNeeded() async throws {
            let load = lock.withLock { counts.loads += 1; return counts.loads }
            if load == 1, let releaseFirstLoad { await releaseFirstLoad.wait() }
            if load <= failedLoads { throw LoadFailed() }
            prepared.insert(id)
        }

        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String {
            lock.withLock { counts.transcribes += 1 }
            return "words from \(displayName)"
        }

        func transcribe(samples: [Float], sampleRate: Int, biasTerms: [String]) async throws -> String {
            try await transcribe(wavURL: URL(fileURLWithPath: "/dev/null"), biasTerms: biasTerms)
        }

        func evict() async { lock.withLock { counts.evictions += 1 } }
    }

    private final class FakeAudio: AudioCapturing, @unchecked Sendable {
        private let url: URL
        init(url: URL) { self.url = url }
        func start(sampleRate: Int) async throws -> URL { url }
        func stop() -> URL? { url }
    }

    private final class HUDSpy: HUDPresenting {
        private(set) var states: [HUDState] = []
        func render(_ state: HUDState) { states.append(state) }
    }

    private final class Inserted: @unchecked Sendable {
        private let lock = NSLock()
        private var texts: [String] = []
        func append(_ text: String) { lock.withLock { texts.append(text) } }
        var all: [String] { lock.withLock { texts } }
    }

    private final class Failures {
        var loads: [String] = []
        var preparations: [String] = []
    }

    private struct Rig {
        let controller: DictationController
        let hud: HUDSpy
        let inserted: Inserted
        let supportDir: URL
        let failures: Failures
        let history: HistoryStore
    }

    private func rig(_ engines: [Engine], prepared: Prepared) -> Rig {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        ModeStore.seedStarterFilesForTesting(in: supportDir.appendingPathComponent("modes", isDirectory: true))
        let provider = try! SpeechEngineProvider(engines: engines, activeId: engines[0].id)
        let hud = HUDSpy()
        let inserted = Inserted()
        var settings = Settings.defaults
        settings.stt = .init(engine: engines[0].id, eviction: .frugal)
        settings.history.enabled = true
        settings.duringDictation = .init(otherAudio: .unchanged, keepDisplayAwake: false, sounds: false)
        let failures = Failures()
        let history = HistoryStore(supportDir: supportDir)
        let controller = DictationController(
            settings: settings, provider: provider, config: ConfigCache(supportDir: supportDir),
            history: history, hud: hud, permits: { _ in true },
            audio: FakeAudio(url: supportDir.appendingPathComponent("capture.wav")),
            insert: { _, _, _, text, _ in inserted.append(text); return true },
            snapshot: { TargetSnapshot(bundleId: "test.bundle") },
            micStatus: { .granted }, accessibilityGranted: { true },
            activeEngineUsable: { _ in true },
            recordModelLoadFailure: { id, _, _ in failures.loads.append(id) },
            modelReady: { $0.id != "whisper" || prepared.contains($0.id) },
            warmupClip: nil)
        controller.onModelPreparationFailed = { failures.preparations.append($0) }
        return Rig(
            controller: controller, hud: hud, inserted: inserted, supportDir: supportDir, failures: failures,
            history: history)
    }

    private func dictate(_ rig: Rig) async {
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
    }

    private func notes(_ hud: HUDSpy) -> [String] {
        hud.states.compactMap { if case .transcribing(_, _, let note?) = $0 { note } else { nil } }
    }

    @Test func aTakeBeforeTheSelectedModelIsReadyIsTranscribedByAnotherModel() async {
        let prepared = Prepared()
        let whisper = Engine("whisper", "Whisper", prepared: prepared)
        let parakeet = Engine("parakeet-ultra", "Parakeet", prepared: prepared)
        let qwen = Engine("qwen3-asr-1.7b", "Qwen", rate: 24000, prepared: prepared)
        let rig = rig([whisper, qwen, parakeet], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }

        await dictate(rig)

        #expect(rig.inserted.all.count == 1)
        #expect(rig.inserted.all.first?.contains("Parakeet") == true)
        #expect(whisper.transcribes == 0 && whisper.loads == 0)
        #expect(qwen.transcribes == 0)
        #expect(notes(rig.hud).contains("Using Parakeet while Whisper gets ready"))
        rig.controller.waitForHistoryWrites()
        #expect(rig.history.entries().first?.engine == "Parakeet")
        #expect(await waitFor { parakeet.evictions == 1 })
    }

    @Test func aReadyModelTranscribesItsOwnTake() async {
        let prepared = Prepared()
        prepared.insert("whisper")
        let whisper = Engine("whisper", "Whisper", prepared: prepared)
        let parakeet = Engine("parakeet-ultra", "Parakeet", prepared: prepared)
        let rig = rig([whisper, parakeet], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }

        await dictate(rig)

        #expect(whisper.transcribes == 1)
        #expect(parakeet.transcribes == 0 && parakeet.loads == 0)
        #expect(notes(rig.hud).isEmpty)
        rig.controller.waitForHistoryWrites()
        #expect(rig.history.entries().first?.engine == "Whisper")
    }

    @Test func aTakeDuringThePreparationFallsBackAndTheNextOneUsesThePreparedModel() async {
        let prepared = Prepared()
        let release = Signal("whisper.firstLoad")
        let whisper = Engine("whisper", "Whisper", prepared: prepared, releaseFirstLoad: release)
        let parakeet = Engine("parakeet-ultra", "Parakeet", prepared: prepared)
        let rig = rig([whisper, parakeet], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        var changes = 0
        rig.controller.onModelPreparationChange = { changes += 1 }

        rig.controller.preloadActiveEngineIfNeeded()
        #expect(rig.controller.preparingEngineId == "whisper")
        await dictate(rig)
        #expect(parakeet.transcribes == 1)
        #expect(whisper.transcribes == 0)
        #expect(parakeet.evictions == 0)

        release.fire()
        #expect(await waitFor { rig.controller.preparingEngineId == nil })
        #expect(changes == 2)
        #expect(await waitFor { parakeet.evictions == 1 })
        #expect(await waitFor { whisper.evictions == 1 })

        await dictate(rig)
        #expect(whisper.transcribes == 1)
        #expect(parakeet.transcribes == 1)
        #expect(rig.inserted.all.last?.contains("Whisper") == true)
        #expect(whisper.loads == 2)
    }

    @Test func aFailedPreparationGoesToTheModelHealthCheckAndTakesWaitForTheModel() async {
        let prepared = Prepared()
        let whisper = Engine("whisper", "Whisper", prepared: prepared, failedLoads: 1)
        let parakeet = Engine("parakeet-ultra", "Parakeet", prepared: prepared)
        let rig = rig([whisper, parakeet], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }

        rig.controller.preloadActiveEngineIfNeeded()
        #expect(await waitFor { rig.failures.preparations == ["whisper"] })
        #expect(rig.failures.loads == ["whisper"])
        #expect(rig.controller.preparingEngineId == nil)

        rig.controller.preloadActiveEngineIfNeeded()
        await dictate(rig)
        #expect(whisper.transcribes == 1)
        #expect(parakeet.loads == 0)
        #expect(notes(rig.hud).isEmpty)
    }

    @Test func aPreparationWaitsForTheTakeInProgress() async {
        let prepared = Prepared()
        let whisper = Engine("whisper", "Whisper", prepared: prepared)
        let parakeet = Engine("parakeet-ultra", "Parakeet", prepared: prepared)
        let rig = rig([whisper, parakeet], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }

        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.preloadActiveEngineIfNeeded()
        #expect(rig.controller.preparingEngineId == nil)
        #expect(whisper.loads == 0)
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(parakeet.transcribes == 1)
        #expect(await waitFor { prepared.contains("whisper") })
        #expect(await waitFor { rig.controller.preparingEngineId == nil })
    }

    @Test func aPreparationFinishingBetweenPressAndCommitHandsTheTakeBackToTheSelectedModel() async {
        let prepared = Prepared()
        let release = Signal("whisper.firstLoad")
        let whisper = Engine("whisper", "Whisper", prepared: prepared, releaseFirstLoad: release)
        let parakeet = Engine("parakeet-ultra", "Parakeet", prepared: prepared)
        let rig = rig([whisper, parakeet], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }

        rig.controller.preloadActiveEngineIfNeeded()
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        #expect(await waitFor { parakeet.loads == 1 })
        release.fire()
        #expect(await waitFor { rig.controller.preparingEngineId == nil })
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value

        #expect(whisper.transcribes == 1)
        #expect(parakeet.transcribes == 0)
        #expect(notes(rig.hud).isEmpty)
        #expect(await waitFor { parakeet.evictions == 1 })
    }
}
