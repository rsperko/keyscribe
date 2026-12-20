import Combine
import Foundation
import KeyScribeKit

@MainActor
final class CloudSpeechModelsModel: ObservableObject {
    struct Row: Identifiable {
        let connection: Connection
        let choice: CloudSpeechChoice
        let isSaved: Bool
        let providerName: String?
        var id: String { connection.id }
        var name: String { CloudSpeechCopy.name(connection: connection.name, model: choice.model) }
        var menuTitle: String { CloudSpeechCopy.cloudModel(connection: connection.name, model: choice.model) }
        var host: String? { CloudSpeechRequest.endpoint(for: connection)?.host }
        var usesHTTP: Bool { CloudSpeechRequest.endpoint(for: connection)?.scheme == "http" }
        var offeredModels: [String]? { CloudSpeechModels.offered(for: connection.provider) }
        var pricingURL: URL? { CloudSpeechSetupCopy.pricingURL(for: connection.provider) }
    }

    struct DeleteEffect {
        let removesConnection: Bool
        let switchesToBackup: String?
    }

    @Published private(set) var isAvailable = false
    @Published private(set) var testStates: [String: ConnectionTestState] = [:]
    @Published private var stt: Settings.STT
    @Published private var connections: [Connection] = []
    @Published private var drafts: [String: String] = [:]
    private var tests: [String: Task<Void, Never>] = [:]
    private var connectionChanges: AnyCancellable?

    let aiServices: AIServiceSettingsModel
    private let tester: CloudSpeechConnectionTester?
    private let lineup: [ConnectionPreset]
    private let isLocalUsable: (String) -> Bool
    private let apply: (Settings.STT) -> Void

    init(
        settings: Settings, aiServices: AIServiceSettingsModel, uploader: (any CloudSpeechTranscribing)?,
        clipURL: URL? = ModelSelfTestRunner.clipURL, lineup: [ConnectionPreset] = AIServiceCatalog.all,
        isLocalUsable: @escaping (String) -> Bool,
        applyBeforeConnectionChange: ((Settings.STT) -> Bool)? = nil, apply: @escaping (Settings.STT) -> Void
    ) {
        stt = settings.stt
        self.aiServices = aiServices
        tester = uploader.map { CloudSpeechConnectionTester(uploader: $0, clipURL: clipURL, permits: aiServices.permits) }
        self.lineup = lineup
        self.isLocalUsable = isLocalUsable
        self.apply = apply
        sync(settings)
        connectionChanges = aiServices.$connections.sink { [weak self] in self?.syncConnections($0) }
        aiServices.onDeleteSpeechConnection = { [weak self] in self?.connectionDeleted($0) }
        aiServices.onReplaceCredential = { [weak self] in self?.invalidateTest($0) }
        aiServices.prepareSpeechRemoval = { [weak self] id in
            guard let self else { return false }
            var updated = self.stt
            updated.removeCloudModel(connection: id)
            if let applyBeforeConnectionChange { return applyBeforeConnectionChange(updated) }
            apply(updated)
            return true
        }
        aiServices.onSpeechDestinationChanged = { [weak self] connection, model in
            self?.drafts[connection.id] = connection.provider == .openaiCompatible ? model : nil
        }
    }

    var hasSpeechUploader: Bool { tester != nil }

    func sync(_ settings: Settings) {
        let available = hasSpeechUploader && settings.features.isEnabled(.cloudTranscription)
        if available != isAvailable { isAvailable = available }
        if !available { for id in Array(testStates.keys) { invalidateTest(id) } }
        if stt != settings.stt {
            let choices = stt.cloudModels
            for id in testStates.keys where choices.first(where: { $0.connection == id })
                != settings.stt.cloudModels.first(where: { $0.connection == id }) {
                invalidateTest(id)
            }
            stt = settings.stt
        }
        aiServices.syncSpeech(stt, available: available, backupName: backupName)
    }

    private func syncConnections(_ updated: [Connection]) {
        for connection in connections where !updated.contains(connection) {
            invalidateTest(connection.id)
            if !updated.contains(where: { $0.id == connection.id }) { drafts[connection.id] = nil }
        }
        if connections != updated { connections = updated }
    }

    private func invalidateTest(_ id: String) {
        tests.removeValue(forKey: id)?.cancel()
        testStates[id] = nil
    }

    var presets: [ConnectionPreset] {
        var seen: Set<String> = []
        return (lineup + [AIServiceCatalog.custom]).filter {
            CloudSpeechModels.shape(for: $0.provider) != nil && !$0.isManaged && seen.insert($0.id).inserted
        }
    }

    var existingConnections: [Connection] {
        let listed = Set(rows.map(\.id))
        return connections.filter { CloudSpeechModels.shape(for: $0.provider) != nil && !listed.contains($0.id) }
    }

    func savedSignIns(for preset: ConnectionPreset) -> [Connection] {
        guard !preset.isCustom, let endpoint = CloudSpeechSetupCopy.endpoint(for: preset) else { return [] }
        return existingConnections.filter {
            $0.provider == preset.provider && CloudSpeechRequest.endpoint(for: $0) == endpoint
                && setupIssue(for: $0.id) == nil
        }
    }

    var savedModels: [Row] {
        return stt.cloudModels.compactMap { choice in
            guard let connection = connection(choice.connection) else { return nil }
            return row(connection, choice: choice, isSaved: true)
        }
    }

    var rows: [Row] {
        let saved = savedModels
        return saved + connections.compactMap { connection in
            guard let model = drafts[connection.id], !saved.contains(where: { $0.id == connection.id }) else { return nil }
            return row(connection, choice: .init(connection: connection.id, model: model), isSaved: false)
        }
    }

    private func row(_ connection: Connection, choice: CloudSpeechChoice, isSaved: Bool) -> Row {
        Row(connection: connection, choice: choice, isSaved: isSaved,
            providerName: CloudSpeechSetupCopy.providerName(for: connection, in: lineup))
    }

    var current: Row? { isAvailable ? savedModels.first { $0.choice == stt.cloud } : nil }
    var currentConnectionName: String? { current?.connection.name }
    var backupID: String { stt.engine }
    var backupName: String { SpeechModelCatalog.entry(for: stt.engine)?.displayName ?? stt.engine }
    var currentLabel: String { current?.menuTitle ?? CloudSpeechCopy.localModel(backupName) }
    var statusModelName: String? { current.map { CloudSpeechCopy.status(connection: $0.connection.name) } }
    var error: String? { aiServices.error }

    func isCurrent(_ id: String) -> Bool { current?.id == id }

    func setupIssue(for id: String) -> String? {
        guard let connection = connection(id) else { return nil }
        switch connection.speechConfigIssue(permits: aiServices.permits) {
        case .notPermitted:
            return "This service isn't available in this app."
        case .missingBaseURL:
            return "Base URL is required."
        case .invalidBaseURL:
            return UserInputValidation.endpointIssue(connection.baseUrl ?? "")?.message ?? "Base URL is not valid."
        case .missingTokenCommand:
            return "Token command is required."
        case .invalidTokenCommand:
            return UserInputValidation.identifierIssue(connection.tokenCommand ?? "", required: true)?.message
                ?? "Token command is not valid."
        case .missingModel, .invalidModel, nil:
            break
        }
        guard connection.authMethod == .apiKey, !aiServices.hasKey(connection) else { return nil }
        return connection.provider == .openaiCompatible ? "Save an API key or choose No Auth." : "Save an API key first."
    }

    func useBlocker(for id: String) -> String? {
        guard let row = rows.first(where: { $0.id == id }) else { return nil }
        if !row.isSaved { return "Test Connection must pass before this model can be used." }
        if !isLocalUsable(stt.engine) {
            return "Download a model on this Mac first. Cloud speech needs one as its backup."
        }
        return setupIssue(for: id)
    }

    func deleteMessage(for id: String) -> String? {
        guard let effect = deleteEffect(for: id), let connection = connection(id) else { return nil }
        var parts: [String] = []
        if let backup = effect.switchesToBackup { parts.append("Speech switches to \(backup) on this Mac.") }
        if !effect.removesConnection {
            parts.append("\(connection.name) stays in AI Services with its sign-in.")
        } else if connection.authMethod == .apiKey {
            parts.append("Its connection settings and API key will be removed.")
        } else {
            parts.append("Its connection settings will be removed.")
        }
        parts.append("This cannot be undone.")
        return parts.joined(separator: " ")
    }

    func modelDraft(for id: String) -> String {
        drafts[id] ?? stt.cloudModels.first(where: { $0.connection == id })?.model ?? ""
    }

    @discardableResult
    func addFromPreset(_ preset: ConnectionPreset) -> String? {
        guard isAvailable, presets.contains(preset), let connection = aiServices.addConnection(preset: preset, model: "") else { return nil }
        return addFromExistingConnection(connection.id) ? connection.id : nil
    }

    @discardableResult
    func addFromExistingConnection(_ id: String) -> Bool {
        guard isAvailable, let connection = existingConnections.first(where: { $0.id == id }) else { return false }
        if let model = CloudSpeechModels.offered(for: connection.provider)?.first {
            setModel(model, for: id)
        } else {
            drafts[id] = ""
        }
        return true
    }

    func setModel(_ value: String, for id: String) {
        guard isAvailable, let connection = connection(id), CloudSpeechModels.shape(for: connection.provider) != nil else { return }
        let model = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let offered = CloudSpeechModels.offered(for: connection.provider) {
            guard offered.contains(model) else { return }
            update { $0.saveCloudModel(.init(connection: id, model: model)) }
        } else if drafts[id] != model {
            invalidateTest(id)
            drafts[id] = model
        }
    }

    func test(_ id: String) async {
        guard isAvailable, let tester, let connection = connection(id), tests[id] == nil else { return }
        let model = modelDraft(for: id)
        guard !model.isEmpty else {
            testStates[id] = .failed("Enter the model name, then test again.")
            return
        }
        testStates[id] = .testing
        let task = Task {
            let result = await tester.test(connection, model: model)
            guard !Task.isCancelled else { return }
            tests[id] = nil
            if result == .passed, CloudSpeechModels.offered(for: connection.provider) == nil {
                update { $0.saveCloudModel(.init(connection: id, model: model)) }
                drafts[id] = nil
            }
            testStates[id] = result
        }
        tests[id] = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if Task.isCancelled, tests[id] == task { invalidateTest(id) }
    }

    func use(_ id: String) {
        guard isAvailable, savedModels.contains(where: { $0.id == id }), useBlocker(for: id) == nil else { return }
        update { $0.useCloudModel(connection: id) }
    }

    func useOnThisMac() {
        update { $0.useOnThisMac() }
    }

    func setBackup(_ id: String) {
        guard stt.cloud != nil, isLocalUsable(id) else { return }
        update { $0.setBackup(id) }
    }

    func deleteEffect(for id: String) -> DeleteEffect? {
        guard rows.contains(where: { $0.id == id }), let connection = connection(id) else { return nil }
        return DeleteEffect(removesConnection: aiServices.canDeleteWithCloudModel(connection),
                            switchesToBackup: stt.cloud?.connection == id ? backupName : nil)
    }

    func delete(_ id: String) {
        guard let effect = deleteEffect(for: id), let connection = connection(id) else { return }
        if effect.removesConnection {
            aiServices.delete(connection)
        } else {
            connectionDeleted(id)
        }
    }

    private func connectionDeleted(_ id: String) {
        invalidateTest(id)
        drafts[id] = nil
        update { $0.connectionDeleted(id) }
    }

    private func connection(_ id: String) -> Connection? { connections.first { $0.id == id } }

    private func update(_ operation: (inout Settings.STT) -> Void) {
        var updated = stt
        operation(&updated)
        if updated != stt { apply(updated) }
    }
}

enum CloudSpeechSetupCopy {
    static let testNote = "Sends a short speech clip built into \(Branding.appName) and, if it returns text, a short generated silent clip. It never sends your voice. The provider may bill for the test."

    static func providerName(
        for connection: Connection, in presets: [ConnectionPreset] = AIServiceCatalog.all
    ) -> String? {
        let presetId = AIConnectionDraft.derivePresetId(
            provider: connection.provider, baseURL: connection.baseUrl ?? "", authMethod: connection.authMethod,
            in: presets)
        return presetId == ConnectionPreset.custom.id ? nil : serviceLabel(connection, in: presets)
    }

    static func pricingURL(for provider: Connection.Provider) -> URL? {
        switch provider {
        case .openai: URL(string: "https://openai.com/api/pricing/")
        case .gemini: URL(string: "https://ai.google.dev/gemini-api/docs/pricing")
        case .openaiCompatible, .anthropic: nil
        }
    }

    static func endpoint(for preset: ConnectionPreset) -> URL? {
        let connection = Connection(
            id: preset.id, name: preset.name, provider: preset.provider, model: "", keyRef: "",
            baseUrl: preset.baseURL)
        return CloudSpeechRequest.endpoint(for: connection)
    }

    static func host(for preset: ConnectionPreset) -> String? {
        endpoint(for: preset)?.host
    }

    static func disclosure(host: String?, providerName: String?) -> String {
        let destination = host ?? "the server at its Base URL"
        let terms = providerName.map { "\($0)'s retention and prices apply." } ?? "The server's own retention and prices apply."
        return "When it's your speech model, every dictation's voice goes to \(destination), voice commands and agent requests included. Redaction hides text only and can't apply to audio. \(terms)"
    }

    static func unencrypted(host: String) -> String {
        "Audio is not encrypted between this Mac and \(host)."
    }
}
