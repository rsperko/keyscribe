import SwiftUI
import KeyScribeKit

struct CloudSpeechEditorContent {
    struct Backup: Identifiable {
        let id: String
        let label: String
    }

    let row: CloudSpeechModelsModel.Row
    let model: String
    let isCurrent: Bool
    let testBlocker: String?
    let useBlocker: String?
    let backupID: String
    let backups: [Backup]
    let setModel: @MainActor @Sendable (String) -> Void
    let use: () -> Void
    let useOnThisMac: () -> Void
    let setBackup: @MainActor @Sendable (String) -> Void
}

struct CloudSpeechModelEditor: View {
    @ObservedObject var cloud: CloudSpeechModelsModel
    let row: CloudSpeechModelsModel.Row
    let backups: [CloudSpeechEditorContent.Backup]
    let onDelete: () -> Void

    var body: some View {
        let services = cloud.aiServices
        AIServiceEditor(
            presentation: .speech,
            connection: row.connection,
            hasKey: services.hasKey(row.connection),
            permits: services.permits,
            dependentModeNames: services.dependentModeNames(of: row.connection),
            usedForSpeech: cloud.isCurrent(row.id),
            speech: content,
            testState: cloud.testStates[row.id],
            modelSuggestions: [],
            modelDiscoveryState: nil,
            onUpdate: { services.update($0, apiKey: $1) },
            onBoundaryUpdate: services.updateAcrossCredentialBoundary,
            speechDestinationCaption: services.speechDestinationCaption(for: row.connection),
            speechDestinationWarning: { services.speechDestinationWarning(from: row.connection, to: $0) },
            onFetchModels: { _, _ in },
            onTest: { [cloud, id = row.id] in Task { await cloud.test(id) } },
            onDelete: onDelete)
    }

    private var content: CloudSpeechEditorContent {
        let id = row.id
        return CloudSpeechEditorContent(
            row: row,
            model: cloud.modelDraft(for: id),
            isCurrent: cloud.isCurrent(id),
            testBlocker: cloud.setupIssue(for: id),
            useBlocker: cloud.useBlocker(for: id),
            backupID: cloud.backupID,
            backups: backups,
            setModel: { [cloud] in cloud.setModel($0, for: id) },
            use: { [cloud] in cloud.use(id) },
            useOnThisMac: { [cloud] in cloud.useOnThisMac() },
            setBackup: { [cloud] in cloud.setBackup($0) })
    }
}

struct CloudSpeechModelSection: View {
    let content: CloudSpeechEditorContent
    let edits: PendingEdits?

    var body: some View {
        Section("Model") {
            if let offered = content.row.offeredModels {
                Picker("Model", selection: Binding(get: { content.model }, set: { content.setModel($0) })) {
                    ForEach(offered, id: \.self) { Text($0).tag($0) }
                }
                .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.Editor.model)
                Text("Only models tested with \(Branding.appName) are offered.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    CommittedTextField(
                        "Model", text: content.model, prompt: "Model name, such as whisper-1",
                        validation: { UserInputValidation.identifierIssue($0, required: true) },
                        edits: edits, commit: content.setModel)
                        .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.Editor.model)
                    if content.model.isEmpty {
                        requiredLabel("Model name is required.")
                    } else if content.row.isSaved, content.row.choice.model != content.model {
                        IssueText(
                            "Dictation keeps using \(content.row.choice.model) until \(content.model) passes the test.",
                            severity: .advisory)
                    }
                    Text("Added once Test Connection passes: the speech clip must come back as text and the silent clip as nothing.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct CloudSpeechUseSection: View {
    let content: CloudSpeechEditorContent

    var body: some View {
        Section("Speech for dictation") {
            CloudSpeechDisclosure(
                host: content.row.host, providerName: content.row.providerName,
                usesHTTP: content.row.usesHTTP, pricingURL: content.row.pricingURL)
            if content.isCurrent {
                HStack {
                    Label("Current — used for every dictation", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Use On This Mac", action: content.useOnThisMac)
                        .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.Editor.useOnThisMac)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Backup on this Mac", selection: Binding(get: { content.backupID }, set: { content.setBackup($0) })) {
                        ForEach(content.backups) { Text($0.label).tag($0.id) }
                    }
                    .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.Editor.backup)
                    Text("Transcribes on this Mac when the cloud model can't take a dictation: a password field, no network, a recording too long to send, or a failed request.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Button("Use This Model", action: content.use)
                        .buttonStyle(.borderedProminent)
                        .disabled(content.useBlocker != nil)
                        .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.Editor.use)
                    if let blocker = content.useBlocker {
                        Text(blocker).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct CloudSpeechDisclosure: View {
    let host: String?
    let providerName: String?
    let usesHTTP: Bool
    let pricingURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(CloudSpeechSetupCopy.disclosure(host: host, providerName: providerName))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if usesHTTP, let host {
                IssueText(CloudSpeechSetupCopy.unencrypted(host: host), severity: .advisory, font: .callout)
            }
            if let pricingURL {
                Link("\(providerName ?? "Provider") pricing", destination: pricingURL)
                    .font(.callout)
                    .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.Editor.pricing)
            }
        }
    }
}

struct SpeechForDictationCard: View {
    let current: String
    let backup: String?
    let onUseOnThisMac: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Speech for dictation")
            fact("Current", current, id: AccessibilityID.Settings.Speech.Cloud.cardCurrent)
            if let backup {
                fact("Backup on this Mac", backup, id: AccessibilityID.Settings.Speech.Cloud.cardBackup)
            }
            if let onUseOnThisMac {
                Button("Use On This Mac", action: onUseOnThisMac)
                    .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.useOnThisMac)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.card)
    }

    private func fact(_ label: String, _ value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}

struct AddCloudModelChooser: View {
    enum Choice: Hashable {
        case preset(String)
        case existing(String)
    }

    let presets: [ConnectionPreset]
    let existing: [Connection]
    let savedSignIns: (ConnectionPreset) -> [Connection]
    let onAddPreset: (ConnectionPreset) -> Void
    let onAddExisting: (Connection) -> Void
    let onCancel: () -> Void
    @State private var selection: Choice?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Cloud Model").font(.title2.bold())
            Text("Choose a provider, then finish setup and test the connection.")
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 16) {
                List(selection: $selection) {
                    Section("Providers") {
                        ForEach(presets, id: \.presetChoice) { preset in
                            Text(preset.pickerLabel).tag(preset.presetChoice)
                        }
                    }
                    if !existing.isEmpty {
                        Section("Your AI Services") {
                            ForEach(existing, id: \.existingChoice) { connection in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(connection.name)
                                    Text(serviceLabel(connection)).font(.caption).foregroundStyle(.secondary)
                                }
                                .tag(connection.existingChoice)
                            }
                        }
                    }
                }
                .frame(width: 250)
                .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.chooserList)
                preview
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.chooserCancel)
            }
        }
        .padding(24)
        .frame(width: 760, height: 580)
        .onAppear { if selection == nil { selection = presets.first.map { .preset($0.id) } } }
    }

    @ViewBuilder private var preview: some View {
        switch selection {
        case .preset(let id):
            if let preset = presets.first(where: { $0.id == id }) {
                CloudSpeechStarterPreview(
                    preset: preset, savedSignIns: savedSignIns(preset),
                    onAddSaved: onAddExisting) { onAddPreset(preset) }
                    .id([id] + savedSignIns(preset).map(\.id))
            }
        case .existing(let id):
            if let connection = existing.first(where: { $0.id == id }) {
                CloudSpeechStarterPreview(connection: connection) { onAddExisting(connection) }
                    .id(id)
            }
        case nil:
            EmptyView()
        }
    }
}

private extension ConnectionPreset {
    var presetChoice: AddCloudModelChooser.Choice { .preset(id) }
}

private extension Connection {
    var existingChoice: AddCloudModelChooser.Choice { .existing(id) }
}

struct CloudSpeechStarterPreview: View {
    let title: String
    let subtitle: String
    let endpoint: String
    let signIn: String
    let model: String
    let host: String?
    let providerName: String?
    let usesHTTP: Bool
    let pricingURL: URL?
    let footer: String
    let addID: String
    let savedSignIns: [Connection]
    let onAddSaved: (Connection) -> Void
    let onAdd: () -> Void
    @State private var savedSignInID: String?

    init(
        preset: ConnectionPreset, savedSignIns: [Connection] = [], onAddSaved: @escaping (Connection) -> Void = { _ in },
        onAdd: @escaping () -> Void
    ) {
        let host = CloudSpeechSetupCopy.host(for: preset)
        title = preset.pickerLabel
        subtitle = preset.isCustom
            ? "A server you run or choose, such as a Whisper server on your network."
            : "Transcribe with your own \(preset.name) account."
        endpoint = host ?? "You provide the URL"
        signIn = preset.isCustom ? "None, an API key, or a command" : "Your own API key"
        model = Self.modelDescription(for: preset.provider)
        self.host = host
        providerName = preset.isCustom ? nil : preset.name
        usesHTTP = false
        pricingURL = CloudSpeechSetupCopy.pricingURL(for: preset.provider)
        footer = preset.isCustom
            ? "Adds it to Cloud. Enter the server's URL and model name, then test it there."
            : "Adds \(preset.name) to Cloud. Paste your key and test it there."
        addID = AccessibilityID.Settings.Speech.Cloud.addPreset(preset.id)
        self.savedSignIns = savedSignIns
        self.onAddSaved = onAddSaved
        self.onAdd = onAdd
        _savedSignInID = State(initialValue: savedSignIns.first?.id)
    }

    init(connection: Connection, onAdd: @escaping () -> Void) {
        let endpoint = CloudSpeechRequest.endpoint(for: connection)
        title = connection.name
        subtitle = "Uses the sign-in already saved in AI Services."
        self.endpoint = endpoint?.host ?? "Its Base URL"
        signIn = switch connection.authMethod {
        case .none: "None needed"
        case .tokenCommand: "Its token command"
        case .apiKey: "Its saved API key"
        }
        savedSignIns = []
        onAddSaved = { _ in }
        model = Self.modelDescription(for: connection.provider)
        host = endpoint?.host
        providerName = CloudSpeechSetupCopy.providerName(for: connection)
        usesHTTP = endpoint?.scheme == "http"
        pricingURL = CloudSpeechSetupCopy.pricingURL(for: connection.provider)
        footer = Self.sharedFooter(connection)
        addID = AccessibilityID.Settings.Speech.Cloud.addExisting(connection.id)
        self.onAdd = onAdd
    }

    private static func sharedFooter(_ connection: Connection) -> String {
        "Adds a cloud model that shares \(connection.name)'s sign-in. Test it there."
    }

    private static func savedSignInLabel(_ connection: Connection) -> String {
        switch connection.authMethod {
        case .none: "\(connection.name), no sign-in needed"
        case .tokenCommand: "\(connection.name)'s token command"
        case .apiKey: "\(connection.name)'s saved API key"
        }
    }

    private var savedSignIn: Connection? {
        savedSignIns.first { $0.id == savedSignInID }
    }

    private func add() {
        if let savedSignIn { onAddSaved(savedSignIn) } else { onAdd() }
    }

    private static func modelDescription(for provider: Connection.Provider) -> String {
        guard let offered = CloudSpeechModels.offered(for: provider)?.first else {
            return "You type its name; it's added once the test passes"
        }
        return "\(offered), tested with \(Branding.appName)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("NEW CLOUD MODEL")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                PaneDetailHeader(systemImage: "cloud", title: title, subtitle: subtitle)

                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        Text("Endpoint").foregroundStyle(.secondary)
                        Text(endpoint)
                    }
                    GridRow {
                        Text("Sign-in").foregroundStyle(.secondary)
                        if savedSignIns.isEmpty {
                            Text(signIn)
                        } else {
                            Picker("Sign-in", selection: $savedSignInID) {
                                ForEach(savedSignIns) { Text(Self.savedSignInLabel($0)).tag(Optional($0.id)) }
                                Text("A different API key").tag(String?.none)
                            }
                            .pickerStyle(.radioGroup)
                            .labelsHidden()
                            .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.signInChoice)
                        }
                    }
                    GridRow {
                        Text("Model").foregroundStyle(.secondary)
                        Text(model)
                    }
                }
                .font(.callout)

                CloudSpeechDisclosure(host: host, providerName: providerName, usesHTTP: usesHTTP, pricingURL: pricingURL)

                Divider()

                Button("Add Model", action: add)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(savedSignIn.map { AccessibilityID.Settings.Speech.Cloud.addExisting($0.id) } ?? addID)
                Text(savedSignIn.map(Self.sharedFooter) ?? footer)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}
