import Foundation
import KeyScribeKit
import Synchronization

enum DownloadCheckRunner {
    static func run(dir: URL, only: Set<String>?, voice: Bool, keep: Bool) async -> Bool {
        let catalog = EngineRegistry.availableCatalog.filter { !$0.systemManaged }
        if let unknown = only?.subtracting(catalog.map(\.id)), !unknown.isEmpty {
            line("Unknown or non-downloadable engine ids: \(unknown.sorted().joined(separator: ", "))")
            return false
        }
        let selected = catalog.filter { only?.contains($0.id) ?? true }
        let planned = selected.count + (voice ? 1 : 0)
        let fm = FileManager.default
        let scratch = dir.standardizedFileURL.resolvingSymlinksInPath()
        guard !isInsideInstalledModels(scratch) else {
            line("Scratch folder must be outside the shared models folder.")
            return false
        }
        do {
            try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            guard try fm.contentsOfDirectory(atPath: scratch.path).isEmpty else {
                line("Scratch folder must be empty: \(scratch.path)")
                return false
            }
        } catch {
            line("Could not prepare scratch folder: \(error)")
            return false
        }

        line("model\tinstalled bytes\tdownload+load (s)\tself-test (s)\tverdict\terror")
        var passed = 0
        var failed = 0
        for entry in selected {
            guard enoughDiskSpace(at: scratch, id: entry.id, downloadBytes: entry.approxDownloadBytes) else { break }
            guard let engine = EngineRegistry.engine(entry.id, modelsDir: scratch) else {
                line("\(entry.id)\t—\t—\t—\tFAIL\tCould not construct engine")
                failed += 1
                continue
            }
            let dirs = engine.installDirNames.map { scratch.appendingPathComponent($0, isDirectory: true) }
            let ok = await check(
                id: engine.id, dirs: dirs, keep: keep,
                load: {
                    try await CoreMLCompileCache.shared.window(key: entry.id, installDirs: dirs, route: entry.computeRoute) {
                        try await engine.load(progress: { _ in })
                    }
                },
                verifyInstalled: { engine.verifyInstalled(in: scratch) == true },
                selfTest: { await selfTest(engine) }, evict: { await engine.evict() })
            if ok { passed += 1 } else { failed += 1 }
        }
        if voice, passed + failed == selected.count,
           enoughDiskSpace(at: scratch, id: "reply-voice", downloadBytes: 100_000_000) {
            let dir = scratch.appendingPathComponent("voice", isDirectory: true)
            let voice = KokoroVoice(directory: dir)
            let ok = await check(
                id: "reply-voice", dirs: [dir], keep: keep,
                load: { try await voice.download(progress: { _ in }) },
                selfTest: {
                    guard await voice.verify() else { return "Voice verification failed" }
                    return voice.isIntact ? nil : "Installed voice files did not verify"
                }, evict: { await voice.evict() })
            if ok { passed += 1 } else { failed += 1 }
        }
        line("Summary: \(passed) passed, \(failed) failed, \(planned - passed - failed) not run")
        return planned > 0 && passed == planned
    }

    private static func isInsideInstalledModels(_ url: URL) -> Bool {
        let installed = KeyScribePaths.modelsDir.standardizedFileURL.resolvingSymlinksInPath()
        if url.pathComponents.map({ $0.lowercased() }).starts(with: installed.pathComponents.map({ $0.lowercased() })) {
            return true
        }
        guard let installedId = fileIdentifier(installed) else { return false }
        var ancestor = url
        while true {
            if let id = fileIdentifier(ancestor.resolvingSymlinksInPath()), id.isEqual(installedId) { return true }
            let parent = ancestor.deletingLastPathComponent()
            if parent.path == ancestor.path { return false }
            ancestor = parent
        }
    }

    private static func fileIdentifier(_ url: URL) -> NSObjectProtocol? {
        (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
    }

    private static func enoughDiskSpace(at dir: URL, id: String, downloadBytes: Int64) -> Bool {
        let estimatedCompileCacheBytes = min(5 * downloadBytes, 5_000_000_000)
        let swapMarginBytes: Int64 = 10_000_000_000
        let needed = downloadBytes + estimatedCompileCacheBytes + swapMarginBytes
        do {
            let values = try dir.resourceValues(forKeys: [.volumeAvailableCapacityKey])
            if let bytes = values.volumeAvailableCapacity {
                if bytes >= needed { return true }
                line("Stopping before \(id): need \(needed) bytes; only \(bytes) bytes free on the scratch volume.")
            } else {
                line("Stopping: scratch volume did not report free space.")
            }
        } catch {
            line("Stopping: could not check scratch volume free space: \(error)")
        }
        return false
    }

    private static func selfTest(_ engine: any SpeechEngine) async -> String? {
        let transcribeError = Mutex<String?>(nil)
        let passed = await ModelSelfTestRunner.verify(engine) { url, bias in
            do {
                return try await engine.transcribe(wavURL: url, biasTerms: bias)
            } catch {
                transcribeError.withLock { $0 = String(describing: error) }
                throw error
            }
        }
        switch passed {
        case true?: return nil
        case false?: return transcribeError.withLock { $0 } ?? "Self-test transcript did not match"
        case nil: return "Self-test skipped; run the built app with its bundled clip"
        }
    }

    private static func check(
        id: String, dirs: [URL], keep: Bool,
        load: () async throws -> Void, verifyInstalled: () -> Bool = { true },
        selfTest: () async -> String?, evict: () async -> Void
    ) async -> Bool {
        let started = ProcessInfo.processInfo.systemUptime
        var errors: [String] = []
        do { try await load() } catch { errors.append("Download/load: \(error)") }
        let loadSeconds = seconds(since: started)
        var testSeconds = "—"
        if errors.isEmpty {
            if verifyInstalled() {
                let testStart = ProcessInfo.processInfo.systemUptime
                if let error = await selfTest() { errors.append(error) }
                testSeconds = seconds(since: testStart)
            } else {
                errors.append("Installed files did not verify")
            }
        }
        let size = dirs.reduce(Int64(0)) { $0 + ModelInstallStore.directorySize($1) }
        await evict()
        if !keep {
            let fm = FileManager.default
            for dir in dirs where fm.fileExists(atPath: dir.path) {
                do { try fm.removeItem(at: dir) } catch { errors.append("Cleanup: \(error)") }
            }
            await CoreMLCompileCache.shared.reconcile()
        }
        let verdict = errors.isEmpty ? "PASS" : "FAIL"
        let detail = errors.joined(separator: "; ").split(whereSeparator: { $0.isNewline || $0 == "\t" }).joined(separator: " ")
        line("\(id)\t\(size)\t\(loadSeconds)\t\(testSeconds)\t\(verdict)\t\(detail)")
        return errors.isEmpty
    }

    private static func seconds(since start: Double) -> String {
        String(format: "%.2f", ProcessInfo.processInfo.systemUptime - start)
    }

    private static func line(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }
}
