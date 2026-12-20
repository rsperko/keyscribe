import Foundation
import Testing
@testable import KeyScribeKit

struct SettingsTests {
    @Test(arguments: ["", "\n[voice_commands]"])
    func findingItemsInAppsDefaultsOn(_ section: String) throws {
        #expect(try SettingsStore.decode(from: "schema_version = 1" + section).voiceCommands.findInApps)
    }

    @Test func defaultSettingsOmitTheVoiceCommandsTable() throws {
        let toml = try SettingsStore.encode(.defaults)
        #expect(!toml.contains("voice_commands"))
        #expect(try SettingsStore.decode(from: toml) == .defaults)
    }

    @Test func findingItemsInAppsCanBeTurnedOffAndRoundTrips() throws {
        var settings = Settings.defaults
        settings.voiceCommands.findInApps = false
        let toml = try SettingsStore.encode(settings)
        #expect(toml.contains("[voice_commands]"))
        #expect(toml.contains("find_in_apps = false"))
        #expect(SettingsStore.unknownKeys(in: toml).isEmpty)
        #expect(try SettingsStore.decode(from: toml) == settings)
    }

    let full = """
    schema_version = 1
    load_on_login = true
    default_mode_id = "plain-dictation"

    [stt]
    engine = "parakeet"
    eviction = "balanced"

    [during_dictation]
    mute_system_audio = true
    keep_display_awake = true
    sounds = true

    [history]
    enabled = true
    retention_days = 7
    """

    @Test func decodesFullSettings() throws {
        let s = try SettingsStore.decode(from: full)
        #expect(s.schemaVersion == 1)
        #expect(s.stt.engine == "parakeet")
        #expect(s.stt.eviction == .balanced)
        #expect(s.history.retentionDays == 7)
    }

    @Test func freshSettingsStartOnTheRecommendedModel() {
        #expect(Settings.defaults.stt.engine == SpeechModelCatalog.defaultEnglishId)
    }

    @Test func missingSchemaVersionThrows() {
        #expect(throws: ConfigError.missingSchemaVersion) {
            try SettingsStore.decode(from: "load_on_login = true")
        }
    }

    @Test func newerSchemaVersionIsRefusedNotDowngraded() {
        #expect(throws: ConfigError.newerSchemaVersion(found: 2, supported: 1)) {
            try SettingsStore.decode(from: "schema_version = 2")
        }
    }

    @Test func absentFieldsFallBackToDefaults() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1")
        #expect(s == Settings.defaults)
    }

    @Test func invalidEvictionIsRejected() {
        let toml = "schema_version = 1\n[stt]\neviction = \"turbo\"\n"
        #expect(throws: ConfigError.self) { try SettingsStore.decode(from: toml) }
    }

    @Test func hudAppearanceDefaultsToSystemWhenAbsent() throws {
        #expect(try SettingsStore.decode(from: "schema_version = 1").hud.appearance == .system)
    }

    @Test(arguments: [HUDAppearance.system, .light, .dark, .opposite])
    func hudAppearanceRoundTrips(_ appearance: HUDAppearance) throws {
        var s = Settings.defaults
        s.hud.appearance = appearance
        #expect(try SettingsStore.decode(from: SettingsStore.encode(s)).hud.appearance == appearance)
    }

    @Test func hudAppearanceDecodesFromItsTable() throws {
        let toml = "schema_version = 1\n[hud]\nappearance = \"opposite\"\n"
        #expect(try SettingsStore.decode(from: toml).hud.appearance == .opposite)
    }

    @Test func invalidHUDAppearanceIsRejected() {
        let toml = "schema_version = 1\n[hud]\nappearance = \"inverted\"\n"
        #expect(throws: ConfigError.self) { try SettingsStore.decode(from: toml) }
    }

    @Test func defaultsRoundTrip() throws {
        let encoded = try SettingsStore.encode(Settings.defaults)
        #expect(try SettingsStore.decode(from: encoded) == Settings.defaults)
    }

    @Test func soundVolumeUsesUnattenuatedDefaultAndRoundTrips() throws {
        let existing = try SettingsStore.decode(from: "schema_version = 1\n[during_dictation]\nsounds = true")
        #expect(existing.duringDictation.soundVolumePercent == 100)
        #expect(Settings.defaults.duringDictation.soundVolumePercent == 100)
        #expect(Settings.DuringDictation(
            otherAudio: .unchanged, keepDisplayAwake: false, sounds: true
        ).soundVolumePercent == 100)

        var changed = existing
        changed.duringDictation.soundVolumePercent = 35
        let encoded = try SettingsStore.encode(changed)
        #expect(try SettingsStore.decode(from: encoded).duringDictation.soundVolumePercent == 35)
    }

    @Test(arguments: [-1, 101])
    func soundVolumeOutsidePercentageRangeIsRejected(_ volume: Int) {
        let toml = "schema_version = 1\n[during_dictation]\nsound_volume = \(volume)"
        #expect(throws: ConfigError.self) { try SettingsStore.decode(from: toml) }
    }

    @Test func nonDefaultSettingsRoundTrip() throws {
        let s = Settings(
            schemaVersion: 1, loadOnLogin: true,
            stt: .init(engine: "whisper", eviction: .fastest, evictionIdleSeconds: 45),
            duringDictation: .init(
                otherAudio: .unchanged, keepDisplayAwake: false, sounds: false, soundVolumePercent: 25),
            history: .init(enabled: false, retentionDays: 30),
            audio: .init(inputDeviceUID: "BuiltInMicrophoneDevice", inputDeviceName: "Built-in Microphone"))
        #expect(try SettingsStore.decode(from: SettingsStore.encode(s)) == s)
    }

    @Test func legacyMuteSystemAudioTrueMigratesToQuiet() throws {
        let s = try SettingsStore.decode(from: full)
        #expect(s.duringDictation.otherAudio == .quiet)
    }

    @Test func legacyMuteSystemAudioFalseMigratesToUnchanged() throws {
        let toml = "schema_version = 1\n[during_dictation]\nmute_system_audio = false"
        #expect(try SettingsStore.decode(from: toml).duringDictation.otherAudio == .unchanged)
    }

    @Test(arguments: [OtherAudio.unchanged, .quiet, .mute])
    func otherAudioRoundTrips(_ behavior: OtherAudio) throws {
        var s = Settings.defaults
        s.duringDictation.otherAudio = behavior
        #expect(try SettingsStore.decode(from: SettingsStore.encode(s)).duringDictation.otherAudio == behavior)
    }

    @Test func outputsLeftUnchangedDefaultToNoneAndRoundTrip() throws {
        #expect(try SettingsStore.decode(from: "schema_version = 1").duringDictation.outputsLeftUnchanged.isEmpty)
        var s = Settings.defaults
        s.duringDictation.outputsLeftUnchanged = ["AirPodsUID", "BuiltInSpeakerDevice#hdpn"]
        let encoded = try SettingsStore.encode(s)
        #expect(SettingsStore.unknownKeys(in: encoded).isEmpty)
        #expect(try SettingsStore.decode(from: encoded).duringDictation.outputsLeftUnchanged
            == ["AirPodsUID", "BuiltInSpeakerDevice#hdpn"])
    }

    @Test(arguments: [
        ("BuiltInSpeakerDevice", UInt32?.none, "BuiltInSpeakerDevice"),
        ("BuiltInSpeakerDevice", 0x6864_706E, "BuiltInSpeakerDevice#hdpn"),
        ("USB DAC", 7, "USB DAC#7"),
    ])
    func anOutputRouteIsItsDeviceAndItsSelectedSource(uid: String, source: UInt32?, key: String) {
        #expect(OutputRoute.key(uid: uid, dataSource: source) == key)
    }

    private static let builtIn: UInt32 = 0x626C_746E
    private static let bluetooth: UInt32 = 0x626C_7565
    private static let usb: UInt32 = 0x7573_6220
    private static let speakerSource: UInt32 = 0x6973_706B
    private static let headphoneSource: UInt32 = 0x6864_706E

    @Test(arguments: [
        (builtIn, UInt32?.some(speakerSource), String?.none),
        (builtIn, headphoneSource, "Out#hdpn"),
        (builtIn, nil, "Out"),
        (bluetooth, nil, "Out"),
        (usb, speakerSource, "Out#ispk"),
    ])
    func onlyTheMacsOwnSpeakersCannotBeLeftUnchanged(transport: UInt32, source: UInt32?, key: String?) {
        #expect(OutputRoute.markableKey(uid: "Out", transport: transport, dataSource: source) == key)
    }

    @Test func otherAudioDefaultsToQuietWhenAbsent() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1")
        #expect(s.duringDictation.otherAudio == .quiet)
    }

    @Test func otherAudioWinsOverTheLegacyKeyWhenBothArePresent() throws {
        let toml = """
        schema_version = 1
        [during_dictation]
        mute_system_audio = true
        other_audio = "unchanged"
        """
        #expect(try SettingsStore.decode(from: toml).duringDictation.otherAudio == .unchanged)
    }

    @Test func invalidOtherAudioIsRejected() {
        let toml = "schema_version = 1\n[during_dictation]\nother_audio = \"low\""
        #expect(throws: ConfigError.self) { try SettingsStore.decode(from: toml) }
    }

    @Test func writingDropsTheLegacyMuteKey() throws {
        let encoded = try SettingsStore.encode(try SettingsStore.decode(from: full))
        #expect(!encoded.contains("mute_system_audio"))
        #expect(encoded.contains("other_audio"))
    }

    @Test func evictionIdleSecondsRoundTrips() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1\n[stt]\neviction_idle_seconds = 45")
        #expect(s.stt.evictionIdleSeconds == 45)
        #expect(try SettingsStore.decode(from: SettingsStore.encode(s)).stt.evictionIdleSeconds == 45)
    }

    @Test func recognitionBiasDefaultsOnForCapableModelsOffForOthers() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1")
        let capable = try #require(SpeechModelCatalog.entry(for: "qwen3-asr-1.7b"))
        let incapable = try #require(SpeechModelCatalog.entry(for: "parakeet"))
        #expect(s.stt.recognitionBiasEnabled(for: capable))
        #expect(!s.stt.recognitionBiasEnabled(for: incapable))
    }

    @Test func recognitionBiasDisableRoundTrips() throws {
        var s = Settings.defaults
        let capable = try #require(SpeechModelCatalog.entry(for: "qwen3-asr-1.7b"))
        s.stt.setRecognitionBias(false, for: capable)
        #expect(!s.stt.recognitionBiasEnabled(for: capable))

        let decoded = try SettingsStore.decode(from: SettingsStore.encode(s))
        #expect(!decoded.stt.recognitionBiasEnabled(for: capable))
    }

    @Test func legacyRecoveryKeysAreIgnoredAndDroppedWhileBiasSurvives() throws {
        let toml = """
        schema_version = 1
        [stt]
        recognition_bias_disabled_engines = ["qwen3-asr-1.7b"]
        dictionary_recovery_enabled_engines = ["parakeet"]
        dictionary_recovery_disabled_engines = ["whisper"]
        dictionary_recovery_engines = ["parakeet"]
        """
        let s = try SettingsStore.decode(from: toml)
        let capable = try #require(SpeechModelCatalog.entry(for: "qwen3-asr-1.7b"))
        #expect(!s.stt.recognitionBiasEnabled(for: capable))

        let reencoded = try SettingsStore.encode(s)
        #expect(!reencoded.contains("dictionary_recovery"))
        #expect(reencoded.contains("recognition_bias_disabled_engines"))

        let round = try SettingsStore.decode(from: reencoded)
        #expect(!round.stt.recognitionBiasEnabled(for: capable))
    }

    @Test func shortcutsRoundTrip() throws {
        var s = Settings.defaults
        s.shortcuts = .init(
            addVocabulary: "control+option+shift+d",
            pasteLastDictation: "control+option+shift+v")
        let decoded = try SettingsStore.decode(from: SettingsStore.encode(s))
        #expect(decoded.shortcuts.addVocabulary == "control+option+shift+d")
        #expect(decoded.shortcuts.pasteLastDictation == "control+option+shift+v")
        #expect(decoded == s)
    }

    @Test func absentShortcutsFallBackToDefaults() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1")
        #expect(s.shortcuts.addVocabulary == "control+option+shift+v")
        #expect(s.shortcuts.pasteLastDictation.isEmpty)
    }

    @Test func explicitlyEmptyShortcutStaysOff() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1\n[shortcuts]\nadd_vocabulary = \"\"")
        #expect(s.shortcuts.addVocabulary.isEmpty)
    }

    @Test func legacyDictionaryShortcutMigratesToAddVocabulary() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1\n[shortcuts]\nadd_dictionary_entry = \"control+option+shift+f\"")
        #expect(s.shortcuts.addVocabulary == "control+option+shift+f")
    }

    @Test func explicitLegacyDictionaryShortcutEmptyStaysOff() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1\n[shortcuts]\nadd_dictionary_entry = \"\"")
        #expect(s.shortcuts.addVocabulary.isEmpty)
    }

    @Test func addVocabularyWinsOverLegacyDictionaryShortcut() throws {
        let toml = """
        schema_version = 1
        [shortcuts]
        add_vocabulary = "control+option+shift+v"
        add_dictionary_entry = "control+option+shift+d"
        """
        let s = try SettingsStore.decode(from: toml)
        #expect(s.shortcuts.addVocabulary == "control+option+shift+v")
    }

    @Test func legacyReplacementShortcutIsIgnored() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1\n[shortcuts]\nadd_replacement = \"control+option+shift+r\"")
        #expect(s.shortcuts.addVocabulary == "control+option+shift+v")
    }

    @Test func encodedShortcutsUseAddVocabularyKey() throws {
        var s = Settings.defaults
        s.shortcuts = .init(addVocabulary: "control+option+shift+v")
        let encoded = try SettingsStore.encode(s)
        #expect(encoded.contains("add_vocabulary"))
        #expect(!encoded.contains("add_dictionary_entry"))
        #expect(!encoded.contains("add_replacement"))
    }

    @Test func audioInputDeviceRoundTrips() throws {
        var s = Settings.defaults
        s.audio = .init(inputDeviceUID: "AppleUSBAudioEngine:Shure:MV7:1", inputDeviceName: "Shure MV7")
        let decoded = try SettingsStore.decode(from: SettingsStore.encode(s))
        #expect(decoded.audio.inputDeviceUID == "AppleUSBAudioEngine:Shure:MV7:1")
        #expect(decoded.audio.inputDeviceName == "Shure MV7")
        #expect(decoded == s)
    }

    @Test func absentAudioFallsBackToSystemDefault() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1")
        #expect(s.audio.inputDeviceUID == nil)
        #expect(s.audio.inputDeviceName == nil)
    }

    @Test func explicitAudioSectionDecodes() throws {
        let s = try SettingsStore.decode(
            from: "schema_version = 1\n[audio]\ninput_device_uid = \"BuiltInMic\"\ninput_device_name = \"MacBook Pro Microphone\"")
        #expect(s.audio.inputDeviceUID == "BuiltInMic")
        #expect(s.audio.inputDeviceName == "MacBook Pro Microphone")
    }

    @Test func audioUIDWithoutNameDecodes() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1\n[audio]\ninput_device_uid = \"BuiltInMic\"")
        #expect(s.audio.inputDeviceUID == "BuiltInMic")
        #expect(s.audio.inputDeviceName == nil)
    }

    @Test func keepCapturesDefaultsOffWhenTheAudioTableIsAbsent() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1")
        #expect(s.audio.keepCaptures == false)
        #expect(s.audio.keepCapturesMaxMB == 500)
    }

    @Test func keepCapturesDecodesFromTheAudioTable() throws {
        let s = try SettingsStore.decode(
            from: "schema_version = 1\n[audio]\nkeep_captures = true\nkeep_captures_max_mb = 250")
        #expect(s.audio.keepCaptures)
        #expect(s.audio.keepCapturesMaxMB == 250)
        #expect(s.audio.keepCapturesMaxBytes == 250 * 1_048_576)
    }

    @Test func keepCapturesRoundTripsThroughEncodeAndDecode() throws {
        var s = Settings.defaults
        s.audio = .init(inputDeviceUID: "BuiltInMic", keepCaptures: true, keepCapturesMaxMB: 64)
        let decoded = try SettingsStore.decode(from: SettingsStore.encode(s))
        #expect(decoded.audio.keepCaptures)
        #expect(decoded.audio.keepCapturesMaxMB == 64)
        #expect(decoded.audio == s.audio)
    }

    @Test func clipboardRestoreMsDefaultsAndIsOmittedFromToml() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1")
        #expect(s.insertion.clipboardRestoreMs == Settings.Insertion.defaultClipboardRestoreMs)
        #expect(Settings.defaults.insertion.clipboardRestoreMs == 250)
        #expect(try !SettingsStore.encode(s).contains("clipboard_restore_ms"))
    }

    @Test func clipboardRestoreMsDecodesAndRoundTrips() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1\n[insertion]\nclipboard_restore_ms = 1500")
        #expect(s.insertion.clipboardRestoreMs == 1500)
        let encoded = try SettingsStore.encode(s)
        #expect(encoded.contains("clipboard_restore_ms = 1500"))
        #expect(try SettingsStore.decode(from: encoded).insertion.clipboardRestoreMs == 1500)
    }

    @Test func betaUpdatesAreOffByDefaultAndStayOutOfToml() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1")
        #expect(!s.updates.beta)
        #expect(!Settings.defaults.updates.beta)
        #expect(try !SettingsStore.encode(s).contains("beta"))
    }

    @Test func betaUpdatesDecodeAndRoundTrip() throws {
        let s = try SettingsStore.decode(from: "schema_version = 1\n[updates]\nbeta = true")
        #expect(s.updates.beta)
        let encoded = try SettingsStore.encode(s)
        #expect(encoded.contains("beta = true"))
        #expect(try SettingsStore.decode(from: encoded).updates.beta)
    }

    @Test func betaUpdatesKeyIsKnown() {
        #expect(SettingsStore.unknownKeys(in: "schema_version = 1\n[updates]\nbeta = true").isEmpty)
    }

    @Test func clipboardRestoreMsBelowOneIsRejected() throws {
        for value in [0, -250] {
            #expect(throws: ConfigError.invalid("insertion.clipboard_restore_ms must be >= 1")) {
                try SettingsStore.decode(from: "schema_version = 1\n[insertion]\nclipboard_restore_ms = \(value)")
            }
        }
        #expect(try SettingsStore.decode(from: "schema_version = 1\n[insertion]\nclipboard_restore_ms = 1")
            .insertion.clipboardRestoreMs == 1)
    }

    @Test func encodeOmitsKeepCapturesWhenOff() throws {
        var s = Settings.defaults
        s.audio = .init(inputDeviceUID: "BuiltInMic")
        let encoded = try SettingsStore.encode(s)
        #expect(!encoded.contains("keep_captures"))
        #expect(!encoded.contains("keep_captures_max_mb"))
    }

    @Test func aNonPositiveCaptureBudgetIsRejected() {
        #expect(throws: ConfigError.self) {
            try SettingsStore.decode(
                from: "schema_version = 1\n[audio]\nkeep_captures = true\nkeep_captures_max_mb = 0")
        }
    }

    @Test func anOverflowingCaptureBudgetIsRejected() {
        #expect(throws: ConfigError.self) {
            try SettingsStore.decode(
                from: "schema_version = 1\n[audio]\nkeep_captures = true\nkeep_captures_max_mb = 9223372036854775807")
        }
    }

    @Test func theLargestNonOverflowingCaptureBudgetSurvivesConversion() throws {
        var s = Settings.defaults
        s.audio = .init(keepCaptures: true, keepCapturesMaxMB: Settings.Audio.maxKeepCapturesMB)
        try s.validate()
        #expect(s.audio.keepCapturesMaxBytes > 0)
    }

    @Test func anOversizedCaptureBudgetIsIgnoredWhileKeepCapturesIsOff() throws {
        let s = try SettingsStore.decode(
            from: "schema_version = 1\n[audio]\nkeep_captures_max_mb = 9223372036854775807")
        #expect(s.audio.keepCaptures == false)
    }

    @Test func negativeRetentionIsRejected() {
        #expect(throws: ConfigError.self) {
            try SettingsStore.decode(from: "schema_version = 1\n[history]\nretention_days = -1")
        }
    }

    @Test func loadOrCreateWritesDefaultsWhenAbsent() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try SettingsStore.loadOrCreate(supportDir: dir)
        #expect(s == Settings.defaults)
        let file = dir.appendingPathComponent("settings.toml")
        #expect(FileManager.default.fileExists(atPath: file.path))
        let reloaded = try SettingsStore.loadOrCreate(supportDir: dir)
        #expect(reloaded == Settings.defaults)
    }
}
