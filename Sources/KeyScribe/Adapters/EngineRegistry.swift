import Foundation
import Synchronization
import KeyScribeKit

// Single source of truth pairing each catalog entry with how to construct its adapter. The provider,
// the download path, install reconcile/delete, and the benchmark all build their engine lists from
// here, so adding an engine is one catalog entry + one `construct` case — never six scattered edits.
enum EngineRegistry {
    // Catalog entries available on this OS — the single list the model pickers (first run, Settings)
    // derive from, so an engine that cannot run here is never offered, not just unconstructable.
    static var availableCatalog: [SpeechModelInfo] {
        SpeechModelCatalog.all.filter { isAvailable($0.id) }
    }

    // The Apple Speech engine is built on SpeechAnalyzer, which exists only on
    // macOS 26+. On older systems, or once the Mac's language proves outside what it covers, it is absent
    // from the catalog the UI and download path derive from.
    static func isAvailable(_ id: String) -> Bool {
        if id == "apple" {
            if #available(macOS 26, *) { return !appleSpeechLanguageUncovered.withLock { $0 } } else { return false }
        }
        return true
    }

    private static let appleSpeechLanguageUncovered = Mutex(false)

    @MainActor static func withdrawAppleSpeechIfLanguageUncovered() async -> Bool {
        guard #available(macOS 26, *), !(await AppleEngine.coversLanguage()) else { return false }
        appleSpeechLanguageUncovered.withLock { $0 = true }
        return true
    }

    // Every engine the app loads/transcribes/evicts is wrapped in SerializedEngine so concurrent
    // load/evict (Settings/first-run download, launch preload, self-test, memory pressure) can't
    // data-race the SDK handle or tear it down under a live transcribe (engines-models.md §1.1, §1.4).
    // The unwrapped `engine(_:)` below stays for install-only queries, which touch no SDK state.
    static func makeAll(modelsDir: URL) -> [any SpeechEngine] {
        availableCatalog.map { entry in
            wrapped(construct(entry.id, modelsDir), modelsDir: modelsDir, entry: entry)
        }
    }

    static func benchmarkArms(modelsDir: URL, requested: Set<String>, installed: Set<String>) -> [any SpeechEngine] {
        requested.sorted().compactMap { id in
            let baseId = String(id.prefix { $0 != "@" })
            guard installed.contains(baseId), let entry = SpeechModelCatalog.entry(for: baseId) else { return nil }
            let engine: any SpeechEngine
            switch id {
            case "qwen3-asr-0.6b@en":
                engine = Qwen3ASREngine(profile: .small, modelsDir: modelsDir, id: id, language: "English")
            case "qwen3-asr-1.7b@en":
                engine = Qwen3ASREngine(profile: .large, modelsDir: modelsDir, id: id, language: "English")
            case "cohere-transcribe-2@en":
                engine = CohereEngine(profile: .large, modelsDir: modelsDir, id: id, language: .english)
            case "cohere-transcribe-2-nano@en":
                engine = CohereEngine(profile: .nano, modelsDir: modelsDir, id: id, language: .english)
            case "whisper@no-fallback":
                engine = WhisperEngine(profile: .largeV3, modelsDir: modelsDir, id: id, temperatureFallbackCount: 0)
            default:
                return nil
            }
            return wrapped(engine, modelsDir: modelsDir, entry: entry)
        }
    }

    static func wrapped(
        _ engine: any SpeechEngine, modelsDir: URL, entry: SpeechModelInfo, cache: CoreMLCompileCache = .shared
    ) -> any SpeechEngine {
        let dirs = engine.installDirNames.map { modelsDir.appendingPathComponent($0, isDirectory: true) }
        return SerializedEngine(CompileTrackedEngine(
            base: engine, installDirs: dirs, route: entry.computeRoute, cacheKey: entry.id, cache: cache,
            modelsDir: modelsDir,
            supersededDirs: entry.supersededInstallDirs.map { modelsDir.appendingPathComponent($0, isDirectory: true) }))
    }

    static func modelStatus(_ id: String) async -> String? {
        guard id == "apple", #available(macOS 26, *) else { return nil }
        return await AppleEngine.statusText()
    }

    static func engine(_ id: String, modelsDir: URL) -> (any SpeechEngine)? {
        availableCatalog.first { $0.id == id }.map { construct($0.id, modelsDir) }
    }

    // Launch builds its provider from this, so a saved id this OS cannot construct (retired, or Apple Speech
    // below macOS 26) must resolve to one it can rather than reach the provider's crash path.
    static func launchEngineId(saved: String, installed: Set<String>, failed: Set<String>) -> String {
        var set = SpeechModelSet(catalog: availableCatalog, installed: installed, activeId: saved, failed: failed)
        set.replaceUnknownActive()
        return set.activeId
    }

    // The one place per-engine construction lives: maps a catalog id to its adapter. Keyed off the
    // catalog (the metadata SSOT) so ids can't drift.
    private static func construct(_ id: String, _ modelsDir: URL) -> any SpeechEngine {
        switch id {
        case "parakeet": return ParakeetEngine(profile: .tdtV3, modelsDir: modelsDir)
        case "parakeet-unified-en": return ParakeetUnifiedEngine(modelsDir: modelsDir)
        case "parakeet-ultra": return ParakeetEngine(profile: .ultra, modelsDir: modelsDir)
        case "parakeet-tdt-ctc-110m": return ParakeetEngine(profile: .tdtCtc110m, modelsDir: modelsDir)
        case "whisper": return WhisperEngine(profile: .largeV3, modelsDir: modelsDir)
        case "whisper-small-en": return WhisperEngine(profile: .smallEnglish, modelsDir: modelsDir)
        case "apple":
            if #available(macOS 26, *) { return AppleEngine() }
            fatalError("EngineRegistry: Apple Speech engine requires macOS 26")
        case "qwen3-asr-0.6b": return Qwen3ASREngine(profile: .small, modelsDir: modelsDir)
        case "qwen3-asr-1.7b": return Qwen3ASREngine(profile: .large, modelsDir: modelsDir)
        case "cohere-transcribe-2-nano": return CohereEngine(profile: .nano, modelsDir: modelsDir)
        case "cohere-transcribe-2": return CohereEngine(profile: .large, modelsDir: modelsDir)
        default: fatalError("EngineRegistry: no constructor for engine id '\(id)'")
        }
    }
}
