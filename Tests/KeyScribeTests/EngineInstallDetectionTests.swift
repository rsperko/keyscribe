import XCTest
import AudioCommon
import FluidAudio
@testable import KeyScribeApp
import KeyScribeKit

// Guards the on-disk install detection that reconcile (adopt a completed-but-unmarked model instead
// of deleting it) and the offline cold-load gate both depend on.
final class EngineInstallDetectionTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keyscribe-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private static let whisperBundles = ["MelSpectrogram", "AudioEncoder", "TextDecoder"]

    private func variantDir(_ installDir: String, _ variant: String) -> URL {
        dir.appendingPathComponent("\(installDir)/models/argmaxinc/whisperkit-coreml/\(variant)", isDirectory: true)
    }

    private func writeBundles(_ names: [String], into folder: URL) throws {
        for name in names {
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent("\(name).mlmodelc", isDirectory: true),
                withIntermediateDirectories: true)
        }
    }

    private func writeTokenizer(installDir: String, repo: String) throws {
        let folder = dir.appendingPathComponent("\(installDir)/models/\(repo)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("tokenizer.json"))
    }

    func testWhisperUnverifiedWhenAbsent() {
        let engine = WhisperEngine(profile: .largeV3, modelsDir: dir)
        XCTAssertEqual(engine.verifyInstalled(in: dir), false)
    }

    func testWhisperVerifiedWhenAllRequiredBundlesPresent() throws {
        try writeBundles(Self.whisperBundles,
            into: variantDir("whisper-large-v3", "openai_whisper-large-v3-v20240930_626MB"))
        try writeTokenizer(installDir: "whisper-large-v3", repo: "openai/whisper-large-v3")
        XCTAssertEqual(WhisperEngine(profile: .largeV3, modelsDir: dir).verifyInstalled(in: dir), true)
    }

    func testWhisperUnverifiedWhenCacheIsPartial() throws {
        try writeBundles(["AudioEncoder"],
            into: variantDir("whisper-large-v3", "openai_whisper-large-v3-v20240930_626MB"))
        XCTAssertEqual(WhisperEngine(profile: .largeV3, modelsDir: dir).verifyInstalled(in: dir), false)
    }

    func testWhisperUnverifiedWhenTokenizerMissing() throws {
        try writeBundles(Self.whisperBundles,
            into: variantDir("whisper-large-v3", "openai_whisper-large-v3-v20240930_626MB"))
        XCTAssertEqual(WhisperEngine(profile: .largeV3, modelsDir: dir).verifyInstalled(in: dir), false)
    }

    func testAnOlderWhisperInstallIsKeptAndAwaitsItsReinstall() throws {
        let engine = try XCTUnwrap(EngineRegistry.engine("whisper", modelsDir: dir))
        let info = try XCTUnwrap(SpeechModelCatalog.entry(for: "whisper"))
        try writeBundles(Self.whisperBundles, into: variantDir("whisper", "openai_whisper-large-v3-v20240930_turbo_632MB"))
        try writeTokenizer(installDir: "whisper", repo: "openai/whisper-large-v3")

        XCTAssertEqual(engine.installDirNames, ["whisper-large-v3"])
        XCTAssertEqual(info.supersededInstallDirs, ["whisper"])
        XCTAssertEqual(engine.verifyInstalled(in: dir), false)
        let dirsOnDisk: Set<String> = ["whisper", "whisper-large-v3"]
        let awaiting = ModelMaintenance.awaitingReinstall(
            catalog: [info], completeIds: [], dirsOnDisk: dirsOnDisk, selectedId: engine.id)
        XCTAssertEqual(awaiting, [engine.id])
        let plan = ModelMaintenance.reconcile(
            knownIds: [engine.id], owned: [engine.id: engine.installDirNames], completeIds: awaiting,
            dirsOnDisk: dirsOnDisk, markedIds: [engine.id])
        XCTAssertEqual(plan.installed, [engine.id])
        XCTAssertEqual(plan.removeDirs, [])
        XCTAssertEqual(ModelMaintenance.supersededDirsToRemove(
            catalog: [info], completeIds: [], markedIds: [engine.id], awaitingIds: awaiting, dirsOnDisk: dirsOnDisk,
            ownedDirs: Set(engine.installDirNames)), [])

        let unselected = ModelMaintenance.awaitingReinstall(
            catalog: [info], completeIds: [], dirsOnDisk: dirsOnDisk, selectedId: "parakeet")
        XCTAssertEqual(unselected, [])
        XCTAssertEqual(ModelMaintenance.reconcile(
            knownIds: [engine.id], owned: [engine.id: engine.installDirNames], completeIds: unselected,
            dirsOnDisk: dirsOnDisk, markedIds: [engine.id]).installed, [])
        XCTAssertEqual(ModelMaintenance.supersededDirsToRemove(
            catalog: [info], completeIds: [], markedIds: [engine.id], awaitingIds: unselected, dirsOnDisk: dirsOnDisk,
            ownedDirs: Set(engine.installDirNames)), ["whisper"])
    }

    func testWhisperVariantsAreIsolated() throws {
        try writeBundles(Self.whisperBundles, into: variantDir("whisper-small-en", "openai_whisper-small.en_217MB"))
        try writeTokenizer(installDir: "whisper-small-en", repo: "openai/whisper-small.en")
        XCTAssertEqual(WhisperEngine(profile: .smallEnglish, modelsDir: dir).verifyInstalled(in: dir), true)
        XCTAssertEqual(WhisperEngine(profile: .largeV3, modelsDir: dir).verifyInstalled(in: dir), false)
    }

    func testQwenUnverifiedWhenAbsent() {
        let engine = Qwen3ASREngine(profile: .large, modelsDir: dir)
        XCTAssertEqual(engine.verifyInstalled(in: dir), false)
    }

    func testQwenVerifyInstalledDoesNotCreateAbsentCacheDirectory() {
        let engine = Qwen3ASREngine(profile: .large, modelsDir: dir)
        XCTAssertEqual(engine.verifyInstalled(in: dir), false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("qwen3-asr-1.7b").path))
    }

    private func writeFiles(_ names: [String], into folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names { try Data().write(to: folder.appendingPathComponent(name)) }
    }

    private func writeNonEmptyFiles(_ names: [String], into folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
    }

    private func writeCompiledBundle(_ bundle: URL) throws {
        try writeNonEmptyFiles(["coremldata.bin"], into: bundle)
        try writeNonEmptyFiles(["weight.bin"], into: bundle.appendingPathComponent("weights", isDirectory: true))
        try Data("program(1.0)\n{\n  w = const(\"@model_path/weights/weight.bin\")\n}\n".utf8)
            .write(to: bundle.appendingPathComponent("model.mil"))
    }

    private func qwenCacheDir(profile: Qwen3ModelProfile) throws -> URL {
        return try HuggingFaceDownloader.getCacheDirectory(
            for: profile.modelId, basePath: dir.appendingPathComponent(profile.subdir, isDirectory: true))
    }

    func testQwenVerifiedWhenFullInstallPresent() throws {
        let cacheDir = try qwenCacheDir(profile: .large)
        try writeFiles(
            ["model.safetensors", "config.json", "vocab.json", "merges.txt", "tokenizer_config.json"],
            into: cacheDir)
        XCTAssertEqual(Qwen3ASREngine(profile: .large, modelsDir: dir).verifyInstalled(in: dir), true)
    }

    // A partial install that landed weights but not the tokenizer must NOT be adopted — loading it would
    // paste raw token IDs into the user's document.
    func testQwenUnverifiedWhenTokenizerMissing() throws {
        let cacheDir = try qwenCacheDir(profile: .large)
        try writeFiles(
            ["model.safetensors", "config.json", "merges.txt", "tokenizer_config.json"],
            into: cacheDir)
        XCTAssertEqual(Qwen3ASREngine(profile: .large, modelsDir: dir).verifyInstalled(in: dir), false)
    }

    func testQwenUnverifiedWhenTokenizerSidecarMissing() throws {
        let cacheDir = try qwenCacheDir(profile: .large)
        try writeFiles(["model.safetensors", "config.json", "vocab.json", "tokenizer_config.json"], into: cacheDir)
        XCTAssertEqual(Qwen3ASREngine(profile: .large, modelsDir: dir).verifyInstalled(in: dir), false)
    }

    func testQwenUnverifiedWhenWeightsMissing() throws {
        let cacheDir = try qwenCacheDir(profile: .large)
        try writeFiles(["config.json", "vocab.json", "merges.txt", "tokenizer_config.json"], into: cacheDir)
        XCTAssertEqual(Qwen3ASREngine(profile: .large, modelsDir: dir).verifyInstalled(in: dir), false)
    }

    func testCohereInstallRequiresBothCompiledModelsAndVocabWithoutStagingFiles() throws {
        let variants: [(CohereModelProfile, String, String)] = [
            (.nano, "cohere-transcribe-2.0-nano", "q8"),
            (.large, "cohere-transcribe-2.0", "f16"),
        ]
        for (profile, folder, precision) in variants {
            let engine = CohereEngine(profile: profile, modelsDir: dir)
            XCTAssertEqual(engine.installDirNames, [folder])
            let target = dir.appendingPathComponent("\(folder)/\(precision)", isDirectory: true)
            let encoder = target.appendingPathComponent("cohere_encoder_v3.mlmodelc", isDirectory: true)
            let decoder = target.appendingPathComponent("cohere_decoder_cache_external_v4.mlmodelc", isDirectory: true)
            let marker = target.appendingPathComponent(".fluidaudio-revision")
            try writeCompiledBundle(encoder)
            try writeNonEmptyFiles(["vocab.json"], into: target)
            try Data(profile.revision.utf8).write(to: marker)
            XCTAssertEqual(engine.verifyInstalled(in: dir), false)

            try writeCompiledBundle(decoder)
            XCTAssertEqual(engine.verifyInstalled(in: dir), true)

            try Data("0000000000000000000000000000000000000000\n".utf8).write(to: marker)
            XCTAssertEqual(engine.verifyInstalled(in: dir), false)
            try FileManager.default.removeItem(at: marker)
            XCTAssertEqual(engine.verifyInstalled(in: dir), false)
            try Data("\(profile.revision)\n".utf8).write(to: marker)
            XCTAssertEqual(engine.verifyInstalled(in: dir), true)

            let program = decoder.appendingPathComponent("model.mil")
            let whole = try Data(contentsOf: program)
            try whole.dropLast(3).write(to: program)
            XCTAssertEqual(engine.verifyInstalled(in: dir), false)
            try whole.write(to: program)

            let weight = decoder.appendingPathComponent("weights/weight.bin")
            try Data().write(to: weight)
            XCTAssertEqual(engine.verifyInstalled(in: dir), false)
            try FileManager.default.removeItem(at: weight)
            XCTAssertEqual(engine.verifyInstalled(in: dir), false)
            try writeCompiledBundle(decoder)
            XCTAssertEqual(engine.verifyInstalled(in: dir), true)

            try writeNonEmptyFiles(["weight.bin.partial"], into: decoder.appendingPathComponent("weights", isDirectory: true))
            XCTAssertEqual(engine.verifyInstalled(in: dir), false)
            try FileManager.default.removeItem(at: decoder.appendingPathComponent("weights/weight.bin.partial"))

            try FileManager.default.removeItem(at: target.appendingPathComponent("vocab.json"))
            XCTAssertEqual(engine.verifyInstalled(in: dir), false)
        }
    }

    func testCohereDictationLoadOfADamagedInstallFailsWithoutRemovingIt() async throws {
        let engine = CohereEngine(profile: .nano, modelsDir: dir)
        let target = dir.appendingPathComponent("cohere-transcribe-2.0-nano/q8", isDirectory: true)
        for bundle in ["cohere_encoder_v3.mlmodelc", "cohere_decoder_cache_external_v4.mlmodelc"] {
            try writeCompiledBundle(target.appendingPathComponent(bundle, isDirectory: true))
        }
        try writeNonEmptyFiles(["vocab.json"], into: target)
        try Data(CohereModelProfile.nano.revision.utf8).write(to: target.appendingPathComponent(".fluidaudio-revision"))
        XCTAssertEqual(engine.verifyInstalled(in: dir), true)

        do {
            try await engine.loadIfNeeded()
            XCTFail("a damaged install loaded")
        } catch {}
        XCTAssertEqual(engine.verifyInstalled(in: dir), true)
    }

    func testCohereLanguageListMatchesTheModelsLanguages() {
        let codes = Set(CohereAsrConfig.Language.allCases.map(\.rawValue))
        for id in ["cohere-transcribe-2-nano", "cohere-transcribe-2"] {
            XCTAssertEqual(SpeechModelCatalog.entry(for: id).flatMap(\.languageCodes).map(Set.init), codes, id)
        }
    }

    func testCohereRevisionPinsUseRepositoryRemotePaths() {
        let previous = ModelRegistry.revisionOverrides
        defer { ModelRegistry.revisionOverrides = previous }
        CohereModelProfile.applyRevisionPins()
        XCTAssertEqual(
            ModelRegistry.revisionOverrides["FluidInference/cohere-transcribe-2.0-nano-coreml"],
            "79acae34e5ca9a7f6c21615788db8fd67305423e")
        XCTAssertEqual(
            ModelRegistry.revisionOverrides["FluidInference/cohere-transcribe-2.0-coreml"],
            "3f6bb6d6f043ce1b3f642a1e879f3aea01ece01c")
    }
}
