import AVFoundation
import Foundation
import KeyScribeKit

// Drives every shipping SpeechEngine adapter over recorded clips and reports WER (biased vs unbiased),
// bias term recall, and RTF per engine — so accuracy and speed are measured on the exact code paths that
// ship (recognition bias is Qwen3 native context and Whisper prompt tokens; other engines ignore terms),
// not a re-implementation. Headless: reads wavs, never touches mic/insertion/TCC. Engines whose models
// aren't installed are skipped, so you control cost by installing only what you want to compare.
enum BenchmarkRunner {
    struct EngineResult {
        var status = "ok"
        var clips = 0
        var werUnbiased = 0.0
        var werBiased = 0.0
        var werNormalizedUnbiased = 0.0
        var werNormalizedBiased = 0.0
        var rtfSum = 0.0
        var termClips = 0
        var recallUnbiased = 0.0
        var recallBiased = 0.0
        var falseFiresUnbiased = 0.0
        var falseFiresBiased = 0.0
        var substFiresUnbiased = 0.0
        var substFiresBiased = 0.0
        var orthoFiresUnbiased = 0.0
        var orthoFiresBiased = 0.0
    }

    static func announceAppleModel(_ engines: [any SpeechEngine]) async {
        guard let apple = engines.first(where: { $0.id == "apple" }), #available(macOS 26, *) else { return }
        try? await apple.loadIfNeeded()
        FileHandle.standardError.write("· apple: \(await AppleEngine.statusText())\n".data(using: .utf8)!)
    }

    static func run(dir: URL, only: Set<String>? = nil, raw: Bool = false, fuzzy: Bool = false) async -> Bool {
        let verbose = ProcessInfo.processInfo.environment["KEYSCRIBE_BENCH_VERBOSE"] != nil
        let manifestURL = dir.appendingPathComponent("manifest.json")
        guard let manifest = try? BenchmarkManifest.load(from: manifestURL) else {
            print("error: could not read \(manifestURL.path)")
            return false
        }
        let installed = makeEngines(only: only)
        let unbuilt = (only ?? []).subtracting(installed.map(\.id)).sorted()
        for id in unbuilt {
            FileHandle.standardError.write(Data("Skipping \(id): not installed.\n".utf8))
        }
        let failedIds = ModelHealthStore.failedIds()
        let engines = installed.filter { engine in
            guard only?.contains(engine.id) ?? true else { return false }
            guard failedIds.contains(String(engine.id.prefix { $0 != "@" })) else { return true }
            let action = only == nil ? "Skipping" : "Running"
            FileHandle.standardError.write(Data("\(action) \(engine.id): model is quarantined.\n".utf8))
            return only != nil
        }
        await announceAppleModel(engines)
        if raw {
            let rawOK = await runRaw(dir: dir, manifest: manifest, engines: engines, unbuilt: unbuilt)
            return rawOK && unbuilt.isEmpty
        }
        print("Benchmark: \(manifest.entries.count) clips × \(engines.count) engines\n")

        var results: [String: EngineResult] = [:]
        var clipRows: [String: [String: [String: Double]]] = [:]
        var transcripts: [String: [String: [String: String]]] = [:]
        var failures: [String: [String: String]] = [:]
        for engine in engines {
            var engineFailures: [String: String] = [:]
            var r = EngineResult()
            var rows: [String: [String: Double]] = [:]
            var engineTranscripts: [String: [String: String]] = [:]
            do {
                try await engine.loadIfNeeded()
            } catch {
                r.status = "load failed"
            }
            // Warm up so RTF excludes one-time JIT/compile cost.
            if r.status == "ok",
               let warmup = EngineKeeper.bundledWarmupClip ?? manifest.entries.first.map({ dir.appendingPathComponent($0.file) }) {
                _ = try? await engine.transcribe(wavURL: warmup, biasTerms: [])
            }
            for entry in manifest.entries {
                guard r.status == "ok" else {
                    engineFailures[entry.id] = r.status
                    continue
                }
                let wav = dir.appendingPathComponent(entry.file)
                guard FileManager.default.fileExists(atPath: wav.path) else {
                    engineFailures[entry.id] = "missing wav"
                    continue
                }
                let dur = audioDuration(wav)
                guard dur > 0 else {
                    engineFailures[entry.id] = "invalid or empty wav"
                    continue
                }
                let start = Date()
                guard let biased = try? await engine.transcribe(wavURL: wav, biasTerms: entry.biasTerms) else {
                    engineFailures[entry.id] = entry.biasTerms.isEmpty ? "decode failed" : "biased decode failed"
                    continue
                }
                let elapsed = Date().timeIntervalSince(start)
                let unbiasedRaw: String
                if entry.biasTerms.isEmpty {
                    unbiasedRaw = biased
                } else if let unbiased = try? await engine.transcribe(wavURL: wav, biasTerms: []) {
                    unbiasedRaw = unbiased
                } else {
                    engineFailures[entry.id] = "unbiased decode failed"
                    continue
                }

                // Optionally apply the real post-STT fuzzy stage (dictionary = this clip's bias terms)
                // so we can measure how much it recovers on top of the engine — the lever for bias-less
                // engines. Timed RTF stays engine-only (fuzzy runs after `elapsed`).
                var biasedH = biased
                var unbiasedH = unbiasedRaw
                if fuzzy, !entry.biasTerms.isEmpty {
                    let prepared = FuzzyCorrector.prepare(entry.biasTerms)
                    biasedH = FuzzyCorrector.apply(biased, prepared: prepared)
                    unbiasedH = FuzzyCorrector.apply(unbiasedRaw, prepared: prepared)
                }

                let reference = entry.spoken ?? entry.text
                r.clips += 1
                let clipWerB = BenchmarkScoring.wer(reference: reference, hypothesis: biasedH)
                let clipWerU = BenchmarkScoring.wer(reference: reference, hypothesis: unbiasedH)
                let clipNormB = BenchmarkScoring.normalizedWer(reference: reference, hypothesis: biasedH)
                let counts = BenchmarkScoring.normalizedErrorCounts(reference: reference, hypothesis: unbiasedH)
                let clipNormU = counts.wer
                r.werBiased += clipWerB
                r.werUnbiased += clipWerU
                r.werNormalizedBiased += clipNormB
                r.werNormalizedUnbiased += clipNormU
                engineTranscripts[entry.id] = ["biased": biasedH, "unbiased": unbiasedH]
                var row = [
                    "werBiased": clipWerB, "werUnbiased": clipWerU,
                    "werNormalizedBiased": clipNormB, "werNormalizedUnbiased": clipNormU,
                    "refWordsNormalized": Double(counts.referenceWords),
                    "subNormalizedUnbiased": Double(counts.substitutions),
                    "delNormalizedUnbiased": Double(counts.deletions),
                    "insNormalizedUnbiased": Double(counts.insertions),
                ]
                r.rtfSum += elapsed / dur
                if !entry.biasTerms.isEmpty {
                    r.termClips += 1
                    let recB = BenchmarkScoring.termRecall(terms: entry.biasTerms, reference: reference, in: biasedH)
                    let recU = BenchmarkScoring.termRecall(terms: entry.biasTerms, reference: reference, in: unbiasedH)
                    row["recallBiased"] = recB
                    row["recallUnbiased"] = recU
                    r.recallBiased += recB
                    r.recallUnbiased += recU
                    // The breakdown's two classes sum to the total false fires, so derive ff from it
                    // rather than scoring termFalseFires a second time.
                    let breakdownB = BenchmarkScoring.termFalseFireBreakdown(
                        terms: entry.biasTerms, reference: reference, hypothesis: biasedH)
                    let breakdownU = BenchmarkScoring.termFalseFireBreakdown(
                        terms: entry.biasTerms, reference: reference, hypothesis: unbiasedH)
                    r.orthoFiresBiased += Double(breakdownB.orthographic)
                    r.substFiresBiased += Double(breakdownB.substitution)
                    r.orthoFiresUnbiased += Double(breakdownU.orthographic)
                    r.substFiresUnbiased += Double(breakdownU.substitution)
                    r.falseFiresBiased += Double(breakdownB.orthographic + breakdownB.substitution)
                    r.falseFiresUnbiased += Double(breakdownU.orthographic + breakdownU.substitution)
                    if verbose, recB < 1 {
                        let missed = entry.biasTerms.filter {
                            BenchmarkScoring.termRecall(terms: [$0], reference: reference, in: biasedH) < 1
                        }
                        print("  [\(engine.id) \(entry.id)] MISS \(missed)")
                        print("    want : \(reference)")
                        print("    bias : \(biasedH)")
                        print("    plain: \(unbiasedH)")
                    }
                }
                rows[entry.id] = row
            }
            await engine.evict()
            results[engine.id] = r
            clipRows[engine.id] = rows
            transcripts[engine.id] = engineTranscripts
            failures[engine.id] = engineFailures
            print("Audit \(engine.id): requested=\(manifest.entries.count) scored=\(r.clips) failed=\(engineFailures.count)")
            for (id, reason) in engineFailures.sorted(by: { $0.key < $1.key }) {
                print("  \(id): \(reason)")
            }
        }
        for id in unbuilt {
            failures[id] = Dictionary(manifest.entries.map { ($0.id, "not installed or unknown engine") }) { a, _ in a }
            print("Audit \(id): requested=\(manifest.entries.count) scored=0 failed=\(manifest.entries.count) (not installed or unknown engine)")
        }
        printTable(results, engineOrder: engines.map(\.id))
        let jsonName = fuzzy ? "results-fuzzy.json" : "results.json"
        let url = dir.appendingPathComponent(jsonName)
        do {
            try writeJSON(results, clips: clipRows, transcripts: transcripts, failures: failures, to: url,
                          fuzzy: fuzzy, replace: only == nil)
            print("\nwrote \(url.path)")
        } catch {
            print("error: could not write \(url.path): \(error.localizedDescription)")
            return false
        }
        return failures.values.allSatisfy(\.isEmpty)
    }

    private static func runRaw(
        dir: URL, manifest: BenchmarkManifest, engines: [any SpeechEngine], unbuilt: [String]
    ) async -> Bool {
        FileHandle.standardError.write("raw dump: \(manifest.entries.count) clips × \(engines.count) engines\n".data(using: .utf8)!)
        var ok = true
        func emit(_ engine: String, _ clip: String, _ text: String) {
            let line = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
            print("RAW\t\(engine)\t\(clip)\t\(line)")
            fflush(stdout)
        }
        for id in unbuilt {
            ok = false
            for entry in manifest.entries { emit(id, entry.id, "<error: not installed or unknown engine>") }
        }
        for engine in engines {
            do {
                try await engine.loadIfNeeded()
            } catch {
                ok = false
                for entry in manifest.entries { emit(engine.id, entry.id, "<error: load failed>") }
                continue
            }
            for entry in manifest.entries {
                let wav = dir.appendingPathComponent(entry.file)
                guard FileManager.default.fileExists(atPath: wav.path) else {
                    ok = false
                    emit(engine.id, entry.id, "<error: missing wav>")
                    continue
                }
                // Honor the manifest's bias terms so a silence/noise sweep can be run with the dictionary
                // active (the silence-with-bias probe). Empty biasTerms (the no-speech table's manifests)
                // reproduce the plain sweep unchanged.
                guard let hyp = try? await engine.transcribe(wavURL: wav, biasTerms: entry.biasTerms) else {
                    ok = false
                    emit(engine.id, entry.id, "<error>")
                    continue
                }
                emit(engine.id, entry.id, hyp)
            }
            await engine.evict()
            FileHandle.standardError.write("· \(engine.id): done\n".data(using: .utf8)!)
        }
        return ok
    }

    private static func makeEngines(only: Set<String>?) -> [any SpeechEngine] {
        let modelsDir = KeyScribePaths.modelsDir
        let installed = InstalledEngineFilter.filter(EngineRegistry.makeAll(modelsDir: modelsDir), failedIds: [])
        guard let only else { return installed }
        return installed + EngineRegistry.benchmarkArms(modelsDir: modelsDir, requested: only, installed: Set(installed.map(\.id)))
    }

    private static func audioDuration(_ url: URL) -> Double {
        guard let f = try? AVAudioFile(forReading: url) else { return 0 }
        let sr = f.fileFormat.sampleRate
        return sr > 0 ? Double(f.length) / sr : 0
    }

    private static func printTable(_ results: [String: EngineResult], engineOrder: [String]) {
        func pct(_ v: Double) -> String { String(format: "%5.1f%%", v * 100) }
        print("\nengine                  clips  WER(unbias)  WER(bias)  WERn(bias)  recall(unbias)  recall(bias)  ff(unbias)  ff(bias)  sub(bias)   RTF")
        print(String(repeating: "─", count: 139))
        for id in engineOrder {
            guard let r = results[id] else { continue }
            guard r.status == "ok", r.clips > 0 else {
                print("\(id.padding(toLength: 22, withPad: " ", startingAt: 0))  \(r.status)")
                continue
            }
            let n = Double(r.clips)
            let tn = max(Double(r.termClips), 1)
            let recallU = r.termClips > 0 ? pct(r.recallUnbiased / tn) : "   n/a"
            let recallB = r.termClips > 0 ? pct(r.recallBiased / tn) : "   n/a"
            let ffU = r.termClips > 0 ? String(format: "%6d", Int(r.falseFiresUnbiased)) : "   n/a"
            let ffB = r.termClips > 0 ? String(format: "%6d", Int(r.falseFiresBiased)) : "   n/a"
            let subB = r.termClips > 0 ? String(format: "%6d", Int(r.substFiresBiased)) : "   n/a"
            print(
                "\(id.padding(toLength: 22, withPad: " ", startingAt: 0))  "
                + "\(String(format: "%4d", r.clips))   "
                + "\(pct(r.werUnbiased / n))       \(pct(r.werBiased / n))       \(pct(r.werNormalizedBiased / n))      "
                + "\(recallU)         \(recallB)     \(ffU)    \(ffB)    \(subB)   \(String(format: "%.3f", r.rtfSum / n))")
        }
        print("\n(WERn = WER after normalizing formatting only: digits vs spelled numbers, times, %, $, hyphens, UK/US spellings.")
        print(" RTF < 1.0 = faster than real time. recall = fraction of bias terms recovered.")
        print(" ff = total false fires (bias terms in the hypothesis, absent from the reference).")
        print(" sub(bias) = the substitution subset: fires whose words are NOT in the reference — different")
        print(" words the dictionary put in; the disqualifying class. ff − sub = orthographic snaps, tolerated.)")
    }

    private static func writeJSON(
        _ results: [String: EngineResult], clips: [String: [String: [String: Double]]],
        transcripts: [String: [String: [String: String]]], failures: [String: [String: String]],
        to url: URL, fuzzy: Bool, replace: Bool
    ) throws {
        var fresh: [String: [String: Double]] = [:]
        for (id, r) in results {
            guard r.clips > 0 else {
                fresh[id] = [:]
                continue
            }
            let n = Double(r.clips)
            let tn = max(Double(r.termClips), 1)
            fresh[id] = [
                "clips": Double(r.clips),
                "termClips": Double(r.termClips),
                "werUnbiased": r.werUnbiased / n,
                "werBiased": r.werBiased / n,
                "werNormalizedUnbiased": r.werNormalizedUnbiased / n,
                "werNormalizedBiased": r.werNormalizedBiased / n,
                "recallUnbiased": r.termClips > 0 ? r.recallUnbiased / tn : -1,
                "recallBiased": r.termClips > 0 ? r.recallBiased / tn : -1,
                "falseFiresUnbiased": r.falseFiresUnbiased,
                "falseFiresBiased": r.falseFiresBiased,
                "substFiresUnbiased": r.substFiresUnbiased,
                "substFiresBiased": r.substFiresBiased,
                "orthoFiresUnbiased": r.orthoFiresUnbiased,
                "orthoFiresBiased": r.orthoFiresBiased,
                "rtf": r.rtfSum / n,
            ]
        }
        let existing = readResults(from: url)
        let engineObj = BenchmarkResultsMerge.merged(
            existing: existing.engines, fresh: fresh, replace: replace)
        let clipsObj = BenchmarkResultsMerge.merged(existing: existing.clips, fresh: clips, replace: replace)
        let transcriptsObj = BenchmarkResultsMerge.merged(existing: existing.transcripts, fresh: transcripts, replace: replace)
        let failuresObj = BenchmarkResultsMerge.merged(existing: existing.failures, fresh: failures, replace: replace)
        let obj: [String: Any] = [
            "fuzzy": fuzzy,
            "engines": engineObj.filter { !$0.value.isEmpty },
            "clips": clipsObj.filter { !$0.value.isEmpty },
            "transcripts": transcriptsObj.filter { !$0.value.isEmpty },
            "failures": failuresObj.filter { !$0.value.isEmpty },
        ]
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
    }

    private static func readResults(
        from url: URL
    ) -> (
        engines: [String: [String: Double]], clips: [String: [String: [String: Double]]],
        transcripts: [String: [String: [String: String]]], failures: [String: [String: String]]
    ) {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([:], [:], [:], [:]) }
        return (
            obj["engines"] as? [String: [String: Double]] ?? [:],
            obj["clips"] as? [String: [String: [String: Double]]] ?? [:],
            obj["transcripts"] as? [String: [String: [String: String]]] ?? [:],
            obj["failures"] as? [String: [String: String]] ?? [:]
        )
    }
}
