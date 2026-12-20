import Combine
import Foundation
import KeyScribeKit

@MainActor
final class CloudSpeechModelsModel: ObservableObject {
    struct Row: Identifiable {
        let connection: Connection
        let choice: CloudSpeechChoice
        let isSaved: Bool
        var id: String { connection.id }
        var name: String { CloudSpeechCopy.name(connection: connection.name, model: choice.model) }
        var menuTitle: String { CloudSpeechCopy.cloudModel(connection: connection.name, model: choice.model) }
        var host: String? { CloudSpeechRequest.endpoint(for: connection)?.host }
        var usesHTTP: Bool { CloudSpeechRequest.endpoint(for: connection)?.scheme == "http" }
        var offeredModels: [String]? { CloudSpeechModels.offered(for: connection.provider) }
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
    private let isLocalUsable: (String) -> Bool
    private let apply: (Settings.STT) -> Void

    init(
        settings: Settings, aiServices: AIServiceSettingsModel, uploader: (any CloudSpeechTranscribing)?,
        clipURL: URL? = ModelSelfTestRunner.clipURL,
        isLocalUsable: @escaping (String) -> Bool, apply: @escaping (Settings.STT) -> Void
    ) {
        stt = settings.stt
        self.aiServices = aiServices
        tester = uploader.map { CloudSpeechConnectionTester(uploader: $0, clipURL: clipURL, permits: aiServices.permits) }
        self.isLocalUsable = isLocalUsable
        self.apply = apply
        sync(settings)
        connectionChanges = aiServices.$connections.sink { [weak self] in self?.syncConnections($0) }
        aiServices.onDeleteSpeechConnection = { [weak self] in self?.connectionDeleted($0) }
        aiServices.onReplaceCredential = { [weak self] in self?.invalidateTest($0) }
    }

    func sync(_ settings: Settings) {
        let available = tester != nil && settings.features.isEnabled(.cloudTranscription)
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
        aiServices.syncSpeech(available ? stt : nil, backupName: backupName)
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
        guard isAvailable else { return [] }
        return (AIServiceCatalog.all + [AIServiceCatalog.custom]).filter {
            CloudSpeechModels.shape(for: $0.provider) != nil && !$0.isManaged
        }
    }

    var existingConnections: [Connection] {
        guard isAvailable else { return [] }
        let listed = Set(rows.map(\.id))
        return connections.filter { CloudSpeechModels.shape(for: $0.provider) != nil && !listed.contains($0.id) }
    }

    var savedModels: [Row] {
        guard isAvailable else { return [] }
        return stt.cloudModels.compactMap { choice in
            guard let connection = connection(choice.connection) else { return nil }
            return Row(connection: connection, choice: choice, isSaved: true)
        }
    }

    var rows: [Row] {
        let saved = savedModels
        guard isAvailable else { return [] }
        return saved + connections.compactMap { connection in
            guard let model = drafts[connection.id], !saved.contains(where: { $0.id == connection.id }) else { return nil }
            return Row(connection: connection, choice: .init(connection: connection.id, model: model), isSaved: false)
        }
    }

    var current: Row? { savedModels.first { $0.choice == stt.cloud } }
    var backupName: String { SpeechModelCatalog.entry(for: stt.engine)?.displayName ?? stt.engine }
    var currentLabel: String { current?.menuTitle ?? CloudSpeechCopy.localModel(backupName) }
    var statusModelName: String? { current.map { CloudSpeechCopy.status(connection: $0.connection.name) } }
    var error: String? { aiServices.error }

    func modelDraft(for id: String) -> String {
        drafts[id] ?? stt.cloudModels.first(where: { $0.connection == id })?.model ?? ""
    }

    @discardableResult
    func addFromPreset(_ preset: ConnectionPreset) -> String? {
        guard presets.contains(preset), let connection = aiServices.addConnection(preset: preset, model: "") else { return nil }
        return addFromExistingConnection(connection.id) ? connection.id : nil
    }

    @discardableResult
    func addFromExistingConnection(_ id: String) -> Bool {
        guard let connection = existingConnections.first(where: { $0.id == id }) else { return false }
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
        guard isAvailable, isLocalUsable(stt.engine), savedModels.contains(where: { $0.id == id }) else { return }
        update { $0.useCloudModel(connection: id) }
    }

    func useOnThisMac() {
        guard isAvailable else { return }
        update { $0.useOnThisMac() }
    }

    func setBackup(_ id: String) {
        guard isAvailable, stt.cloud != nil, isLocalUsable(id) else { return }
        update { $0.setBackup(id) }
    }

    func deleteEffect(for id: String) -> DeleteEffect? {
        guard isAvailable, rows.contains(where: { $0.id == id }), let connection = connection(id) else { return nil }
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
        guard isAvailable else { return }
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
