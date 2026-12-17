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
        #expect(!Self.reachesGPU(ParakeetEngine.modelConfiguration(for: version).computeUnits))
    }

    @Test func parakeetUnifiedRunsOffTheGPU() {
        #expect(!Self.reachesGPU(ParakeetUnifiedEngine.computeUnits))
    }

    @Test func cohereRunsEncoderDecoderAndAlignmentOffTheGPU() {
        #expect(!Self.reachesGPU(CohereEngine.encoderComputeUnits))
        #expect(!Self.reachesGPU(CohereEngine.decoderComputeUnits))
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
