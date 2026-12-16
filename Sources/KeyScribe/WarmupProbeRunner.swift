import Foundation
import KeyScribeKit
import Synchronization

enum WarmupProbeRunner {
    static func run(only: Set<String>?) async {
        guard let clip = EngineKeeper.bundledWarmupClip else {
            print("warmup-probe: the warm-up clip is not in this bundle; run the built app.")
            return
        }
        let installed = InstalledEngineFilter.filter(
            EngineRegistry.makeAll(modelsDir: KeyScribePaths.modelsDir), failedIds: [])
        for id in (only ?? []).subtracting(installed.map(\.id)).sorted() {
            print("Skipping \(id): not installed.")
        }
        let engines = installed.filter { only?.contains($0.id) ?? true }
        guard !engines.isEmpty else { return }
        let idWidth = max("engine".count, engines.map { $0.id.count }.max() ?? 0)
        func padID(_ id: String) -> String { id.padding(toLength: idWidth, withPad: " ", startingAt: 0) }
        print("\(padID("engine"))  warmup-clip     load    first   second    third  self-test  errors")
        for engine in engines {
            await engine.evict()
            let warmup = engine.benefitsFromWarmupClip ? "yes" : "no "
            let prefix = "\(padID(engine.id))  \(warmup)        "
            let loadStart = ProcessInfo.processInfo.systemUptime
            do { try await engine.loadIfNeeded() } catch {
                print("\(prefix)        —        —        —        —  FAIL       load: \(detail(error))")
                continue
            }
            let load = ProcessInfo.processInfo.systemUptime - loadStart
            var runs: [String] = []
            var errors: [String] = []
            for run in 1...3 {
                let start = ProcessInfo.processInfo.systemUptime
                do {
                    _ = try await engine.transcribe(wavURL: clip, biasTerms: [])
                    runs.append(ms(ProcessInfo.processInfo.systemUptime - start))
                } catch {
                    runs.append("   ERROR")
                    errors.append("run \(run): \(detail(error))")
                }
            }
            let selfTestError = Mutex<String?>(nil)
            let passed = await ModelSelfTestRunner.verify(engine, clipURL: clip) { url, bias in
                do {
                    return try await engine.transcribe(wavURL: url, biasTerms: bias)
                } catch {
                    selfTestError.withLock { $0 = detail(error) }
                    throw error
                }
            }
            if passed == false, let error = selfTestError.withLock({ $0 }) {
                errors.append("self-test: \(error)")
            }
            let verdict = passed.map { $0 ? "PASS" : "FAIL" } ?? "SKIP"
            await engine.evict()
            print("\(prefix) \(ms(load)) \(runs.joined(separator: " "))  \(verdict)       \(errors.joined(separator: "; "))")
        }
    }

    private static func detail(_ error: Error) -> String {
        String(describing: error).split(whereSeparator: { $0.isNewline || $0 == "\t" }).joined(separator: " ")
    }

    private static func ms(_ seconds: Double) -> String { String(format: "%6.0fms", seconds * 1000) }
}
