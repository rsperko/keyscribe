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
        let preparation = ModelPreparationStore(root: fixture.root, osBuild: "26A434")
        let engine = SerializedEngine(CompileTrackedEngine(
            base: base, installDirs: [base.install], route: 1, cache: fixture.cache, preparation: preparation))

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
        #expect(ModelPreparationStore(root: fixture.root, osBuild: "26A434").prepared()
            == [base.id: PreparedBuild(osBuild: "26A434", route: 1)])
        await engine.evict()
        #expect(base.events.withLock { $0 } == ["prepare", load == .install ? "install" : "runtime", "evict"])
        let entry = try #require(fixture.ledger().entries.first)
        #expect(entry.key == engine.id)
        #expect(entry.installDirs == [base.install.path])
        #expect(entry.route == 1)
        #expect(entry.paths == [CoreMLCompileCacheTests.Fixture.bundlePath(load == .install ? "B" : "A")])
        try #require(await waitFor { fixture.isReconciled() })
    }

    private final class Engine: SpeechEngine {
        let fixture: CoreMLCompileCacheTests.Fixture
        let events = Mutex<[String]>([])
        let id = "test-engine"
        let displayName = "Test engine"
        let captureSampleRate = 24000
        let supportsRecognitionBias = true
        let supportsSampleInput = true
        let benefitsFromWarmupClip = false
        let installDirNames = ["engine-install"]
        var install: URL { fixture.model(installDirNames[0]) }

        init(fixture: CoreMLCompileCacheTests.Fixture) { self.fixture = fixture }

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
