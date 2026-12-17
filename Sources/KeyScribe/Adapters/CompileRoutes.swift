import Foundation
import KeyScribeKit

enum CompileRoutes {
    static let outsideCatalog: [String: Int] = [
        KokoroVoice.compileKey: KokoroVoice.computeRoute,
        VADModel.compileKey: VADModel.computeRoute,
    ]

    static func current(for key: String) -> Int {
        SpeechModelCatalog.entry(for: key)?.computeRoute ?? outsideCatalog[key] ?? 1
    }
}

enum ModelReadiness {
    static func isReady(
        _ engine: any SpeechEngine, modelsDir: URL = KeyScribePaths.modelsDir, cache: CoreMLCompileCache = .shared
    ) -> Bool? {
        if engine.isResident { return true }
        guard let info = SpeechModelCatalog.entry(for: engine.id), info.kind.compilesCoreMLModels else { return true }
        let dirs = engine.installDirNames.map { modelsDir.appendingPathComponent($0, isDirectory: true) }
        return cache.isCompiled(key: engine.id, installDirs: dirs, route: CompileRoutes.current(for: engine.id))
    }
}
