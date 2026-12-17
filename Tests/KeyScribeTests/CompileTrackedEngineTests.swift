import Foundation
import KeyScribeKit
import Synchronization
import Testing
@testable import KeyScribeApp

struct CompileTrackedEngineTests {
    enum Load: CaseIterable, Sendable { case runtime, install, wav, samples }

    @Test(arguments: Load.allCases)
    func serializedLoadsRecordTheirCompiles(load: Load) async throws {
        let fixture = try CoreMLCompileCacheTests.Fixture()
        defer { fixture.clean() }
        let base = Engine(fixture: fixture)
        try fixture.makeModel(base.install)
        let engine = SerializedEngine(CompileTrackedEngine(
            base: base, installDirs: [base.install], route: 1, cache: fixture.cache))

        #expect(engine.id == base.id)
        #expect(engine.displayName == base.displayName)
        #expect(engine.captureSampleRate == base.captureSampleRate)
        #expect(engine.supportsRecognitionBias == base.supportsRecognitionBias)
        #expect(engine.supportsSampleInput == base.supportsSampleInput)
        #expect(engine.benefitsFromWarmupClip == base.benefitsFromWarmupClip)
        #expect(engine.installDirNames == base.installDirNames)
        #expect(engine.verifyInstalled(in: fixture.root) == true)
        #expect(engine.verifyInstalled(in: base.install) == false)
        await engine.prepareForDictation()

        switch load {
        case .runtime:
            try await engine.loadIfNeeded()
        case .install:
            let progress = Mutex<[ModelLoadProgress]>([])
            try await engine.load { update in progress.withLock { $0.append(update) } }
            #expect(progress.withLock { $0.map(\.phase) } == ["Compiled"])
            #expect(progress.withLock { $0.map(\.fraction) } == [1])
        case .wav:
            #expect(try await engine.transcribe(wavURL: fixture.model("audio.wav"), biasTerms: ["term"]) == "audio.wav:term")
        case .samples:
            #expect(try await engine.transcribe(samples: [0.5], sampleRate: 24000, biasTerms: ["term"]) == "[0.5]:24000:term")
        }
        #expect(fixture.cache.isCompiled(key: base.id, installDirs: [base.install], route: 1) == true)
        await engine.evict()
        #expect(base.events.withLock { $0 } == ["prepare", load == .install ? "install" : "runtime", "evict"])
        let entry = try #require(fixture.ledger().entries.first)
        #expect(entry.key == engine.id)
        #expect(entry.installDirs == [base.install.path])
        #expect(entry.route == 1)
        #expect(entry.paths == [CoreMLCompileCacheTests.Fixture.bundlePath(load == .install ? "B" : "A")])
        try #require(await waitFor { fixture.isReconciled() })
    }

    private final class Installing: SpeechEngine {
        let id = "installing"
        let displayName = "Installing"
        let supportsRecognitionBias = false
        let complete = Mutex(false)
        func verifyInstalled(in modelsDir: URL) -> Bool? { complete.withLock { $0 } }
        func loadIfNeeded() async throws {}
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String { "" }
        func evict() async {}
    }

    @Test func theOlderInstallIsRemovedOnlyAfterALoadOfTheCompleteNewOne() async throws {
        let models = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: models) }
        let older = models.appendingPathComponent("older", isDirectory: true)
        try FileManager.default.createDirectory(at: older, withIntermediateDirectories: true)
        let base = Installing()
        let engine = CompileTrackedEngine(
            base: base, installDirs: [], route: 1, cache: CoreMLCompileCache(root: nil, osBuild: ""),
            modelsDir: models, supersededDirs: [older])

        try await engine.loadIfNeeded()
        #expect(FileManager.default.fileExists(atPath: older.path))
        base.complete.withLock { $0 = true }
        try await engine.load(progress: nil)
        #expect(!FileManager.default.fileExists(atPath: older.path))
    }

    @Test func benchmarkArmKeepsItsSharedCompiledBundle() async throws {
        let fixture = try CoreMLCompileCacheTests.Fixture()
        defer { fixture.clean() }
        let catalog = try #require(SpeechModelCatalog.entry(for: "cohere-transcribe-2"))
        let base = Engine(fixture: fixture, id: "cohere-transcribe-2@en")
        try fixture.makeModel(base.install)
        let engine = EngineRegistry.wrapped(base, modelsDir: fixture.root, entry: catalog, cache: fixture.cache)

        try await engine.loadIfNeeded()
        #expect(engine.id == base.id)
        let ledger = try fixture.ledger()
        let entry = try #require(ledger.entries.first)
        #expect(entry.key == catalog.id)
        #expect(entry.route == catalog.computeRoute)
        #expect(entry.paths == [CoreMLCompileCacheTests.Fixture.bundlePath("A")])

        await fixture.cache.reconcile()
        #expect(try fixture.hashes() == [CoreMLCompileCacheTests.Fixture.hash("A")])
        #expect(try fixture.ledger().entries == ledger.entries)
    }

    @Test func registryBuildsOnlyRequestedArmsWithInstalledBases() throws {
        let fixture = try CoreMLCompileCacheTests.Fixture()
        defer { fixture.clean() }
        let arms = EngineRegistry.benchmarkArms(
            modelsDir: fixture.root,
            requested: ["cohere-transcribe-2@en", "cohere-transcribe-2-nano@en", "whisper", "whisper@unknown"],
            installed: ["cohere-transcribe-2", "whisper"])
        #expect(arms.map(\.id) == ["cohere-transcribe-2@en"])
    }

    private final class Engine: SpeechEngine {
        let fixture: CoreMLCompileCacheTests.Fixture
        let events = Mutex<[String]>([])
        let id: String
        let displayName = "Test engine"
        let captureSampleRate = 24000
        let supportsRecognitionBias = true
        let supportsSampleInput = true
        let benefitsFromWarmupClip = false
        let installDirNames = ["engine-install"]
        var install: URL { fixture.model(installDirNames[0]) }

        init(fixture: CoreMLCompileCacheTests.Fixture, id: String = "test-engine") {
            self.fixture = fixture
            self.id = id
        }

        func verifyInstalled(in modelsDir: URL) -> Bool? { modelsDir == fixture.root }
        func prepareForDictation() async { events.withLock { $0.append("prepare") } }
        func evict() async { events.withLock { $0.append("evict") } }
        func loadIfNeeded() async throws {
            events.withLock { $0.append("runtime") }
            try fixture.makeBundle("A")
        }
        func load(progress: (@Sendable (ModelLoadProgress) -> Void)?) async throws {
            events.withLock { $0.append("install") }
            try fixture.makeBundle("B")
            progress?(ModelLoadProgress(phase: "Compiled", fraction: 1))
        }
        func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String {
            "\(wavURL.lastPathComponent):\(biasTerms.joined())"
        }
        func transcribe(samples: [Float], sampleRate: Int, biasTerms: [String]) async throws -> String {
            "\(samples):\(sampleRate):\(biasTerms.joined())"
        }
    }
}
