import CoreML
import FluidAudio
import Testing
import WhisperKit
@testable import KeyScribeApp

struct NoGPUComputeUnitsTests {
    private static func reachesGPU(_ units: MLComputeUnits) -> Bool {
        units == .cpuAndGPU || units == .all
    }

    private static func units(in value: Any) -> [String: MLComputeUnits] {
        Dictionary(uniqueKeysWithValues: Mirror(reflecting: value).children.compactMap { child in
            (child.value as? MLComputeUnits).map { (child.label ?? "?", $0) }
        })
    }

    @Test func whisperRunsEveryModelItLoadsOffTheGPU() {
        let units = Self.units(in: WhisperEngine.computeOptions)
        #expect(units.keys.sorted() == ["audioEncoderCompute", "melCompute", "textDecoderCompute"])
        #expect(units.values.allSatisfy { !Self.reachesGPU($0) }, "\(units)")
    }

    @Test(arguments: [AsrModelVersion.v3, .ultra, .tdtCtc110m])
    func parakeetResolvesItsUnitsOffTheGPU(_ version: AsrModelVersion) {
        let configuration = ParakeetEngine.modelConfiguration(for: version) ?? AsrModels.defaultConfiguration()
        #expect(!Self.reachesGPU(configuration.computeUnits))
    }

    @Test func parakeetUnifiedInheritsADefaultOffTheGPU() {
        #expect(!Self.reachesGPU(MLModelConfigurationUtils.defaultConfiguration().computeUnits))
    }

    @Test func cohereRunsEncoderDecoderAndAlignmentOffTheGPU() {
        #expect(!Self.reachesGPU(CoherePipeline.defaultEncoderComputeUnits))
        #expect(!Self.reachesGPU(CoherePipeline.defaultDecoderComputeUnits))
        #expect(!Self.reachesGPU(CohereEngine.alignmentComputeUnits))
    }

    @Test func theVoiceActivityModelRunsOffTheGPU() {
        #expect(!Self.reachesGPU(VADModel.computeUnits))
    }

    @Test func theReplyVoiceRunsEveryStageOffTheGPU() {
        let units = Self.units(in: KokoroVoice.computeUnits)
        #expect(units.count == 7)
        #expect(units.values.allSatisfy { !Self.reachesGPU($0) }, "\(units)")
    }
}
