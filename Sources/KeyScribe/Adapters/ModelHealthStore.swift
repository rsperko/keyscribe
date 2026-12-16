import Foundation
import KeyScribeKit
import os

struct ModelHealthStore: Sendable {
    private static let shared = ModelHealthStore(modelsDir: KeyScribePaths.modelsDir) {
        _ = KeyScribePaths.ensureModelsDir()
    }

    private let markerURL: URL
    private let routesURL: URL
    private let prepareDirectory: @Sendable () -> Void
    private let cachedIds = OSAllocatedUnfairLock<Set<String>?>(initialState: nil)

    init(modelsDir: URL, prepareDirectory: @escaping @Sendable () -> Void = {}) {
        markerURL = modelsDir.appendingPathComponent("model-health.json")
        routesURL = modelsDir.appendingPathComponent("model-health-routes.json")
        self.prepareDirectory = prepareDirectory
    }

    static func failedIds() -> Set<String> { shared.failedIds() }
    static func recordedRoutes() -> [String: Int] { shared.recordedRoutes() }
    static func markFailed(_ id: String) { shared.markFailed(id) }
    static func clearFailed(_ id: String) { shared.clearFailed(id) }

    func failedIds() -> Set<String> {
        cachedIds.withLock { loadIds(&$0) }
    }

    func recordedRoutes() -> [String: Int] {
        cachedIds.withLock { _ in readRoutes() }
    }

    func markFailed(_ id: String) {
        update(id, route: SpeechModelCatalog.entry(for: id)?.computeRoute ?? 1)
    }

    func clearFailed(_ id: String) {
        update(id, route: nil)
    }

    private func loadIds(_ cache: inout Set<String>?) -> Set<String> {
        if let cache { return cache }
        let ids = Set((try? JSONDecoder().decode([String].self, from: Data(contentsOf: markerURL))) ?? [])
        cache = ids
        return ids
    }

    private func readRoutes() -> [String: Int] {
        (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: routesURL))) ?? [:]
    }

    private func update(_ id: String, route: Int?) {
        cachedIds.withLock { cache in
            var ids = loadIds(&cache)
            let markerChanged = route != nil ? ids.insert(id).inserted : ids.remove(id) != nil
            var routes = readRoutes()
            let routeChanged = routes[id] != route
            guard markerChanged || routeChanged else { return }
            routes[id] = route
            do {
                prepareDirectory()
                if markerChanged {
                    try JSONEncoder().encode(ids.sorted()).write(to: markerURL, options: .atomic)
                    cache = ids
                }
                if routeChanged {
                    try JSONEncoder().encode(routes).write(to: routesURL, options: .atomic)
                }
                if route != nil {
                    Log.models.notice("marked failed: \(id, privacy: .public)")
                } else {
                    Log.models.notice("cleared failed: \(id, privacy: .public)")
                }
            } catch {
                Log.models.error("health marker write failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
