import Foundation
import KeyScribeKit

struct CompileTrackedEngine: SpeechEngine {
    let base: any SpeechEngine
    let installDirs: [URL]
    let route: Int
    var cacheKey: String?
    var cache: CoreMLCompileCache = .shared
    var modelsDir: URL?
    var supersededDirs: [URL] = []

    var id: String { base.id }
    var displayName: String { base.displayName }
    var supportsRecognitionBias: Bool { base.supportsRecognitionBias }
    var captureSampleRate: Int { base.captureSampleRate }
    var supportsSampleInput: Bool { base.supportsSampleInput }
    var benefitsFromWarmupClip: Bool { base.benefitsFromWarmupClip }
    var installDirNames: [String] { base.installDirNames }
    var loadsWithoutDownload: Bool { base.loadsWithoutDownload }
    func checkLoadsWithoutDownload() async { await base.checkLoadsWithoutDownload() }
    func downloadIfMissing() async { await base.downloadIfMissing() }
    func verifyInstalled(in modelsDir: URL) -> Bool? { base.verifyInstalled(in: modelsDir) }

    func loadIfNeeded() async throws {
        try await cache.window(key: cacheKey ?? base.id, installDirs: installDirs, route: route) { [base] in
            try await base.loadIfNeeded()
        }
        retireSupersededInstall()
    }

    func load(progress: (@Sendable (ModelLoadProgress) -> Void)?) async throws {
        try await cache.window(key: cacheKey ?? base.id, installDirs: installDirs, route: route) { [base] in
            try await base.load(progress: progress)
        }
        retireSupersededInstall()
    }

    private func retireSupersededInstall() {
        guard let modelsDir, !supersededDirs.isEmpty, base.verifyInstalled(in: modelsDir) == true else { return }
        for dir in supersededDirs where FileManager.default.fileExists(atPath: dir.path) {
            do {
                try FileManager.default.removeItem(at: dir)
                Log.models.notice("removed the older install of \(base.id, privacy: .public): \(dir.lastPathComponent, privacy: .public)")
            } catch {
                Log.models.error("could not remove the older install of \(base.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String {
        try await base.transcribe(wavURL: wavURL, biasTerms: biasTerms)
    }

    func transcribe(samples: [Float], sampleRate: Int, biasTerms: [String]) async throws -> String {
        try await base.transcribe(samples: samples, sampleRate: sampleRate, biasTerms: biasTerms)
    }

    func evict() async { await base.evict() }

    func prepareForDictation() async { await base.prepareForDictation() }
}
