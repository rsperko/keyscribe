import SwiftUI
import KeyScribeKit

struct ConnectionTester {
    // One tester, so connect attempts share a single pooled URLSession. Constructing one per attempt built
    // a fresh session that was never invalidated, accumulating one per Connect press.
    static let shared = ConnectionTester()

    var client: any LLMClient = HTTPLLMClient(session: HTTPLLMClient.settingsSession())
    var listModels: @Sendable (Connection, String?) async -> [String]? = {
        try? await firstPageLister.listModels(for: $0, apiKey: $1)
    }
    static let firstPageLister = HTTPModelLister(
        session: ProviderTransport.makeSession(requestTimeout: 5, resourceTimeout: 5), pageLimit: 1,
        offeredModelID: { id, _ in id })

    func reasoningSummary(for connection: Connection) async -> String? {
        await client.reasoningOutcome(for: connection).map { "Reasoning: \($0.summary)" }
    }

    func test(_ connection: Connection, apiKey: String? = nil) async -> ConnectionTestState {
        let apiKey = apiKey.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        guard let client = keyed(apiKey) else {
            return .failed("This connection test cannot use a key that is not saved yet.")
        }
        do {
            let reply = try await client.complete(
                system: "You are a connection test. Reply with the single word OK.",
                user: "ping", connection: connection)
            return reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? .failed(Self.naming(connection.model, in: "The model service returned an empty response."))
                : .passed
        } catch {
            if Self.isMissingModel(error, connection: connection), !Task.isCancelled,
               await listModels(connection, apiKey)?.contains(connection.model) == true {
                return .failed(Self.listedButRefused(connection.model))
            }
            let message = Self.failureMessage(for: error, connection: connection)
            return .failed(Self.modelMatters(error) ? Self.naming(connection.model, in: message) : message)
        }
    }

    private func keyed(_ apiKey: String?) -> (any LLMClient)? {
        guard let apiKey else { return client }
        guard var http = client as? HTTPLLMClient else { return nil }
        http.keyProvider = { _ in .found(apiKey) }
        return http
    }

    static func modelMatters(_ error: Error) -> Bool {
        guard case let ProviderTransportError.http(status, _) = error else { return false }
        return [400, 404, 405, 422].contains(status)
    }

    static func listedButRefused(_ model: String) -> String {
        "The service lists “\(model)” among its models but refused to run it. Some services expect another form of the ID, such as one with a provider name in front. Check the service's documentation for the ID to use."
    }

    static func isMissingModel(_ error: Error, connection: Connection) -> Bool {
        guard case let ProviderTransportError.http(status, body) = error,
              connection.provider == .openai || connection.provider == .openaiCompatible,
              status == 404 || status == 405 else { return false }
        return OpenAIAPIError.parse(body: body)?.indicatesMissingModel == true
    }

    static func naming(_ model: String, in message: String) -> String {
        guard !message.contains("“\(model)”") else { return message }
        let sentence = message.last.map { ".!?…".contains($0) } == true ? message : message + "."
        return "\(sentence) The test used the model “\(model)”."
    }

    static func failureMessage(for error: Error, connection: Connection) -> String {
        if isMissingModel(error, connection: connection) {
            return "The service could not find the model “\(connection.model)”. Check the Model ID — it may be misspelled or unavailable on this endpoint."
        }
        if case let ProviderTransportError.http(status, _) = error,
           connection.provider == .openai || connection.provider == .openaiCompatible, status == 404 || status == 405 {
            return "This endpoint did not respond to the model request. Check the Base URL and confirm the selected model is available."
        }
        return (error as? ProviderTransportError)?.description ?? error.localizedDescription
    }
}

struct ConnectModesOffer {
    let connectionId: String
    let connectionName: String
    let modeIds: [String]
    let modeNames: [String]
}


@MainActor
final class AIServiceSettingsModel: ObservableObject {
    @Published private(set) var connections: [Connection] = []
    @Published var selectedID: String?
    @Published private(set) var error: String?
    @Published private(set) var testStates: [String: ConnectionTestState] = [:]
    @Published private(set) var modelSuggestionsByConnection: [String: [String]] = [:]
    @Published private(set) var modelDiscoveryStates: [String: ModelDiscoveryState] = [:]
    @Published private(set) var modelReasoningByConnection: [String: ModelReasoningCatalog] = [:]
    @Published private(set) var reasoningSummaries: [String: String] = [:]
    @Published private(set) var keyedRefs: Set<String> = []
    @Published var pendingConnectOffer: ConnectModesOffer?
    @Published private(set) var dependentNamesByConnection: [String: [String]] = [:]

    @Published private var speech: Settings.STT?
    @Published private var backupName = ""
    var onDeleteSpeechConnection: ((String) -> Void)?
    var onReplaceCredential: ((String) -> Void)?
    var prepareSpeechRemoval: ((String) -> Bool)?
    var onSpeechDestinationChanged: ((Connection, String) -> Void)?
    @Published private var speechAvailable = false

    func syncSpeech(_ stt: Settings.STT, available: Bool, backupName: String) {
        if speechAvailable != available { speechAvailable = available }
        if speech != stt { speech = stt }
        if self.backupName != backupName { self.backupName = backupName }
    }

    func speechModel(for connection: Connection) -> CloudSpeechChoice? {
        speechAvailable ? savedSpeechModel(for: connection) : nil
    }

    func savedSpeechModel(for connection: Connection) -> CloudSpeechChoice? {
        speech?.cloudModels.first { $0.connection == connection.id }
    }

    func isCurrentSpeechModel(_ connection: Connection) -> Bool {
        speechAvailable && speech?.cloud?.connection == connection.id
    }

    func isUnused(_ connection: Connection) -> Bool {
        dependentModeNames(of: connection).isEmpty && speechModel(for: connection) == nil
    }

    func speechDeleteWarning(for connection: Connection) -> String? {
        guard speechModel(for: connection) != nil else { return nil }
        return isCurrentSpeechModel(connection)
            ? "Your speech model uses this service; speech switches to \(backupName) on this Mac."
            : "Your speech model uses this service and will also be removed."
    }

    func status(for connection: Connection) -> AIServiceStatus {
        AIServiceStatus.derive(connection: connection, testState: testState(for: connection.id),
                               hasKey: hasKey(connection), permits: permits,
                               hasSpeechModel: savedSpeechModel(for: connection) != nil)
    }

    func speechDestinationCaption(for connection: Connection) -> String? {
        guard speechModel(for: connection) != nil else { return nil }
        return isCurrentSpeechModel(connection)
            ? "Changing where this service connects removes its speech model, and speech switches to \(backupName) on this Mac."
            : "Changing where this service connects removes its saved speech model."
    }

    func speechDestinationWarning(from connection: Connection, to updated: Connection) -> String? {
        guard connection.changesSpeechDestination(to: updated), isCurrentSpeechModel(connection) else { return nil }
        return "Speech switches to \(backupName) on this Mac."
    }

    func rewriteModelLabel(for connection: Connection) -> String? {
        guard speechModel(for: connection) != nil else { return nil }
        return CloudSpeechCopy.rewriteLine(model: connection.model)
    }

    func summary(for connection: Connection) -> String {
        CloudSpeechCopy.serviceSummary(
            service: serviceLabel(connection), rewriteModel: connection.model,
            speechModel: speechModel(for: connection)?.model)
    }

    func deleteMessage(for connection: Connection) -> String {
        let dependents = dependentModeNames(of: connection)
        let list = dependents.joined(separator: ", ")
        let modes: String? = switch dependents.count {
        case 0: nil
        case 1: "The \(list) mode uses this service and will stop rewriting until you point it at another service."
        default: "\(dependents.count) modes use this service (\(list)) and will stop rewriting until you point them at another service."
        }
        let base = "Its connection settings and API key will be removed. This cannot be undone."
        return [speechDeleteWarning(for: connection), modes, base].compactMap { $0 }.joined(separator: " ")
    }

    func canDeleteWithCloudModel(_ connection: Connection) -> Bool {
        guard connection.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let modes = ModeStore.load(in: modesDir, previous: [], savesLastKnownGood: false)
        return modes.failures.isEmpty && !modes.modes.contains { $0.aiRewrite?.connection == connection.id }
    }

    var onCreateModeWithConnection: ((String) -> Void)?

    private let repository: ConfigRepository
    let permits: (Connection) -> Bool
    private var supportDir: URL { repository.supportDir }
    private var modesDir: URL { repository.modesDir }
    private var loadedSignature: String?
    private let tester: ConnectionTester
    private let listModels: (Connection, String?) async throws -> [ModelListing]
    private let saveAPIKey: (String, String) -> Bool
    private let deleteAPIKey: (String) -> Bool
    private(set) var testTask: Task<Void, Never>?
    // Monotonic per-connection token: a post-test edit bumps it so a slow verdict landing after the reset
    // can't resurrect a stale error badge.
    private var testGeneration: [String: Int] = [:]
    private var pendingOfferConnectionId: String?

    init(
        repository: ConfigRepository,
        permits: @escaping (Connection) -> Bool,
        tester: ConnectionTester = ConnectionTester(),
        listModels: ((Connection, String?) async throws -> [String])? = nil,
        listModelDetails: @escaping (Connection, String?) async throws -> [ModelListing] = {
            try await HTTPModelLister().listModelDetails(for: $0, apiKey: $1)
        },
        saveAPIKey: @escaping (String, String) -> Bool = { KeychainStore.set($1, for: $0) && KeychainStore.has($0) },
        deleteAPIKey: @escaping (String) -> Bool = { KeychainStore.delete($0) }
    ) {
        self.repository = repository
        self.permits = permits
        self.tester = tester
        if let listModels {
            self.listModels = { try await listModels($0, $1).map { ModelListing(id: $0) } }
        } else {
            self.listModels = listModelDetails
        }
        self.saveAPIKey = saveAPIKey
        self.deleteAPIKey = deleteAPIKey
        reload()
    }

    func testState(for id: String) -> ConnectionTestState? { testStates[id] }
    func modelSuggestions(for id: String) -> [String] { modelSuggestionsByConnection[id] ?? [] }
    func modelDiscoveryState(for id: String) -> ModelDiscoveryState? { modelDiscoveryStates[id] }
    func modelReasoning(for id: String) -> ModelReasoningCatalog? { modelReasoningByConnection[id] }
    func reasoningSummary(for id: String) -> String? { reasoningSummaries[id] }

    var failedTestIds: Set<String> {
        let present = Set(connections.map(\.id))
        return Set(testStates.compactMap { id, state -> String? in
            guard present.contains(id), case .failed = state else { return nil }
            return id
        })
    }

    func test(_ connection: Connection) {
        let id = connection.id
        guard testStates[id] != .testing, permits(connection) else { return }
        let generation = (testGeneration[id] ?? 0) + 1
        testGeneration[id] = generation
        testStates[id] = .testing
        reasoningSummaries[id] = nil
        testTask = Task {
            let result = await tester.test(connection)
            let summary = result == .passed ? await tester.reasoningSummary(for: connection) : nil
            guard testGeneration[id] == generation else { return }
            testStates[id] = result
            reasoningSummaries[id] = summary
            if case .passed = result, pendingOfferConnectionId == id,
               let current = connections.first(where: { $0.id == id }),
               current.configIssue(permits: permits) == nil {
                let pending = modesNeedingConnection()
                if !pending.isEmpty {
                    pendingConnectOffer = ConnectModesOffer(
                        connectionId: id, connectionName: current.name,
                        modeIds: pending.map(\.id), modeNames: pending.map(\.name))
                }
                pendingOfferConnectionId = nil
            }
        }
    }

    func fetchModels(for connection: Connection, apiKey: String?) async {
        let id = connection.id
        guard permits(connection) else {
            modelDiscoveryStates[id] = .failed("This AI service isn't available in this app.")
            return
        }
        modelDiscoveryStates[id] = .loading
        do {
            let listings = try await listModels(connection, apiKey)
            let models = listings.map(\.id)
            // Re-read the live connection by id: a focus-loss commit can land while the fetch is in flight.
            // If the provider or base URL changed (or the connection was deleted) meanwhile, the fetched
            // list describes a now-stale endpoint — don't offer it as suggestions or auto-select from it.
            guard let latest = connections.first(where: { $0.id == id }),
                  latest.provider == connection.provider, latest.baseUrl == connection.baseUrl else {
                modelDiscoveryStates[id] = nil
                return
            }
            let reasoning = Dictionary(
                listings.compactMap { listing in listing.reasoning.map { (listing.id, $0) } },
                uniquingKeysWith: { first, _ in first })
            modelSuggestionsByConnection[id] = models
            modelReasoningByConnection[id] = ModelReasoningCatalog(for: latest, models: reasoning)
            modelDiscoveryStates[id] = .loaded
            // Auto-select requires the model to be unchanged — a changed model is the user's own
            // deliberate pick and must not be overwritten.
            var updated = latest
            if !models.isEmpty, latest.model == connection.model {
                let current = latest.model.trimmingCharacters(in: .whitespacesAndNewlines)
                if !models.contains(current) { updated.model = models[0] }
            }
            if !reasoning.isEmpty {
                updated.params.outputCeiling = reasoning[updated.model.trimmingCharacters(in: .whitespacesAndNewlines)]?.maxOutputTokens
            }
            if updated != latest { save(updated) }
        } catch {
            let message = (error as? ProviderTransportError)?.description ?? error.localizedDescription
            modelDiscoveryStates[id] = .failed(message)
        }
    }

    func reload() {
        let signature = FileFingerprint.file(supportDir.appendingPathComponent(ConnectionStore.fileName))
        if signature != loadedSignature {
            connections = ConnectionStore.loadOrDefault(supportDir: supportDir).connections
            if selectedID == nil || !connections.contains(where: { $0.id == selectedID }) {
                selectedID = connections.first?.id
            }
            loadedSignature = signature
        }
        refreshKeyedRefs()
        recomputeDependents()
        error = nil
    }

    private func recomputeDependents() {
        var map: [String: [String]] = [:]
        for mode in ModeStore.loadAll(in: modesDir) {
            guard let id = mode.aiRewrite?.connection, !id.isEmpty else { continue }
            map[id, default: []].append(mode.name)
        }
        dependentNamesByConnection = map
    }

    private func refreshKeyedRefs() {
        keyedRefs = Set(connections.map(\.keyRef).filter(KeychainStore.has))
    }

    // Persists a new connection seeded from the preset immediately and selects it, so the detail becomes
    // its live editor. Nothing is tested here — it lands in an honest "No key set" / config-issue state
    // until the user finishes and tests it in the editor.
    func addService(preset: ConnectionPreset) {
        let wasEmpty = connections.isEmpty
        guard let connection = addConnection(preset: preset, model: preset.defaultModel) else { return }
        if wasEmpty { pendingOfferConnectionId = connection.id }
    }

    func addConnection(preset: ConnectionPreset, model: String) -> Connection? {
        let existing = connections
        let id = repository.connectionID(for: preset.name)
        var connection = Connection(
            id: id,
            name: uniqueName(preset.name, existing: existing),
            provider: preset.provider,
            model: model,
            keyRef: "keyscribe.llm.\(id)",
            authMethod: preset.defaultAuthMethod,
            tokenCommand: preset.defaultTokenCommand,
            wireAPI: preset.wireAPI)
        if preset.provider == .openaiCompatible {
            connection.baseUrl = preset.baseURL
        }
        guard save(connection) else { return nil }
        selectedID = id
        testStates[id] = nil
        return connection
    }

    private func uniqueName(_ base: String, existing: [Connection]) -> String {
        let taken = Set(existing.map(\.name))
        guard taken.contains(base) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    func createModeWithConnection(_ connectionId: String) {
        onCreateModeWithConnection?(connectionId)
    }


    func dependentModeNames(of connection: Connection) -> [String] {
        dependentNamesByConnection[connection.id] ?? []
    }

    private func modesNeedingConnection() -> [Mode] {
        ModeStore.loadAll(in: modesDir).filter { mode in
            guard let rewrite = mode.aiRewrite else { return false }
            return rewrite.connection.isEmpty || !connections.contains { $0.id == rewrite.connection }
        }
    }

    func applyConnectOffer(_ offer: ConnectModesOffer) {
        var failed: [String] = []
        for var mode in ModeStore.loadAll(in: modesDir) where offer.modeIds.contains(mode.id) {
            guard var rewrite = mode.aiRewrite else { continue }
            rewrite.connection = offer.connectionId
            mode.aiRewrite = rewrite
            do { try repository.writeMode(mode) }
            catch { failed.append(mode.name) }
        }
        error = failed.isEmpty ? nil
            : "Could not connect \(failed.joined(separator: ", ")) to \(offer.connectionName)."
        recomputeDependents()
    }

    @discardableResult
    func update(_ connection: Connection, apiKey: String?) -> Bool {
        let previous = connections.first { $0.id == connection.id }
        let retired = previous.flatMap { $0.changesSpeechDestination(to: connection) ? savedSpeechModel(for: $0) : nil }
        guard retired == nil || removeSavedSpeech(beforeChanging: connection) else { return false }
        guard save(connection) else { return false }
        if let retired { onSpeechDestinationChanged?(connection, retired.model) }
        if pendingConnectOffer?.connectionId == connection.id { pendingConnectOffer = nil }
        if let catalog = modelReasoningByConnection[connection.id],
           catalog.endpoint != ModelReasoningCatalog(for: connection, models: [:]).endpoint {
            modelReasoningByConnection[connection.id] = nil
        }
        testStates[connection.id] = nil
        testGeneration[connection.id, default: 0] += 1
        guard let apiKey, !apiKey.isEmpty else { return true }
        guard saveAPIKey(connection.keyRef, apiKey) else {
            error = "Could not save the API key for \(connection.name)."
            return false
        }
        keyedRefs.insert(connection.keyRef)
        onReplaceCredential?(connection.id)
        return true
    }

    @discardableResult
    func updateAcrossCredentialBoundary(_ connection: Connection) -> Bool {
        let retiredRef = connection.keyRef
        var rotated = connection
        rotated.keyRef = AIServiceConnector.freshKeyRef(replacing: retiredRef)
        guard update(rotated, apiKey: nil) else { return false }
        keyedRefs.remove(retiredRef)
        modelDiscoveryStates[connection.id] = nil
        modelSuggestionsByConnection[connection.id] = nil
        modelReasoningByConnection[connection.id] = nil
        if !deleteAPIKey(retiredRef) {
            error = "\(connection.name) no longer uses its previous API key, but it could not be removed from the Keychain. You can delete it in Keychain Access."
        }
        return true
    }

    @discardableResult
    func delete(_ connection: Connection) -> Bool {
        guard savedSpeechModel(for: connection) == nil || removeSavedSpeech(beforeChanging: connection) else { return false }
        do {
            let updated = try repository.deleteConnection(id: connection.id).connections
            let keyRemoved = deleteAPIKey(connection.keyRef)
            keyedRefs.remove(connection.keyRef)
            testStates[connection.id] = nil
            // Bump so an in-flight test for the deleted connection can't land on a freshly created one
            // reusing the same id (create() re-mints the freed id).
            testGeneration[connection.id, default: 0] += 1
            modelDiscoveryStates[connection.id] = nil
            modelSuggestionsByConnection[connection.id] = nil
            modelReasoningByConnection[connection.id] = nil
            if pendingOfferConnectionId == connection.id { pendingOfferConnectionId = nil }
            if pendingConnectOffer?.connectionId == connection.id { pendingConnectOffer = nil }
            connections = updated
            selectedID = updated.first?.id
            error = keyRemoved ? nil
                : "Removed \(connection.name), but could not remove its API key from the Keychain."
            onDeleteSpeechConnection?(connection.id)
            return true
        } catch {
            self.error = "Could not delete \(connection.name): \(error.localizedDescription)"
            return false
        }
    }

    private func removeSavedSpeech(beforeChanging connection: Connection) -> Bool {
        guard prepareSpeechRemoval?(connection.id) == true else {
            error = "Could not save the speech settings for \(connection.name). The connection was not changed."
            return false
        }
        return true
    }

    var selected: Connection? { connections.first { $0.id == selectedID } }

    func hasKey(_ connection: Connection) -> Bool { keyedRefs.contains(connection.keyRef) }

    @discardableResult
    private func save(_ connection: Connection) -> Bool {
        do {
            connections = try repository.upsertConnection(connection).connections
            error = nil
            return true
        } catch {
            self.error = "Could not save \(connection.name): \(error.localizedDescription)"
            return false
        }
    }
}

struct AIServiceSettingsView: View {
    @ObservedObject var model: AIServiceSettingsModel
    @State private var pendingDelete: Connection?
    @State private var showingAddService = false
    // The List selection is mirrored through local @State so SwiftUI's selection write never mutates the
    // ObservableObject during a view update (which logs "Publishing changes from within view updates" and
    // re-enters the backing NSTableView). model.selectedID is synced in `.onChange`, which runs outside the
    // update pass.
    @State private var selection: String?

    var body: some View {
        VStack(spacing: 0) {
            PaneNoticeBanner(notices: [model.error.map { PaneNotice(title: $0) }].compactMap { $0 })
            paneBody
        }
    }

    private var paneBody: some View {
        HStack(spacing: 0) {
            List(selection: $selection) {
                Section {
                    ForEach(model.connections) { connection in
                        let status = rowStatus(connection)
                        PaneListRow(
                            title: connection.name,
                            subtitle: model.summary(for: connection),
                            status: PaneRowStatus(text: status.text, systemImage: status.icon, style: status.style),
                            trailing: {
                                if model.connections.count > 1, model.isUnused(connection) {
                                    Text("Unused").font(.caption2).foregroundStyle(.tertiary)
                                }
                            })
                            .tag(connection.id)
                            .accessibilityIdentifier(AccessibilityID.Settings.AI.row(connection.id))
                    }
                } header: {
                    PaneListSectionHeader("Your Services")
                }
            }
            .accessibilityIdentifier(AccessibilityID.Settings.AI.list)
            .paneListActionBar {
                Button("Add AI Service…", systemImage: "plus") { showingAddService = true }
                .buttonStyle(.borderless)
                .accessibilityIdentifier(AccessibilityID.Settings.AI.add)
            }
            .frame(width: PaneMetrics.listWidth)

            Divider()

            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { model.reload(); selection = model.selectedID }
        .onChange(of: selection) { _, id in if model.selectedID != id { model.selectedID = id } }
        .onChange(of: model.selectedID) { _, id in if selection != id { selection = id } }
        .sheet(isPresented: $showingAddService) {
            AddAIServiceChooser(
                onAdd: { preset in
                    model.addService(preset: preset)
                    showingAddService = false
                },
                onCancel: { showingAddService = false })
        }
        .confirmationDialog("Delete this AI service?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let connection = pendingDelete { model.delete(connection) }
                pendingDelete = nil
            }
            .accessibilityIdentifier(AccessibilityID.Settings.AI.deleteConfirmConfirm)
            Button("Cancel", role: .cancel) { pendingDelete = nil }
                .accessibilityIdentifier(AccessibilityID.Settings.AI.deleteConfirmCancel)
        } message: {
            if let connection = pendingDelete {
                Text(model.deleteMessage(for: connection))
            }
        }
        .confirmationDialog(
            "Use this service for AI rewrite?",
            isPresented: Binding(
                get: { model.pendingConnectOffer != nil },
                set: { if !$0 { model.pendingConnectOffer = nil } }),
            titleVisibility: .visible
        ) {
            if let offer = model.pendingConnectOffer {
                Button("Connect \(offer.modeIds.count) Mode\(offer.modeIds.count == 1 ? "" : "s")") {
                    model.applyConnectOffer(offer)
                    model.pendingConnectOffer = nil
                }
                .accessibilityIdentifier(AccessibilityID.Settings.AI.connectOfferConnect)
                Button("Not Now", role: .cancel) { model.pendingConnectOffer = nil }
                    .accessibilityIdentifier(AccessibilityID.Settings.AI.connectOfferDismiss)
            }
        } message: {
            if let offer = model.pendingConnectOffer {
                Text("\(offer.modeNames.joined(separator: ", ")) have an AI rewrite but no service yet. Point them at \(offer.connectionName)? You can change any of them later.")
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let connection = model.selected {
            AIServiceEditor(
                connection: connection, hasKey: model.hasKey(connection), permits: model.permits,
                dependentModeNames: model.dependentModeNames(of: connection),
                usedForSpeech: model.isCurrentSpeechModel(connection),
                speechModel: model.speechModel(for: connection)?.model,
                hasSavedSpeechModel: model.savedSpeechModel(for: connection) != nil,
                testState: model.testState(for: connection.id),
                modelSuggestions: model.modelSuggestions(for: connection.id),
                modelDiscoveryState: model.modelDiscoveryState(for: connection.id),
                modelReasoning: model.modelReasoning(for: connection.id),
                reasoningSummary: model.reasoningSummary(for: connection.id),
                onUpdate: { model.update($0, apiKey: $1) },
                onBoundaryUpdate: model.updateAcrossCredentialBoundary,
                speechDestinationCaption: model.speechDestinationCaption(for: connection),
                speechDestinationWarning: { model.speechDestinationWarning(from: connection, to: $0) },
                onFetchModels: { connection, apiKey in
                    Task { await model.fetchModels(for: connection, apiKey: apiKey) }
                },
                onTest: { if let connection = model.selected { model.test(connection) } },
                onDelete: { pendingDelete = connection })
                .id(connection.id)
        } else {
            ContentUnavailableView(
                "No AI services", systemImage: "wand.and.stars",
                description: Text("Add a connection to your own AI provider to use cloud rewrite in a mode."))
        }
    }

    private func rowStatus(_ connection: Connection) -> AIServiceStatus { model.status(for: connection) }
}

private struct AddAIServiceChooser: View {
    let onAdd: (ConnectionPreset) -> Void
    let onCancel: () -> Void
    @State private var selectedPresetID = ConnectionPreset.all.first?.id

    private var selectedPreset: ConnectionPreset? {
        selectedPresetID.flatMap { ConnectionPreset.preset(id: $0) } ?? ConnectionPreset.all.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add AI Service").font(.title2.bold())
            Text("Choose a service, then finish setup and test the connection.")
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 16) {
                List(selection: $selectedPresetID) {
                    Section("Providers") {
                        ForEach(ConnectionPreset.all) { preset in
                            Text(preset.pickerLabel).tag(Optional(preset.id))
                        }
                    }
                }
                .frame(width: 250)
                if let preset = selectedPreset {
                    AIServiceStarterPreview(preset: preset) { onAdd(preset) }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .accessibilityIdentifier(AccessibilityID.Settings.AI.chooserCancel)
            }
        }
        .padding(24)
        .frame(width: 760, height: 500)
    }
}

// The shared status vocabulary for a connection — list row, summary, and error surface all derive from
// this one place, so no two surfaces phrase the same state differently.
struct AIServiceStatus {
    let text: String
    let icon: String
    let style: AnyShapeStyle

    static func derive(
        connection: Connection, testState: ConnectionTestState?, hasKey: Bool, permits: (Connection) -> Bool,
        hasSpeechModel: Bool = false
    ) -> AIServiceStatus {
        if case .failed = testState {
            return .init(text: "Connection test failed", icon: "exclamationmark.triangle.fill", style: AnyShapeStyle(.red))
        }
        switch connection.configIssue(permits: permits, hasSpeechModel: hasSpeechModel) {
        case .notPermitted:
            return .init(text: "Not available in this app", icon: "exclamationmark.triangle.fill", style: AnyShapeStyle(.orange))
        case .missingModel:
            return .init(text: "No model set", icon: "exclamationmark.triangle.fill", style: AnyShapeStyle(.orange))
        case .invalidModel:
            return .init(text: "Invalid model ID", icon: "exclamationmark.triangle.fill", style: AnyShapeStyle(.orange))
        case .missingBaseURL:
            return .init(text: "Needs a base URL", icon: "exclamationmark.triangle.fill", style: AnyShapeStyle(.orange))
        case .invalidBaseURL:
            return .init(text: "Invalid base URL", icon: "exclamationmark.triangle.fill", style: AnyShapeStyle(.orange))
        case .missingTokenCommand:
            return .init(text: "Needs token command", icon: "exclamationmark.triangle.fill", style: AnyShapeStyle(.orange))
        case .invalidTokenCommand:
            return .init(text: "Invalid token command", icon: "exclamationmark.triangle.fill", style: AnyShapeStyle(.orange))
        case nil:
            break
        }
        switch testState {
        case .passed:
            return .init(text: "Connection works", icon: "checkmark.circle.fill", style: AnyShapeStyle(.green))
        case .testing:
            return .init(text: "Testing…", icon: "ellipsis.circle", style: AnyShapeStyle(.secondary))
        default:
            if connection.provider == .openaiCompatible, connection.authMethod == .none {
                return .init(text: "No auth", icon: "globe", style: AnyShapeStyle(.secondary))
            }
            if connection.authMethod == .tokenCommand {
                return .init(text: "Token command", icon: "terminal", style: AnyShapeStyle(.secondary))
            }
            return hasKey
                ? .init(text: "Key stored", icon: "key.fill", style: AnyShapeStyle(.secondary))
                : .init(text: "No key set", icon: "key", style: AnyShapeStyle(.secondary))
        }
    }
}

struct AIServiceEditor: View {
    var presentation: AIConnectionDraftEditor.Presentation = .settings
    let connection: Connection
    let hasKey: Bool
    let permits: (Connection) -> Bool
    var dependentModeNames: [String] = []
    var usedForSpeech = false
    var speechModel: String? = nil
    var hasSavedSpeechModel = false
    var speech: CloudSpeechEditorContent? = nil
    let testState: ConnectionTestState?
    let modelSuggestions: [String]
    let modelDiscoveryState: ModelDiscoveryState?
    var modelReasoning: ModelReasoningCatalog? = nil
    var reasoningSummary: String? = nil
    var autofocusName = false
    let onUpdate: (Connection, String?) -> Void
    let onBoundaryUpdate: (Connection) -> Bool
    let speechDestinationCaption: String?
    let speechDestinationWarning: (Connection) -> String?
    let onFetchModels: (Connection, String?) -> Void
    let onTest: () -> Void
    var onConsumeFocus: () -> Void = {}
    let onDelete: () -> Void
    @State private var draft: AIConnectionDraft
    @State private var pendingBoundaryConnection: Connection?
    @State private var edits = PendingEdits()

    init(
        presentation: AIConnectionDraftEditor.Presentation = .settings,
        connection: Connection,
        hasKey: Bool,
        permits: @escaping (Connection) -> Bool,
        dependentModeNames: [String] = [],
        usedForSpeech: Bool = false,
        speechModel: String? = nil,
        hasSavedSpeechModel: Bool = false,
        speech: CloudSpeechEditorContent? = nil,
        testState: ConnectionTestState?,
        modelSuggestions: [String],
        modelDiscoveryState: ModelDiscoveryState?,
        modelReasoning: ModelReasoningCatalog? = nil,
        reasoningSummary: String? = nil,
        autofocusName: Bool = false,
        onUpdate: @escaping (Connection, String?) -> Void,
        onBoundaryUpdate: @escaping (Connection) -> Bool,
        speechDestinationCaption: String? = nil,
        speechDestinationWarning: @escaping (Connection) -> String? = { _ in nil },
        onFetchModels: @escaping (Connection, String?) -> Void,
        onTest: @escaping () -> Void,
        onConsumeFocus: @escaping () -> Void = {},
        onDelete: @escaping () -> Void
    ) {
        self.presentation = presentation
        self.connection = connection
        self.hasKey = hasKey
        self.permits = permits
        self.dependentModeNames = dependentModeNames
        self.usedForSpeech = usedForSpeech
        self.speechModel = speechModel
        self.hasSavedSpeechModel = hasSavedSpeechModel
        self.speech = speech
        self.testState = testState
        self.modelSuggestions = modelSuggestions
        self.modelDiscoveryState = modelDiscoveryState
        self.modelReasoning = modelReasoning
        self.reasoningSummary = reasoningSummary
        self.autofocusName = autofocusName
        self.onUpdate = onUpdate
        self.onBoundaryUpdate = onBoundaryUpdate
        self.speechDestinationCaption = speechDestinationCaption
        self.speechDestinationWarning = speechDestinationWarning
        self.onFetchModels = onFetchModels
        self.onTest = onTest
        self.onConsumeFocus = onConsumeFocus
        self.onDelete = onDelete
        var initial = Self.draft(
            from: connection,
            apiKey: "",
            modelSuggestions: modelSuggestions,
            modelDiscoveryState: modelDiscoveryState)
        initial.modelReasoning = modelReasoning
        _draft = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AIConnectionDraftEditor(
                presentation: presentation,
                draft: $draft,
                hasStoredKey: hasKey,
                permits: permits,
                dependentModeNames: dependentModeNames,
                usedForSpeech: usedForSpeech,
                speechModel: speechModel,
                hasSavedSpeechModel: hasSavedSpeechModel,
                speechDestinationCaption: speechDestinationCaption,
                speech: speech,
                testState: testState,
                reasoningSummary: reasoningSummary,
                autofocusName: autofocusName,
                onCommit: commit,
                onFetchModels: { fetchModels(apiKey: $0) },
                onTest: testWhatIsShown,
                onConsumeFocus: onConsumeFocus,
                onDelete: onDelete,
                edits: edits)
        }
        .onChange(of: connection) { _, connection in refreshDraft(from: connection) }
        .onChange(of: modelSuggestions) { _, suggestions in
            guard !suggestions.isEmpty else { return }
            draft.applyFetchedModels(suggestions, reasoning: modelReasoning)
        }
        .onChange(of: modelReasoning) { _, reasoning in draft.modelReasoning = reasoning }
        .onChange(of: modelDiscoveryState) { _, _ in refreshDraft(from: connection) }
        .confirmationDialog(presentation == .speech ? "Change this server?" : "Change AI service?", isPresented: Binding(
            get: { pendingBoundaryConnection != nil },
            set: { if !$0 { cancelCredentialBoundary() } }), titleVisibility: .visible) {
                Button(presentation == .speech ? "Change Server" : "Change Service", role: .destructive) { confirmCredentialBoundary() }
                Button("Cancel", role: .cancel) { cancelCredentialBoundary() }
            } message: {
                Text(credentialBoundaryMessage)
            }
    }

    // The saved key is always removed here (this dialog only fires when one existed) — the destination
    // decides whether a new one is even wanted.
    private var credentialBoundaryMessage: String {
        let subject = presentation == .speech ? "This server" : "This service"
        let signIn = switch pendingBoundaryConnection?.authMethod {
        case .some(.tokenCommand):
            "Continuing removes the saved API key. \(subject) signs in with its token command instead."
        case .some(.none):
            "Continuing removes the saved API key. \(subject) connects without a key."
        case .some(.apiKey), nil:
            "Continuing removes the saved API key. Enter a new key before \(subject.lowercased()) can be used."
        }
        return [signIn, pendingBoundaryConnection.flatMap(speechDestinationWarning)].compactMap { $0 }.joined(separator: " ")
    }

    private static func draft(
        from connection: Connection,
        apiKey: String,
        modelSuggestions: [String],
        modelDiscoveryState: ModelDiscoveryState?
    ) -> AIConnectionDraft {
        AIConnectionDraft(
            connection: connection,
            apiKey: apiKey,
            availableModels: modelSuggestions,
            modelDiscoveryState: modelDiscoveryState)
    }

    // Must not re-derive the picked service from base URL (a custom endpoint at a hosted preset's URL
    // would flip to managed and hide its fields), and must not drop the switch-back stash.
    private func refreshDraft(from connection: Connection) {
        var next = Self.draft(
            from: connection,
            apiKey: draft.apiKey,
            modelSuggestions: modelSuggestions,
            modelDiscoveryState: modelDiscoveryState)
        next.presetId = draft.presetId
        next.stashedServiceValues = draft.stashedServiceValues
        next.modelReasoning = modelReasoning
        draft = next
    }

    private func commit(_ draft: AIConnectionDraft, apiKey: String?) {
        let updated = draft.connection(id: connection.id, keyRef: connection.keyRef)
        if hasKey, connection.crossesCredentialBoundary(to: updated) {
            pendingBoundaryConnection = updated
            return
        }
        onUpdate(updated, apiKey)
    }

    private func confirmCredentialBoundary() {
        guard let pendingBoundaryConnection else { return }
        if !onBoundaryUpdate(pendingBoundaryConnection) { cancelCredentialBoundary() }
        self.pendingBoundaryConnection = nil
    }

    // Unlike refreshDraft, this re-derives presetId and stashed values from what's actually stored rather
    // than preserving them — a cancel must fully revert the service flip, not keep it over reverted values.
    private func cancelCredentialBoundary() {
        pendingBoundaryConnection = nil
        draft = Self.draft(
            from: connection,
            apiKey: draft.apiKey,
            modelSuggestions: modelSuggestions,
            modelDiscoveryState: modelDiscoveryState)
    }

    private func testWhatIsShown() {
        guard edits.commitAll(), pendingBoundaryConnection == nil else { return }
        onTest()
    }

    private func fetchModels(apiKey: String?) {
        let updated = draft.connection(id: connection.id, keyRef: connection.keyRef)
        onFetchModels(updated, apiKey)
    }
}

// Read-only preview with one CTA (Add Service); pressing it persists a seeded connection and swaps this
// preview for that connection's live editor. No fields, test, or destructive controls here — the
// connection is finished and tested in the editor after it exists.
private struct AIServiceStarterPreview: View {
    let preset: ConnectionPreset
    let onAdd: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("NEW AI SERVICE")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                PaneDetailHeader(
                    systemImage: "wand.and.stars",
                    title: preset.name,
                    subtitle: subtitle)

                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        Text("Endpoint").foregroundStyle(.secondary)
                        Text(preset.isCustom ? "You provide the URL" : "Known — no URL to enter")
                    }
                    GridRow {
                        Text("Sign-in").foregroundStyle(.secondary)
                        Text(signInDescription)
                    }
                    GridRow {
                        Text("Model").foregroundStyle(.secondary)
                        Text(preset.defaultModel.isEmpty
                            ? "You choose after connecting"
                            : "Defaults to \(preset.defaultModel) — changeable")
                    }
                }
                .font(.callout)

                Divider()

                Button("Add Service", action: onAdd)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(AccessibilityID.Settings.AI.Preview.add(preset.id))
                Text(addFooter)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var subtitle: String {
        if preset.isManaged {
            return switch preset.defaultAuthMethod {
            case .none: "A hosted OpenAI-compatible service — no key needed."
            case .tokenCommand: "A hosted OpenAI-compatible service — signs in with a token command."
            case .apiKey: "A hosted OpenAI-compatible service — connect with your key."
            }
        }
        return "Connect with your own \(preset.name) account."
    }

    private var signInDescription: String {
        switch preset.defaultAuthMethod {
        case .none: "None needed"
        case .tokenCommand: "A command that prints a token"
        case .apiKey:
            preset.isManaged && preset.allowedAuthMethods.contains(.tokenCommand)
                ? "Your own API key or a token command"
                : "Your own API key"
        }
    }

    private var addFooter: String {
        switch preset.defaultAuthMethod {
        case .apiKey:
            "Adds \(preset.name) to Your Services. Paste your key and Test it there — text is sent only when a mode uses it."
        case .tokenCommand, .none:
            "Adds \(preset.name) to Your Services. Test it there — text is sent only when a mode uses it."
        }
    }
}
