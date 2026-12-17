import CoreML
import FluidAudio
import Testing
@testable import KeyScribeApp

struct ParakeetComputeUnitsTests {
    @Test func theFusedEncoderModelIsKeptOffTheNeuralEngine() {
        let configuration = ParakeetEngine.modelConfiguration(for: .tdtCtc110m)
        #expect(configuration.computeUnits == .cpuOnly)
    }

    @Test func theOtherParakeetModelsRunOnTheNeuralEngineAsFluidAudiosDefaultDoes() {
        for version in [AsrModelVersion.v3, .v2, .ultra] {
            #expect(ParakeetEngine.modelConfiguration(for: version).computeUnits == .cpuAndNeuralEngine)
        }
        #expect(AsrModels.defaultConfiguration().computeUnits == .cpuAndNeuralEngine)
    }
}
