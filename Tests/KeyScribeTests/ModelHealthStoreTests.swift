import Foundation
import Testing
@testable import KeyScribeApp

struct ModelHealthStoreTests {
    @Test func retestFailureRecordsItsRouteWithoutChangingTheLegacyMarkerFormat() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = dir.appendingPathComponent("model-health.json")
        let id = "cohere-transcribe-2"
        try JSONEncoder().encode([id]).write(to: marker)

        let store = ModelHealthStore(modelsDir: dir)
        #expect(store.failedIds() == [id])
        #expect(store.recordedRoutes().isEmpty)
        store.markFailed(id)
        store.markFailed("parakeet")
        #expect(try JSONDecoder().decode([String].self, from: Data(contentsOf: marker)) == [id, "parakeet"])
        let reloaded = ModelHealthStore(modelsDir: dir)
        #expect(reloaded.recordedRoutes() == [id: 2, "parakeet": 1])
        reloaded.clearFailed(id)
        let restored = ModelHealthStore(modelsDir: dir)
        #expect(restored.failedIds() == ["parakeet"])
        #expect(restored.recordedRoutes() == ["parakeet": 1])
    }
}
