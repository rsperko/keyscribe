import Foundation
import TOMLKit

public enum Eviction: String, Codable, Sendable, Equatable {
    case fastest, balanced, frugal
}

public enum OtherAudio: String, Codable, Sendable, Equatable {
    case unchanged, quiet, mute
}

public struct Settings: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var loadOnLogin: Bool
    public var stt: STT
    public var duringDictation: DuringDictation
    public var history: History
    public var shortcuts: Shortcuts
    public var audio: Audio
    public var insertion: Insertion
    public var hud: HUD
    public var features: Features
    public var voiceCommands: VoiceCommands
    public var agents: Agents
    public var updates: Updates

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case loadOnLogin = "load_on_login"
        case stt
        case duringDictation = "during_dictation"
        case history
        case shortcuts
        case audio
        case insertion
        case hud
        case features
        case voiceCommands = "voice_commands"
        case agents = "agents"
        case updates
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        loadOnLogin = try c.decodeIfPresent(Bool.self, forKey: .loadOnLogin) ?? Settings.defaults.loadOnLogin
        stt = try c.decodeIfPresent(STT.self, forKey: .stt) ?? Settings.defaults.stt
        duringDictation = try c.decodeIfPresent(DuringDictation.self, forKey: .duringDictation) ?? Settings.defaults.duringDictation
        history = try c.decodeIfPresent(History.self, forKey: .history) ?? Settings.defaults.history
        shortcuts = try c.decodeIfPresent(Shortcuts.self, forKey: .shortcuts) ?? Settings.defaults.shortcuts
        audio = try c.decodeIfPresent(Audio.self, forKey: .audio) ?? Settings.defaults.audio
        insertion = try c.decodeIfPresent(Insertion.self, forKey: .insertion) ?? Settings.defaults.insertion
        hud = try c.decodeIfPresent(HUD.self, forKey: .hud) ?? Settings.defaults.hud
        features = try c.decodeIfPresent(Features.self, forKey: .features) ?? Settings.defaults.features
        voiceCommands = try c.decodeIfPresent(VoiceCommands.self, forKey: .voiceCommands) ?? Settings.defaults.voiceCommands
        agents = try c.decodeIfPresent(Agents.self, forKey: .agents) ?? Settings.defaults.agents
        updates = try c.decodeIfPresent(Updates.self, forKey: .updates) ?? Settings.defaults.updates
    }

    public init(
        schemaVersion: Int, loadOnLogin: Bool,
        stt: STT, duringDictation: DuringDictation, history: History,
        shortcuts: Shortcuts = Shortcuts(), audio: Audio = Audio(), insertion: Insertion = Insertion(),
        hud: HUD = HUD(), features: Features = Features(), voiceCommands: VoiceCommands = VoiceCommands(),
        agents: Agents = Agents(), updates: Updates = Updates()
    ) {
        self.schemaVersion = schemaVersion
        self.loadOnLogin = loadOnLogin
        self.stt = stt
        self.duringDictation = duringDictation
        self.history = history
        self.shortcuts = shortcuts
        self.audio = audio
        self.insertion = insertion
        self.hud = hud
        self.features = features
        self.voiceCommands = voiceCommands
        self.agents = agents
        self.updates = updates
    }

    public struct VoiceCommands: Codable, Equatable, Sendable {
        public var findInApps: Bool

        enum CodingKeys: String, CodingKey {
            case findInApps = "find_in_apps"
        }

        public init(findInApps: Bool = true) {
            self.findInApps = findInApps
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            findInApps = try c.decodeIfPresent(Bool.self, forKey: .findInApps) ?? VoiceCommands().findInApps
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if findInApps != VoiceCommands().findInApps {
                try c.encode(findInApps, forKey: .findInApps)
            }
        }
    }

    public struct Agents: Codable, Equatable, Sendable {
        public var spokenResult: SpokenResultSettings
        public var hosts: [String]

        enum CodingKeys: String, CodingKey {
            case spokenResult = "spoken_result"
            case hosts
        }

        public init(spokenResult: SpokenResultSettings = SpokenResultSettings(), hosts: [String] = []) {
            self.spokenResult = spokenResult
            self.hosts = hosts
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            spokenResult = try c.decodeIfPresent(SpokenResultSettings.self, forKey: .spokenResult) ?? SpokenResultSettings()
            hosts = try c.decodeIfPresent([String].self, forKey: .hosts) ?? []
        }
    }

    public struct STT: Codable, Equatable, Sendable {
        public var engine: String
        public var cloud: CloudSpeechChoice? {
            didSet { cloudModels = Self.normalizeCloudModels(cloudModels, current: cloud) }
        }
        public private(set) var cloudModels: [CloudSpeechChoice]
        public var eviction: Eviction
        public var evictionIdleSeconds: Int?
        public var recognitionBiasDisabledEngines: [String]

        enum CodingKeys: String, CodingKey {
            case engine, eviction, cloud
            case cloudModels = "cloud_models"
            case evictionIdleSeconds = "eviction_idle_seconds"
            case recognitionBiasDisabledEngines = "recognition_bias_disabled_engines"
        }

        public init(
            engine: String, eviction: Eviction, evictionIdleSeconds: Int? = nil,
            recognitionBiasDisabledEngines: [String] = [], cloud: CloudSpeechChoice? = nil,
            cloudModels: [CloudSpeechChoice] = []
        ) {
            self.engine = engine
            self.cloud = cloud
            self.cloudModels = Self.normalizeCloudModels(cloudModels, current: cloud)
            self.eviction = eviction
            self.evictionIdleSeconds = evictionIdleSeconds
            self.recognitionBiasDisabledEngines = Self.normalized(recognitionBiasDisabledEngines)
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Settings.defaults.stt
            engine = try c.decodeIfPresent(String.self, forKey: .engine) ?? d.engine
            let current = try c.decodeIfPresent(CloudSpeechChoice.self, forKey: .cloud)
            cloud = current
            cloudModels = Self.normalizeCloudModels(
                try c.decodeIfPresent([CloudSpeechChoice].self, forKey: .cloudModels) ?? [], current: current)
            eviction = try c.decodeIfPresent(Eviction.self, forKey: .eviction) ?? d.eviction
            evictionIdleSeconds = try c.decodeIfPresent(Int.self, forKey: .evictionIdleSeconds)
            recognitionBiasDisabledEngines = Self.normalized(try c.decodeIfPresent(
                [String].self, forKey: .recognitionBiasDisabledEngines) ?? d.recognitionBiasDisabledEngines)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(engine, forKey: .engine)
            try c.encodeIfPresent(cloud, forKey: .cloud)
            if !cloudModels.isEmpty { try c.encode(cloudModels, forKey: .cloudModels) }
            try c.encode(eviction, forKey: .eviction)
            try c.encodeIfPresent(evictionIdleSeconds, forKey: .evictionIdleSeconds)
            try c.encode(recognitionBiasDisabledEngines, forKey: .recognitionBiasDisabledEngines)
        }

        private static func normalizeCloudModels(
            _ models: [CloudSpeechChoice], current: CloudSpeechChoice?
        ) -> [CloudSpeechChoice] {
            var seen: Set<String> = []
            var result = models.compactMap { choice -> CloudSpeechChoice? in
                guard seen.insert(choice.connection).inserted else { return nil }
                return current?.connection == choice.connection ? current : choice
            }
            if let current, !seen.contains(current.connection) { result.append(current) }
            return result
        }

        public mutating func saveCloudModel(_ choice: CloudSpeechChoice) {
            if let index = cloudModels.firstIndex(where: { $0.connection == choice.connection }) {
                cloudModels[index] = choice
            } else {
                cloudModels.append(choice)
            }
            if cloud?.connection == choice.connection { cloud = choice }
        }

        public mutating func removeCloudModel(connection: String) {
            cloudModels = cloudModels.filter { $0.connection != connection }
            if cloud?.connection == connection { cloud = nil }
        }

        public mutating func connectionDeleted(_ id: String) { removeCloudModel(connection: id) }

        public mutating func useCloudModel(connection: String) {
            guard let choice = cloudModels.first(where: { $0.connection == connection }) else { return }
            cloud = choice
        }

        public mutating func useOnThisMac() {
            cloud = nil
        }

        public mutating func useLocalModel(_ id: String) {
            engine = id
            useOnThisMac()
        }

        public mutating func setBackup(_ id: String) { engine = id }

        public func recognitionBiasEnabled(for info: SpeechModelInfo) -> Bool {
            recognitionBiasEnabled(engineId: info.id, supportsRecognitionBias: info.supportsRecognitionBias)
        }

        public func recognitionBiasEnabled(engineId: String, supportsRecognitionBias: Bool) -> Bool {
            supportsRecognitionBias && !recognitionBiasDisabledEngines.contains(engineId)
        }

        public mutating func setRecognitionBias(_ on: Bool, for info: SpeechModelInfo) {
            if !info.supportsRecognitionBias { return }
            Self.setMembership(!on, id: info.id, in: &recognitionBiasDisabledEngines)
        }

        private static func normalized(_ ids: [String]) -> [String] {
            Array(Set(ids)).sorted()
        }

        private static func setMembership(_ included: Bool, id: String, in ids: inout [String]) {
            var set = Set(ids)
            if included { set.insert(id) } else { set.remove(id) }
            ids = set.sorted()
        }
    }

    public struct HUD: Codable, Equatable, Sendable {
        public var appearance: HUDAppearance

        public init(appearance: HUDAppearance = .system) {
            self.appearance = appearance
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            appearance = try c.decodeIfPresent(HUDAppearance.self, forKey: .appearance) ?? HUD().appearance
        }
    }

    public struct DuringDictation: Codable, Equatable, Sendable {
        public var otherAudio: OtherAudio
        public var keepDisplayAwake: Bool
        public var sounds: Bool
        public var soundVolumePercent: Int
        public var outputsLeftUnchanged: [String]

        enum CodingKeys: String, CodingKey {
            case otherAudio = "other_audio"
            case keepDisplayAwake = "keep_display_awake"
            case sounds
            case soundVolumePercent = "sound_volume"
            case outputsLeftUnchanged = "outputs_left_unchanged"
            case muteSystemAudio = "mute_system_audio"
        }

        public init(
            otherAudio: OtherAudio, keepDisplayAwake: Bool, sounds: Bool,
            soundVolumePercent: Int = 100, outputsLeftUnchanged: [String] = []
        ) {
            self.otherAudio = otherAudio
            self.keepDisplayAwake = keepDisplayAwake
            self.sounds = sounds
            self.soundVolumePercent = soundVolumePercent
            self.outputsLeftUnchanged = outputsLeftUnchanged
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Settings.defaults.duringDictation
            otherAudio = try Self.decodeOtherAudio(from: c) ?? d.otherAudio
            keepDisplayAwake = try c.decodeIfPresent(Bool.self, forKey: .keepDisplayAwake) ?? d.keepDisplayAwake
            sounds = try c.decodeIfPresent(Bool.self, forKey: .sounds) ?? d.sounds
            soundVolumePercent = try c.decodeIfPresent(Int.self, forKey: .soundVolumePercent)
                ?? d.soundVolumePercent
            outputsLeftUnchanged = try c.decodeIfPresent([String].self, forKey: .outputsLeftUnchanged)
                ?? d.outputsLeftUnchanged
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(otherAudio, forKey: .otherAudio)
            try c.encode(keepDisplayAwake, forKey: .keepDisplayAwake)
            try c.encode(sounds, forKey: .sounds)
            try c.encode(soundVolumePercent, forKey: .soundVolumePercent)
            try c.encode(outputsLeftUnchanged, forKey: .outputsLeftUnchanged)
        }

        private static func decodeOtherAudio(from container: KeyedDecodingContainer<CodingKeys>) throws -> OtherAudio? {
            if let value = try container.decodeIfPresent(OtherAudio.self, forKey: .otherAudio) {
                return value
            }
            guard let muted = try container.decodeIfPresent(Bool.self, forKey: .muteSystemAudio) else {
                return nil
            }
            return muted ? .quiet : .unchanged
        }
    }

    public struct History: Codable, Equatable, Sendable {
        public var enabled: Bool
        public var retentionDays: Int

        enum CodingKeys: String, CodingKey {
            case enabled
            case retentionDays = "retention_days"
        }

        public init(enabled: Bool, retentionDays: Int) {
            self.enabled = enabled
            self.retentionDays = retentionDays
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Settings.defaults.history
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
            retentionDays = try c.decodeIfPresent(Int.self, forKey: .retentionDays) ?? d.retentionDays
        }
    }

    public struct Shortcuts: Codable, Equatable, Sendable {
        public static let defaultAddVocabulary = "control+option+shift+v"
        public static let defaultPasteLastDictation = ""

        public var addVocabulary: String
        public var pasteLastDictation: String

        enum CodingKeys: String, CodingKey {
            case addVocabulary = "add_vocabulary"
            case legacyAddDictionaryEntry = "add_dictionary_entry"
            case pasteLastDictation = "paste_last_dictation"
        }

        public init(
            addVocabulary: String = defaultAddVocabulary,
            pasteLastDictation: String = defaultPasteLastDictation
        ) {
            self.addVocabulary = addVocabulary
            self.pasteLastDictation = pasteLastDictation
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            addVocabulary = try c.decodeIfPresent(String.self, forKey: .addVocabulary)
                ?? c.decodeIfPresent(String.self, forKey: .legacyAddDictionaryEntry)
                ?? Self.defaultAddVocabulary
            pasteLastDictation = try c.decodeIfPresent(String.self, forKey: .pasteLastDictation)
                ?? Self.defaultPasteLastDictation
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(addVocabulary, forKey: .addVocabulary)
            try c.encode(pasteLastDictation, forKey: .pasteLastDictation)
        }
    }

    // Preferred capture device. `inputDeviceUID` is a CoreAudio device UID (stable across reconnect, unlike
    // the ephemeral AudioDeviceID); nil = follow the system default. Resolved live each bring-up: preferred
    // if present (strict), else the default — fallback is only for a disconnected preferred device.
    // `inputDeviceName` is a possibly-stale label (refreshed at startup when connected) shown only so a
    // disconnected preferred device still reads as itself.
    public struct Audio: Codable, Equatable, Sendable {
        public var inputDeviceUID: String?
        public var inputDeviceName: String?
        // Debug hook: retain a clone of each committed capture WAV (which normally lives only
        // record→transcribe→delete) in an app-owned per-variant archive, pruned oldest-first to
        // `keepCapturesMaxMB`. `KEYSCRIBE_KEEP_CAPTURE` overrides the directory and is never pruned.
        public var keepCaptures: Bool
        public var keepCapturesMaxMB: Int

        // Validation keeps keepCapturesMaxMB inside this bound, so the conversion below cannot overflow.
        public static let maxKeepCapturesMB = Int(Int64.max / 1_048_576)

        public var keepCapturesMaxBytes: Int64 { Int64(keepCapturesMaxMB) * 1_048_576 }

        enum CodingKeys: String, CodingKey {
            case inputDeviceUID = "input_device_uid"
            case inputDeviceName = "input_device_name"
            case keepCaptures = "keep_captures"
            case keepCapturesMaxMB = "keep_captures_max_mb"
        }

        public init(
            inputDeviceUID: String? = nil, inputDeviceName: String? = nil,
            keepCaptures: Bool = false, keepCapturesMaxMB: Int = 500
        ) {
            self.inputDeviceUID = inputDeviceUID
            self.inputDeviceName = inputDeviceName
            self.keepCaptures = keepCaptures
            self.keepCapturesMaxMB = keepCapturesMaxMB
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Settings.defaults.audio
            inputDeviceUID = try c.decodeIfPresent(String.self, forKey: .inputDeviceUID)
            inputDeviceName = try c.decodeIfPresent(String.self, forKey: .inputDeviceName)
            keepCaptures = try c.decodeIfPresent(Bool.self, forKey: .keepCaptures) ?? d.keepCaptures
            keepCapturesMaxMB = try c.decodeIfPresent(Int.self, forKey: .keepCapturesMaxMB) ?? d.keepCapturesMaxMB
        }

        // Deviations only: off already means off, so the debug keys stay out of a normal user's file.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(inputDeviceUID, forKey: .inputDeviceUID)
            try c.encodeIfPresent(inputDeviceName, forKey: .inputDeviceName)
            guard keepCaptures else { return }
            try c.encode(keepCaptures, forKey: .keepCaptures)
            try c.encode(keepCapturesMaxMB, forKey: .keepCapturesMaxMB)
        }
    }

    // Global, not per-mode: the restore delay depends on the target app and the machine, not the mode.
    public struct Insertion: Codable, Equatable, Sendable {
        // Long enough for a target that reads the pasteboard asynchronously after ⌘V; short enough that the
        // user's own ⌘V right after a dictation gets their clipboard back, not the dictation again.
        public static let defaultClipboardRestoreMs = 250

        public var clipboardRestoreMs: Int

        enum CodingKeys: String, CodingKey {
            case clipboardRestoreMs = "clipboard_restore_ms"
        }

        public init(clipboardRestoreMs: Int = defaultClipboardRestoreMs) {
            self.clipboardRestoreMs = clipboardRestoreMs
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            clipboardRestoreMs = try c.decodeIfPresent(Int.self, forKey: .clipboardRestoreMs)
                ?? Self.defaultClipboardRestoreMs
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if clipboardRestoreMs != Self.defaultClipboardRestoreMs {
                try c.encode(clipboardRestoreMs, forKey: .clipboardRestoreMs)
            }
        }
    }

    public struct Updates: Codable, Equatable, Sendable {
        public var beta: Bool

        enum CodingKeys: String, CodingKey {
            case beta
        }

        public init(beta: Bool = false) {
            self.beta = beta
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            beta = try c.decodeIfPresent(Bool.self, forKey: .beta) ?? false
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if beta { try c.encode(beta, forKey: .beta) }
        }
    }

    // Opt-in flags for in-development features. Stores only enabled ids. An id this build does not know is kept,
    // so a flag a newer version (a beta) turned on survives this version saving the file; retired ids are dropped.
    public struct Features: Codable, Equatable, Sendable {
        private var overrides: [String: Bool]

        public init(overrides: [String: Bool] = [:]) {
            self.overrides = Self.pruned(overrides)
        }

        // `.init([.someFlag: true])` — avoids stringly-typed ids at call sites.
        public init(_ states: [Feature: Bool]) {
            overrides = [:]
            for (feature, enabled) in states { setEnabled(enabled, for: feature) }
        }

        public init(from decoder: Decoder) throws {
            overrides = try Self.pruned([String: Bool](from: decoder))
        }

        public func encode(to encoder: Encoder) throws {
            try overrides.encode(to: encoder)
        }

        public func isEnabled(_ feature: Feature) -> Bool {
            overrides[feature.id] ?? false
        }

        public mutating func setEnabled(_ enabled: Bool, for feature: Feature) {
            overrides[feature.id] = enabled ? true : nil
        }

        private static func pruned(_ overrides: [String: Bool]) -> [String: Bool] {
            overrides.filter { $0.value && !Feature.retiredIds.contains($0.key) }
        }
    }

    public static let defaults = Settings(
        schemaVersion: 1,
        loadOnLogin: false,
        stt: STT(engine: SpeechModelCatalog.defaultEnglishId, eviction: .fastest),
        duringDictation: DuringDictation(
            otherAudio: .quiet, keepDisplayAwake: true, sounds: true, soundVolumePercent: 100),
        history: History(enabled: true, retentionDays: 7),
        shortcuts: Shortcuts(),
        audio: Audio(),
        insertion: Insertion(),
        hud: HUD(),
        features: Features(),
        agents: Agents(),
        updates: Updates()
    )

    func validate() throws {
        guard history.retentionDays >= 0 else {
            throw ConfigError.invalid("history.retention_days must be >= 0")
        }
        guard (0...100).contains(duringDictation.soundVolumePercent) else {
            throw ConfigError.invalid("during_dictation.sound_volume must be 0...100")
        }
        // Zero restores before any target can read the scratch, so every paste would land as the user's
        // old clipboard.
        guard insertion.clipboardRestoreMs >= 1 else {
            throw ConfigError.invalid("insertion.clipboard_restore_ms must be >= 1")
        }
        // The upper bound is not cosmetic: keepCapturesMaxBytes multiplies by a MiB, and Swift traps on Int64
        // overflow — so an absurd-but-positive value would crash the app at launch, when publish() reads it.
        let budget = audio.keepCapturesMaxMB
        guard !audio.keepCaptures || (budget > 0 && budget <= Settings.Audio.maxKeepCapturesMB) else {
            throw ConfigError.invalid(
                "audio.keep_captures_max_mb must be 1...\(Settings.Audio.maxKeepCapturesMB) when keep_captures is set")
        }
    }
}

public enum ConfigError: Error, Equatable {
    case missingSchemaVersion
    case newerSchemaVersion(found: Int, supported: Int)
    case invalid(String)
    case unreadableFile(String)

    public var summary: String {
        switch self {
        case .missingSchemaVersion: "missing schema_version"
        case .newerSchemaVersion(let found, let supported):
            "schema \(found) is newer than this build supports (\(supported))"
        case .invalid(let message): message
        case .unreadableFile(let reason): "couldn’t read the file: \(reason)"
        }
    }

    public var category: String {
        switch self {
        case .missingSchemaVersion: "missing-schema-version"
        case .newerSchemaVersion: "newer-schema-version"
        case .invalid: "invalid"
        case .unreadableFile: "unreadable-file"
        }
    }
}

public enum SettingsStore {
    public static let currentSchemaVersion = 1
    public static let fileName = "settings.toml"

    public static func decode(from toml: String) throws -> Settings {
        try ConfigDecode.table(toml, supportedVersion: currentSchemaVersion) { table in
            let settings = try TOMLDecoder().decode(Settings.self, from: table)
            try settings.validate()
            return settings
        }
    }

    static let retiredKeys: Set<String> = [
        "default_mode_id",
        "stt.dictionary_recovery_enabled_engines",
        "stt.dictionary_recovery_disabled_engines",
        "stt.dictionary_recovery_engines",
        "during_dictation.mute_system_audio",
    ]

    public static func unknownKeys(in toml: String) -> [UnknownConfigKey] {
        ConfigKeyCheck.unknownKeys(
            Settings.self, in: toml, supportedVersion: currentSchemaVersion, retired: retiredKeys)
    }

    public static func encode(_ settings: Settings) throws -> String {
        try ConfigEncode.toml(settings)
    }

    public static func load(supportDir: URL) -> ConfigLoad<Settings> {
        ConfigLoad.read(supportDir.appendingPathComponent(fileName), decode: decode)
    }

    public static func loadOrCreate(supportDir: URL) throws -> Settings {
        let fm = FileManager.default
        let file = supportDir.appendingPathComponent(fileName)
        if fm.fileExists(atPath: file.path) {
            let toml: String
            do { toml = try String(contentsOf: file, encoding: .utf8) }
            catch { throw ConfigError.unreadableFile(error.localizedDescription) }
            return try decode(from: toml)
        }
        try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try write(Settings.defaults, to: supportDir)
        return Settings.defaults
    }

    // Refuses to replace a present file that fails to load: the user's broken edit outranks a Settings change.
    public static func write(_ settings: Settings, to supportDir: URL) throws {
        let fm = FileManager.default
        let file = supportDir.appendingPathComponent(fileName)
        if case .failed(let error) = ConfigLoad.read(file, decode: decode) {
            throw ConfigError.invalid("\(fileName) has an error (\(error.summary)); not replacing it")
        }
        try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try encode(settings).write(to: file, atomically: true, encoding: .utf8)
    }
}
