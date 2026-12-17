import CoreML
import FluidAudio
import Foundation
import KeyScribeKit

struct CohereModelProfile: Sendable {
    let id: String
    let displayName: String
    let model: CohereAsrConfig.Model
    let revision: String
    let benefitsFromWarmupClip: Bool

    static let nano = CohereModelProfile(
        id: "cohere-transcribe-2-nano", displayName: "Cohere Transcribe 2 Nano",
        model: .transcribe2Nano, revision: "79acae34e5ca9a7f6c21615788db8fd67305423e", benefitsFromWarmupClip: false)
    static let large = CohereModelProfile(
        id: "cohere-transcribe-2", displayName: "Cohere Transcribe 2",
        model: .transcribe2, revision: "3f6bb6d6f043ce1b3f642a1e879f3aea01ece01c", benefitsFromWarmupClip: true)

    static func applyRevisionPins() {
        for profile in [nano, large] {
            ModelRegistry.revisionOverrides[profile.model.repo.remotePath] = profile.revision
        }
    }
}

actor CohereEngine: SpeechEngine {
    nonisolated let id: String
    nonisolated var displayName: String { profile.displayName }
    nonisolated var benefitsFromWarmupClip: Bool { profile.benefitsFromWarmupClip }
    nonisolated let supportsRecognitionBias = false
    nonisolated let supportsSampleInput = true
    nonisolated static let encoderComputeUnits: MLComputeUnits = .cpuAndNeuralEngine
    nonisolated static let decoderComputeUnits: MLComputeUnits = .cpuAndNeuralEngine
    nonisolated static let alignmentComputeUnits: MLComputeUnits = .cpuOnly

    nonisolated var installDirNames: [String] {
        [String(profile.model.repo.folderName.prefix { $0 != "/" })]
    }

    private static let requiredFiles: Set<String> = [
        ModelNames.CohereTranscribe.encoderV3CompiledFile,
        ModelNames.CohereTranscribe.decoderCacheExternalV4CompiledFile,
        ModelNames.CohereTranscribe.vocab,
    ]

    private let profile: CohereModelProfile
    private let modelsDir: URL
    private let language: CohereAsrConfig.Language?
    private var loaded: (models: CoherePipeline.LoadedModels, pipeline: CoherePipeline)?

    init(profile: CohereModelProfile, modelsDir: URL, id: String? = nil, language: CohereAsrConfig.Language? = nil) {
        self.id = id ?? profile.id
        self.profile = profile
        self.modelsDir = modelsDir
        self.language = language
    }

    nonisolated func verifyInstalled(in modelsDir: URL) -> Bool? {
        Self.isComplete(at: modelsDir.appendingPathComponent(profile.model.repo.folderName, isDirectory: true), revision: profile.revision)
    }

    private static func isComplete(at target: URL, revision: String) -> Bool {
        let marker = try? String(contentsOf: target.appendingPathComponent(".fluidaudio-revision"), encoding: .utf8)
        guard marker?.trimmingCharacters(in: .whitespacesAndNewlines) == revision,
            requiredFiles.allSatisfy({ name in
                let file = target.appendingPathComponent(name)
                return name.hasSuffix(".mlmodelc") ? isLoadableBundle(file) : isNonEmptyFile(file)
            }), let files = FileManager.default.enumerator(at: target, includingPropertiesForKeys: nil) else {
            return false
        }
        return !files.contains { ($0 as? URL)?.pathExtension == "partial" }
    }

    private static func isLoadableBundle(_ bundle: URL) -> Bool {
        guard isNonEmptyFile(bundle.appendingPathComponent("coremldata.bin")),
            let program = try? String(contentsOf: bundle.appendingPathComponent("model.mil"), encoding: .utf8),
            program.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("}")
        else { return false }
        return program.components(separatedBy: "@model_path/").dropFirst().allSatisfy { reference in
            guard let path = reference.split(separator: "\"", maxSplits: 1).first.map(String.init) else { return false }
            return isNonEmptyFile(bundle.appendingPathComponent(path))
        }
    }

    private static func isNonEmptyFile(_ url: URL) -> Bool {
        let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
    }

    func loadIfNeeded() async throws {
        try await ensureLoaded(progress: nil, allowDownload: false)
    }

    func load(progress: (@Sendable (ModelLoadProgress) -> Void)?) async throws {
        try await ensureLoaded(progress: progress, allowDownload: true)
        progress?(.init(phase: "Ready", fraction: 1))
    }

    private func ensureLoaded(
        progress: (@Sendable (ModelLoadProgress) -> Void)?, allowDownload: Bool
    ) async throws {
        guard loaded == nil else { return }
        let profile = self.profile
        let target = modelsDir.appendingPathComponent(profile.model.repo.folderName, isDirectory: true)
        let compile: @Sendable () async throws -> CoherePipeline.LoadedModels = {
            progress?(.init(phase: "Compiling speech model…", fraction: 0.95))
            return try await CoherePipeline.loadModels(
                encoderDir: target, decoderDir: target, vocabDir: target, model: profile.model,
                encoderComputeUnits: Self.encoderComputeUnits, decoderComputeUnits: Self.decoderComputeUnits,
                wordTimestamps: false, alignmentComputeUnits: Self.alignmentComputeUnits)
        }
        let models: CoherePipeline.LoadedModels
        if allowDownload {
            var handler: ProgressHandler?
            if let progress {
                handler = { snapshot in
                    progress(.init(phase: "Downloading speech model…", fraction: min(snapshot.fractionCompleted * 2, 1) * 0.9))
                }
            }
            models = try await ModelHub.loadWithRecovery(
                profile.model.repo, directory: modelsDir, requiredFiles: Self.requiredFiles, progressHandler: handler,
                load: compile)
        } else {
            guard verifyInstalled(in: modelsDir) == true else { throw EngineError.notInitialized }
            models = try await compile()
        }
        loaded = (models, CoherePipeline())
    }

    func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String {
        let samples = try AudioDecoder.pcmMono(wavURL, sampleRate: captureSampleRate)
        return try await transcribe(samples: samples, sampleRate: captureSampleRate, biasTerms: biasTerms)
    }

    func transcribe(samples: [Float], sampleRate: Int, biasTerms: [String]) async throws -> String {
        try await loadIfNeeded()
        guard let loaded else { throw EngineError.notInitialized }
        let result = try await loaded.pipeline.transcribeLong(
            audio: samples, models: loaded.models, language: language, transcriptMode: .verbatim)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func evict() async {
        loaded = nil
    }
}
