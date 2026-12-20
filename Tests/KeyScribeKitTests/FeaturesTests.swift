import Foundation
import Testing
@testable import KeyScribeKit

// Covers storage behavior independent of any specific flag (absent table, unknown and retired ids,
// round-tripping) since Feature can ship with zero cases; per-flag tests live below with each case.
struct FeaturesTests {
    @Test func absentFeaturesTableDecodesToNoOverrides() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1")
        #expect(s.features == Settings.Features())
        #expect(s == Settings.defaults)
    }

    @Test func aFlagFromANewerVersionSurvivesASave() throws {
        let toml = """
        schema_version = 1
        [features]
        not_a_real_flag = true
        another_ghost = false
        """
        let s = try SettingsStore.decode(from: toml)
        #expect(Feature.allCases.allSatisfy { !s.features.isEnabled($0) })
        let reencoded = try SettingsStore.encode(s)
        #expect(reencoded.contains("not_a_real_flag = true"))
        #expect(!reencoded.contains("another_ghost"))
    }

    @Test func aFlagFromANewerVersionIsNotReportedAsAnUnknownKey() {
        #expect(SettingsStore.unknownKeys(in: "schema_version = 1\n[features]\nnot_a_real_flag = true").isEmpty)
    }

    @Test func turningAKnownFlagOnKeepsANewerVersionsFlag() throws {
        var s = try SettingsStore.decode(from: "schema_version = 1\n[features]\nnot_a_real_flag = true")
        s.features.setEnabled(true, for: .cloudTranscription)
        let reencoded = try SettingsStore.encode(s)
        #expect(reencoded.contains("not_a_real_flag = true"))
        #expect(reencoded.contains("cloud_transcription = true"))
    }

    @Test func defaultsRoundTripPreservesEmptyFeatures() throws {
        let decoded = try SettingsStore.decode(from: SettingsStore.encode(Settings.defaults))
        #expect(decoded.features == Settings.defaults.features)
    }

    @Test func constructorKeepsUnknownOverrides() {
        #expect(Settings.Features(overrides: ["ghost": true]) != Settings.Features())
    }

    @Test func retiredIdsAreDropped() {
        for id in Feature.retiredIds {
            #expect(Settings.Features(overrides: [id: true]) == Settings.Features())
        }
    }

    @Test func noLiveFlagIsRetired() {
        #expect(Feature.retiredIds.isDisjoint(with: Feature.allCases.map(\.id)))
    }

    @Test func offOverridesArePruned() {
        #expect(Settings.Features(overrides: ["not_a_real_flag": false]) == Settings.Features())
    }

    @Test func featureIdsAreUnique() {
        let ids = Feature.allCases.map(\.id)
        #expect(ids.count == Set(ids).count)
    }

    @Test func theRenamedAgentFlagIsRetired() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1\n[features]\ncoding_agents = true")
        #expect(try !SettingsStore.encode(s).contains("coding_agents"))
    }

    @Test func retiredStreamingTranscriptionIdLoadsCleanly() throws {
        let toml = """
        schema_version = 1
        [features]
        streaming_transcription = true
        """
        let s = try SettingsStore.decode(from: toml)
        #expect(s.features == Settings.Features())
        #expect(SettingsStore.unknownKeys(in: toml).isEmpty)
        #expect(try !SettingsStore.encode(s).contains("streaming_transcription"))
    }

    @Test func consumptionDrivenRestoreDefaultsOff() {
        #expect(!Settings.defaults.features.isEnabled(.consumptionDrivenRestore))
    }

    @Test func consumptionDrivenRestoreOverridePersists() throws {
        var s = Settings.defaults
        s.features.setEnabled(true, for: .consumptionDrivenRestore)
        let toml = try SettingsStore.encode(s)
        #expect(toml.contains("consumption_driven_restore = true"))
        let decoded = try SettingsStore.decode(from: toml)
        #expect(decoded.features.isEnabled(.consumptionDrivenRestore))
    }

    @Test func consumptionDrivenRestoreOffIsElided() throws {
        var s = Settings.defaults
        s.features.setEnabled(true, for: .consumptionDrivenRestore)
        s.features.setEnabled(false, for: .consumptionDrivenRestore)
        #expect(s.features == Settings.Features())
        #expect(try !SettingsStore.encode(s).contains("consumption_driven_restore"))
    }

    @Test(arguments: ["voice_commands", "voice_command_sidebars"])
    func promotedVoiceCommandFlagsAreDroppedOnWrite(_ id: String) throws {
        let settings = try SettingsStore.decode(from: "schema_version = 1\n[features]\n\(id) = true")
        #expect(settings.features == Settings.Features())
        #expect(try !SettingsStore.encode(settings).contains("\(id) = true"))
    }
}
