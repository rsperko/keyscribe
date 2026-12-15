import Foundation
import Testing
@testable import KeyScribeApp

struct ModelSelfTestRunnerTests {
    private struct TranscribeError: Error {}

    @Test func thrownTranscriptionFailsSelfTest() async throws {
        let engine = try #require(EngineRegistry.engine("parakeet-tdt-ctc-110m", modelsDir: FileManager.default.temporaryDirectory))
        let result = await ModelSelfTestRunner.verify(engine, clipURL: URL(fileURLWithPath: #filePath)) { _, _ in
            throw TranscribeError()
        }
        #expect(result == false)
    }
}
