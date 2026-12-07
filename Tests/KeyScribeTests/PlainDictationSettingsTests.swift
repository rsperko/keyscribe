import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct PlainDictationSettingsTests {
    @Test func trimmingTrailingPunctuationStaysOnThroughSaveAndReload() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keyscribe-direct-trim-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let modesDir = dir.appendingPathComponent("modes", isDirectory: true)
        try FileManager.default.createDirectory(at: modesDir, withIntermediateDirectories: true)
        try ModeStore.write(Mode.direct, to: modesDir)
        let model = ModesSettingsModel(repository: ConfigRepository(supportDir: dir, config: ConfigCache(supportDir: dir)))

        var direct = try #require(model.modes.first { $0.id == Mode.directId })
        #expect(!direct.trimTrailingPunctuation)
        direct.trimTrailingPunctuation = true
        model.update(direct)

        let saved = try ModeStore.decode(
            from: String(contentsOf: modesDir.appendingPathComponent(ModeStore.fileName(for: Mode.directId)), encoding: .utf8),
            id: Mode.directId)
        #expect(saved.trimTrailingPunctuation)
        model.reload(force: true)
        #expect(model.modes.first { $0.id == Mode.directId }?.trimTrailingPunctuation == true)
    }
}
