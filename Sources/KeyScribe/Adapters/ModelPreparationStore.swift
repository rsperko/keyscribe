import Foundation
import KeyScribeKit
import os

struct ModelPreparationStore: Sendable {
    static let shared = ModelPreparationStore(
        root: CoreMLCompileCache.defaultRoot, osBuild: CoreMLCompileCache.currentOSBuild())

    let osBuild: String
    private let fileURL: URL?
    private let cache = OSAllocatedUnfairLock<[String: PreparedBuild]?>(initialState: nil)

    init(root: URL?, osBuild: String) {
        fileURL = root?.appendingPathComponent("prepared-models.json")
        self.osBuild = osBuild
    }

    func isReady(_ id: String) -> Bool {
        ModelPreparation.isReady(id, prepared: prepared(), osBuild: osBuild)
    }

    func prepared() -> [String: PreparedBuild] {
        cache.withLock { cached in
            if let cached { return cached }
            let read = readFile()
            cached = read
            return read
        }
    }

    func recordLoad(_ id: String, route: Int) {
        update(id, PreparedBuild(osBuild: osBuild, route: route))
    }

    func forget(_ id: String) {
        update(id, nil)
    }

    private func readFile() -> [String: PreparedBuild] {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return [:] }
        return (try? JSONDecoder().decode([String: PreparedBuild].self, from: data)) ?? [:]
    }

    private func update(_ id: String, _ build: PreparedBuild?) {
        cache.withLock { cached in
            var records = readFile()
            cached = records
            guard records[id] != build, let fileURL else { return }
            records[id] = build
            do {
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(records).write(to: fileURL, options: .atomic)
                cached = records
            } catch {
                Log.models.error("prepared-model record write failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
