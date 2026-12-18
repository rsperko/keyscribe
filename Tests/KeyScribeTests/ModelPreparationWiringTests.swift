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
        var installComplete: Bool?
        var loadsWithoutDownload: Bool {
            get { lock.withLock { assetsInstalled } }
            set { lock.withLock { assetsInstalled = newValue } }
        }
        var installsOnDownload = false
        var onDownload: (@MainActor () -> Void)?
        private let lock = NSLock()
        private var assetsInstalled = true
        private var counts = (loads: 0, transcribes: 0, evictions: 0, checks: 0, downloads: 0)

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

        var checks: Int { lock.withLock { counts.checks } }
        var downloads: Int { lock.withLock { counts.downloads } }

        @MainActor func checkLoadsWithoutDownload() async { lock.withLock { counts.checks += 1 } }

        @MainActor func downloadIfMissing() async {
            onDownload?()
            lock.withLock {
                counts.downloads += 1
                if installsOnDownload { assetsInstalled = true }
            }
        }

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

        func verifyInstalled(in modelsDir: URL) -> Bool? { installComplete }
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
        let provider: SpeechEngineProvider
    }

    private func rig(_ engines: [Engine], prepared: Prepared, appleUsable: Bool = true) -> Rig {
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
            snapshot: { TargetSnapshot(bundleId: "test.bundle", fieldSecurity: .normal) },
            micStatus: { .granted }, accessibilityGranted: { true },
            activeEngineUsable: { $0.id != "apple" || appleUsable },
            recordModelLoadFailure: { id, _, _ in failures.loads.append(id) },
            modelReady: { $0.id != "whisper" || prepared.contains($0.id) },
            warmupClip: nil)
        controller.onModelPreparationFailed = { failures.preparations.append($0) }
        return Rig(
            controller: controller, hud: hud, inserted: inserted, supportDir: supportDir, failures: failures,
            history: history, provider: provider)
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

    private func waitLines(_ hud: HUDSpy) -> [String] {
        hud.states.compactMap { if case .loadingModel(_, let line?) = $0 { line } else { nil } }
    }

    private func notice(_ hud: HUDSpy) -> String? {
        hud.states.lazy.compactMap { if case .complete(_, _, let notice, _) = $0 { notice } else { nil } }.first
    }

    private static let note = "Using Apple Speech while Whisper Large v3 gets ready"

    private func apple(_ prepared: Prepared, failedLoads: Int = 0) -> Engine {
        Engine("apple", "Apple Speech", prepared: prepared, failedLoads: failedLoads)
    }

    private func errors(_ hud: HUDSpy) -> [String] {
        hud.states.compactMap { if case .error(let message, _, _, _) = $0 { message } else { nil } }
    }

    @Test(arguments: [false, true])
    func asksOncePerLaunchAndALaterTakeCanBorrowAfterInstall(installs: Bool) async throws {
        let prepared = Prepared()
        let release = Signal("whisper.firstLoad")
        let whisper = Engine("whisper", "Whisper", prepared: prepared, releaseFirstLoad: release)
        let apple = apple(prepared)
        apple.loadsWithoutDownload = false
        apple.installsOnDownload = installs
        let rig = rig([whisper, apple], prepared: prepared)
        defer {
            release.fire()
            try? FileManager.default.removeItem(at: rig.supportDir)
        }

        rig.controller.preloadActiveEngineIfNeeded()
        try #require(await waitFor { apple.downloads == 1 })
        rig.controller.preloadActiveEngineIfNeeded()
        try #require(await waitFor { apple.checks == 2 })
        #expect(await !waitFor(within: .milliseconds(300)) { apple.downloads > 1 })

        if installs {
            await dictate(rig)
            #expect(apple.transcribes == 1)
            #expect(notes(rig.hud).contains(Self.note))
        }
    }

    enum DownloadExcluded: CaseIterable, Sendable { case installed, notSlow, unusable }

    @Test(arguments: DownloadExcluded.allCases)
    func skipsDownloadingWhenNotEligible(excluded: DownloadExcluded) async {
        let prepared = Prepared()
        let selected = excluded == .notSlow ? "parakeet-ultra" : "whisper"
        let engine = Engine(selected, "Selected", prepared: prepared)
        let apple = apple(prepared)
        apple.loadsWithoutDownload = excluded == .installed
        let rig = rig([engine, apple], prepared: prepared, appleUsable: excluded != .unusable)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        apple.onDownload = { Issue.record("Stand-in download requested for \(excluded)") }

        rig.controller.preloadActiveEngineIfNeeded()
        if excluded == .notSlow {
            await dictate(rig)
            #expect(apple.checks == 0)
        } else {
            #expect(await waitFor { apple.checks == 1 && rig.controller.preparingEngineId == nil })
        }
        #expect(apple.downloads == 0)
    }

    @Test func aRequestParkedDuringATakeIsDroppedWhenTheSelectionMovesAway() async throws {
        let prepared = Prepared()
        let whisper = Engine("whisper", "Whisper", prepared: prepared)
        let parakeet = Engine("parakeet-ultra", "Parakeet", prepared: prepared)
        let apple = apple(prepared)
        apple.loadsWithoutDownload = false
        let rig = rig([whisper, parakeet, apple], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }

        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.preloadActiveEngineIfNeeded()
        #expect(await waitFor { apple.checks == 1 })
        try rig.provider.setActive("parakeet-ultra")
        rig.controller.cancel()
        #expect(await waitFor { !rig.controller.isBusy })
        #expect(await !waitFor(within: .milliseconds(300)) { apple.downloads > 0 })
    }

    @Test func standInDownloadWaitsForTheTakeInProgress() async {
        let prepared = Prepared()
        let whisper = Engine("whisper", "Whisper", prepared: prepared)
        let apple = apple(prepared)
        apple.loadsWithoutDownload = false
        let rig = rig([whisper, apple], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        apple.onDownload = { [weak controller = rig.controller] in #expect(controller?.isBusy == false) }

        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.preloadActiveEngineIfNeeded()
        #expect(await waitFor { apple.checks == 1 })
        #expect(rig.controller.isBusy)
        #expect(apple.downloads == 0)
        rig.controller.cancel()
        #expect(await waitFor { apple.downloads == 1 })
    }

    @Test func aTakeBeforeTheSelectedModelIsReadyIsTranscribedByAppleSpeech() async {
        let prepared = Prepared()
        let whisper = Engine("whisper", "Whisper", prepared: prepared)
        let parakeet = Engine("parakeet-ultra", "Parakeet", prepared: prepared)
        let apple = apple(prepared)
        let rig = rig([whisper, parakeet, apple], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }

        await dictate(rig)

        #expect(rig.inserted.all.first?.contains("Apple Speech") == true)
        #expect(whisper.transcribes == 0 && whisper.loads == 0)
        #expect(parakeet.loads == 0)
        #expect(notes(rig.hud).contains(Self.note))
        #expect(notice(rig.hud) == Self.note + ".")
        rig.controller.waitForHistoryWrites()
        #expect(rig.history.entries().first?.engine == "Apple Speech")
        #expect(await waitFor { apple.evictions == 1 })
    }

    @Test func aReadyModelTranscribesItsOwnTake() async {
        let prepared = Prepared()
        prepared.insert("whisper")
        let whisper = Engine("whisper", "Whisper", prepared: prepared)
        let apple = apple(prepared)
        let rig = rig([whisper, apple], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }

        await dictate(rig)

        #expect(whisper.transcribes == 1)
        #expect(apple.transcribes == 0 && apple.loads == 0)
        #expect(notes(rig.hud).isEmpty)
        #expect(notice(rig.hud) == nil)
        rig.controller.waitForHistoryWrites()
        #expect(rig.history.entries().first?.engine == "Whisper")
    }

    @Test func aTakeDuringThePreparationBorrowsAndTheNextOneUsesThePreparedModel() async {
        let prepared = Prepared()
        let release = Signal("whisper.firstLoad")
        let whisper = Engine("whisper", "Whisper", prepared: prepared, releaseFirstLoad: release)
        let apple = apple(prepared)
        let rig = rig([whisper, apple], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        var changes = 0
        rig.controller.onModelPreparationChange = { changes += 1 }

        rig.controller.preloadActiveEngineIfNeeded()
        #expect(rig.controller.preparingEngineId == "whisper")
        await dictate(rig)
        #expect(apple.transcribes == 1)
        #expect(whisper.transcribes == 0)
        #expect(await waitFor { apple.evictions == 1 })

        release.fire()
        #expect(await waitFor { rig.controller.preparingEngineId == nil })
        #expect(changes == 2)
        #expect(await waitFor { whisper.evictions == 1 })

        await dictate(rig)
        #expect(whisper.transcribes == 1)
        #expect(apple.transcribes == 1)
        #expect(rig.inserted.all.last?.contains("Whisper") == true)
    }

    @Test func theStandInChosenAtPressKeepsTheTakeWhenThePreparationEndsBeforeCommit() async {
        let prepared = Prepared()
        let release = Signal("whisper.firstLoad")
        let whisper = Engine("whisper", "Whisper", prepared: prepared, releaseFirstLoad: release)
        let apple = apple(prepared)
        let rig = rig([whisper, apple], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }

        rig.controller.preloadActiveEngineIfNeeded()
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        #expect(await waitFor { apple.loads == 1 })
        release.fire()
        #expect(await waitFor { rig.controller.preparingEngineId == nil })
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value

        #expect(apple.transcribes == 1)
        #expect(whisper.transcribes == 0)
        #expect(notice(rig.hud) == Self.note + ".")
    }

    @Test func aFailedPreparationOfACompleteInstallGoesToTheHealthCheckAndTakesKeepBorrowing() async {
        let prepared = Prepared()
        let whisper = Engine("whisper", "Whisper", prepared: prepared, failedLoads: 1)
        let apple = apple(prepared)
        let rig = rig([whisper, apple], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }

        rig.controller.preloadActiveEngineIfNeeded()
        #expect(await waitFor { rig.failures.preparations == ["whisper"] })
        #expect(rig.failures.loads == ["whisper"])
        #expect(rig.controller.preparingEngineId == nil)

        rig.controller.preloadActiveEngineIfNeeded()
        #expect(rig.controller.preparingEngineId == nil)
        await dictate(rig)
        #expect(apple.transcribes == 1)
        #expect(whisper.transcribes == 0)
        #expect(whisper.loads == 1)
    }

    @Test func aFailedReinstallIsNotAHealthFailure() async {
        let prepared = Prepared()
        let whisper = Engine("whisper", "Whisper", prepared: prepared, failedLoads: 1)
        whisper.installComplete = false
        let rig = rig([whisper], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }

        rig.controller.preloadActiveEngineIfNeeded()
        #expect(await waitFor { rig.failures.loads == ["whisper"] })
        #expect(rig.controller.preparingEngineId == nil)
        #expect(rig.failures.preparations.isEmpty)
    }

    @Test func aStandInWhoseLoadFailsHandsTheTakeToThePreparingModel() async {
        let prepared = Prepared()
        let release = Signal("whisper.firstLoad")
        let whisper = Engine("whisper", "Whisper", prepared: prepared, releaseFirstLoad: release)
        let apple = apple(prepared, failedLoads: 99)
        let rig = rig([whisper, apple], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        rig.controller.loadingModelHUDDelayOverride = .milliseconds(1)

        rig.controller.preloadActiveEngineIfNeeded()
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        #expect(await waitFor { waitLines(rig.hud).contains("Getting Whisper Large v3 ready…") })
        #expect(rig.failures.loads == ["apple"])
        release.fire()
        await rig.controller.dictationTask?.value

        #expect(whisper.transcribes == 1)
        #expect(rig.inserted.all.map { $0.trimmingCharacters(in: .whitespaces) } == ["words from Whisper"])
        #expect(notice(rig.hud) == nil)
        rig.controller.waitForHistoryWrites()
        #expect(rig.history.entries().first?.engine == "Whisper")
    }

    @Test(arguments: [false, true])
    func withNothingToBorrowTheTakeWaitsForThePreparationAndSaysSo(appleInstalled: Bool) async {
        let prepared = Prepared()
        let release = Signal("whisper.firstLoad")
        let whisper = Engine("whisper", "Whisper", prepared: prepared, releaseFirstLoad: release)
        let apple = apple(prepared)
        apple.loadsWithoutDownload = false
        let rig = rig(appleInstalled ? [whisper, apple] : [whisper], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        rig.controller.loadingModelHUDDelayOverride = .milliseconds(1)

        rig.controller.preloadActiveEngineIfNeeded()
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        #expect(await waitFor { waitLines(rig.hud).contains("Getting Whisper Large v3 ready…") })
        release.fire()
        await rig.controller.dictationTask?.value

        #expect(whisper.transcribes == 1)
        #expect(apple.loads == 0)
        #expect(rig.inserted.all.map { $0.trimmingCharacters(in: .whitespaces) } == ["words from Whisper"])
    }

    @Test func aTakeWaitingOnAPreparationThatFailsEndsAtOnceInsteadOfLoadingTheModelAgain() async {
        let prepared = Prepared()
        let release = Signal("whisper.firstLoad")
        let whisper = Engine("whisper", "Whisper", prepared: prepared, releaseFirstLoad: release, failedLoads: 1)
        let rig = rig([whisper], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        rig.controller.loadingModelHUDDelayOverride = .milliseconds(1)

        rig.controller.preloadActiveEngineIfNeeded()
        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.handleCommit()
        #expect(await waitFor { waitLines(rig.hud).contains("Getting Whisper Large v3 ready…") })
        release.fire()
        await rig.controller.dictationTask?.value

        #expect(errors(rig.hud) == ["Whisper Large v3 isn’t ready yet"])
        #expect(whisper.loads == 1)
        #expect(whisper.transcribes == 0)
        #expect(rig.inserted.all.isEmpty)
    }

    @Test(arguments: [false, true])
    func aTakeAfterAFailedPreparationNeverLoadsTheModelAgain(appleInstalled: Bool) async {
        let prepared = Prepared()
        let whisper = Engine("whisper", "Whisper", prepared: prepared, failedLoads: 1)
        let apple = apple(prepared)
        let rig = rig(appleInstalled ? [whisper, apple] : [whisper], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }

        rig.controller.preloadActiveEngineIfNeeded()
        #expect(await waitFor { rig.controller.preparingEngineId == nil && whisper.loads == 1 })
        await dictate(rig)

        #expect(whisper.loads == 1)
        #expect(whisper.transcribes == 0)
        if appleInstalled {
            #expect(apple.transcribes == 1)
            #expect(notes(rig.hud).contains("Using Apple Speech: Whisper Large v3 isn’t ready"))
        } else {
            #expect(errors(rig.hud) == ["Whisper Large v3 isn’t ready yet"])
            #expect(rig.inserted.all.isEmpty)
        }
    }

    @Test func aPreparationWaitsForTheTakeInProgress() async {
        let prepared = Prepared()
        let whisper = Engine("whisper", "Whisper", prepared: prepared)
        let apple = apple(prepared)
        let rig = rig([whisper, apple], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }

        rig.controller.handleStart()
        await rig.controller.captureBringUpTask?.value
        rig.controller.preloadActiveEngineIfNeeded()
        #expect(rig.controller.preparingEngineId == nil)
        #expect(whisper.loads == 0)
        rig.controller.handleCommit()
        await rig.controller.dictationTask?.value
        #expect(apple.transcribes == 1)
        #expect(await waitFor { prepared.contains("whisper") })
        #expect(await waitFor { rig.controller.preparingEngineId == nil })
    }

    enum ScriptedKind: CaseIterable, Sendable { case selected, transcript, otherModel }
    enum Preparation: CaseIterable, Sendable { case none, failedBefore, failsWhileWaiting }

    @Test(arguments: ScriptedKind.allCases, Preparation.allCases)
    func aScriptedTakeNeverBorrowsAppleSpeech(kind: ScriptedKind, preparation: Preparation) async throws {
        let prepared = Prepared()
        let release = preparation == .failsWhileWaiting ? Signal("whisper.firstLoad") : nil
        let whisper = Engine(
            "whisper", "Whisper", prepared: prepared, releaseFirstLoad: release, failedLoads: preparation == .none ? 0 : 1)
        let parakeet = Engine("parakeet-ultra", "Parakeet", prepared: prepared)
        let apple = apple(prepared)
        let rig = rig([whisper, parakeet, apple], prepared: prepared)
        defer { try? FileManager.default.removeItem(at: rig.supportDir) }
        rig.controller.loadingModelHUDDelayOverride = .milliseconds(1)
        if preparation != .none {
            rig.controller.preloadActiveEngineIfNeeded()
            #expect(rig.controller.preparingEngineId == "whisper")
        }
        if preparation == .failedBefore {
            #expect(await waitFor { rig.controller.preparingEngineId == nil && whisper.loads == 1 })
        }
        switch kind {
        case .selected: break
        case .transcript: rig.controller.engineForTake = { ScriptedEngine(base: $0.active, transcript: "scripted words") }
        case .otherModel:
            try rig.provider.setActive("parakeet-ultra")
            rig.controller.engineForTake = { $0.engine("whisper")! }
        }

        let id = try #require(rig.controller.pressForScriptedTake(modeId: "plain-dictation", dryRun: false))
        await rig.controller.captureBringUpTask?.value
        rig.controller.releaseForScriptedTake(id)
        if let release {
            #expect(await waitFor { waitLines(rig.hud).contains("Getting Whisper Large v3 ready…") })
            release.fire()
        }
        await rig.controller.finishScriptedTake(id)

        #expect(apple.loads == 0 && apple.transcribes == 0)
        if preparation == .none {
            let expected = kind == .transcript ? "scripted words" : "words from Whisper"
            #expect(rig.inserted.all.map { $0.trimmingCharacters(in: .whitespaces) } == [expected])
        } else {
            #expect(errors(rig.hud) == ["Whisper Large v3 isn’t ready yet"])
            #expect(whisper.loads == 1)
            #expect(rig.inserted.all.isEmpty)
        }
    }
}
