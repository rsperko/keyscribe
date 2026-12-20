import SwiftUI
import KeyScribeKit

struct AIConnectionDraftEditor: View {
    enum Presentation {
        case onboarding
        case settings
        case speech
    }

    let presentation: Presentation
    @Binding var draft: AIConnectionDraft
    let hasStoredKey: Bool
    let permits: (Connection) -> Bool
    var dependentModeNames: [String] = []
    var usedForSpeech = false
    var speechModel: String? = nil
    var hasSavedSpeechModel = false
    var speechDestinationCaption: String? = nil
    var speech: CloudSpeechEditorContent? = nil
    let testState: ConnectionTestState?
    var reasoningSummary: String? = nil
    var autofocusName = false
    let onCommit: (AIConnectionDraft, String?) -> Void
    let onFetchModels: (String?) -> Void
    var onTest: (() -> Void)?
    var onConsumeFocus: () -> Void = {}
    var onDelete: (() -> Void)?
    var edits: PendingEdits?
    @State private var replacingAPIKey = false
    @State private var connectionOptionsExpanded = false
    @State private var rewriteSettingsExpanded = false
    @State private var modelInputIssue: UserInputValidation.Issue?
    @State private var typedModel: String?
    @State private var outputRoomInputIssue: UserInputValidation.Issue?

    var body: some View {
        switch presentation {
        case .onboarding:
            onboardingBody
        case .settings:
            settingsBody
        case .speech:
            speechBody
        }
    }

    private var onboardingBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            serviceRows
            if draft.selectedPreset.isCustom {
                thinDivider
                endpointRows
            }
            thinDivider
            authenticationRows
            thinDivider
            modelRows
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private var settingsBody: some View {
        Form {
            Section {
                PaneDetailHeader(
                    systemImage: "wand.and.stars",
                    title: draft.name,
                    subtitle: serviceLabel(draft.connection(id: "draft", keyRef: "draft")),
                    badges: { PaneBadge(connectionStatus.text, kind: connectionStatus.kind, systemImage: connectionStatus.icon) })
            }
            Section("Connection") {
                textRow("Service name", value: draft.name, prompt: "My AI service", validation: UserInputValidation.nameIssue) { draft.name = $0 }
                    .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.name)
                credentialFields
            }
            if let speechModel {
                Section("Models") {
                    speechModelRow(speechModel)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Rewrite")
                        modelRows
                    }
                }
            } else {
                Section("Model") {
                    modelRows
                }
            }
            if onTest != nil {
                Section {
                    connectionTest
                }
            }
            Section {
                DisclosureSection(
                    isExpanded: $connectionOptionsExpanded,
                    hasError: connectionOptionsError,
                    headerID: AccessibilityID.Settings.AI.Editor.connectionOptions
                ) {
                    DisclosureSummaryLabel(title: "Connection options", summary: connectionOptionsSummary)
                } content: {
                    serviceTypeRow
                    if draft.selectedPreset.isCustom {
                        endpointRows
                    }
                    destinationCaption
                    if draft.selectedPreset.isCustom || draft.selectedPreset.offersAuthChoice {
                        authenticationMechanismRow
                    }
                }
            }
            Section {
                DisclosureSection(
                    isExpanded: $rewriteSettingsExpanded,
                    hasError: draft.outputRoomIssue != nil || outputRoomInputIssue != nil,
                    headerID: AccessibilityID.Settings.AI.Editor.rewriteSettings
                ) {
                    DisclosureSummaryLabel(
                        title: "Rewrite settings",
                        summary: ReasoningReport.preferenceName(draft.params.reasoning))
                } content: {
                    reasoningRow
                    outputRoomRow
                }
            }
            Section("Used by") {
                usedByRow
                Text(usedForSpeech
                     ? "Every dictation's voice goes to this provider while it is your speech model. Cloud rewrite sends text to it only when a mode explicitly selects it."
                     : "Cloud rewrite sends text to this named provider only when a mode explicitly selects it.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let onDelete {
                Section {
                    HStack {
                        Spacer()
                        PaneDeleteButton(title: "Delete AI Service", action: onDelete)
                            .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.delete)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 16)
        .padding(.horizontal, 8)
        .onAppear {
            if autofocusName { onConsumeFocus() }
            normalizeAuthForProvider()
        }
        .onChange(of: draft.model) { typedModel = nil }
    }

    private var speechBody: some View {
        Form {
            Section {
                PaneDetailHeader(
                    systemImage: "cloud",
                    title: draft.name,
                    subtitle: speechSubtitle,
                    badges: { PaneBadge(connectionStatus.text, kind: connectionStatus.kind, systemImage: connectionStatus.icon) })
            }
            Section("Connection") {
                textRow("Service name", value: draft.name, prompt: "My speech service", validation: UserInputValidation.nameIssue) { draft.name = $0 }
                    .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.name)
                if draft.selectedPreset.isCustom {
                    endpointRows
                    destinationCaption
                    authenticationMechanismRow
                }
                credentialFields
            }
            if let speech {
                CloudSpeechModelSection(content: speech, edits: edits)
            }
            if onTest != nil {
                Section {
                    connectionTest
                }
            }
            if let speech {
                CloudSpeechUseSection(content: speech)
            }
            Section("Used by") {
                usedByRow
            }
            if let onDelete {
                Section {
                    HStack {
                        Spacer()
                        PaneDeleteButton(title: "Delete Cloud Model", action: onDelete)
                            .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.Editor.delete)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 16)
        .padding(.horizontal, 8)
        .onAppear { normalizeAuthForProvider() }
    }

    private func speechModelRow(_ model: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Speech")
                Spacer()
                Text(model).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text(usedForSpeech
                 ? "Used for every dictation. Change or test it in Speech Models."
                 : "Saved in Speech Models, not in use. Change or test it there.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.speechModel)
    }

    private var connectionTest: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if let onTest {
                    Button("Test Connection", action: onTest)
                        .disabled(testState == .testing || !canTest)
                        .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.testConnection)
                }
                if testState == .testing { ProgressView().controlSize(.small) }
                testStatus
                Spacer()
            }
            if case .failed(let message) = testState { IssueText(message) }
            if testState == .passed, let reasoningSummary {
                Text(reasoningSummary).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.reasoningSummary)
            }
            if let testDisabledReason {
                Text(testDisabledReason).font(.caption).foregroundStyle(.secondary)
            }
            if presentation == .speech {
                Text(CloudSpeechSetupCopy.testNote)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var speechSubtitle: String {
        let host = CloudSpeechRequest.endpoint(for: draft.connection(id: "draft", keyRef: "draft"))?.host
        return host.map { "Cloud speech model · \($0)" } ?? "Cloud speech model"
    }

    private var canTest: Bool {
        guard presentation == .speech else {
            return shownDraft.canTestInSettings(hasStoredKey: hasStoredKey, permits: permits)
        }
        return testDisabledReason == nil
    }

    private var testDisabledReason: String? {
        guard presentation == .speech else {
            let reason = shownDraft.testDisabledReasonInSettings(hasStoredKey: hasStoredKey, permits: permits)
            if speechModel != nil, reason != nil, shownDraft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Tests rewrite. Choose a rewrite model first; speech is tested in Speech Models."
            }
            return reason
        }
        return draft.hasUnsavedAPIKey ? "Typed key is not saved yet." : speech?.testBlocker
    }

    @ViewBuilder private var serviceRows: some View {
        textRow("Service name", value: draft.name, prompt: "My AI service", validation: UserInputValidation.nameIssue) { draft.name = $0 }
            .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.name)
        if presentation == .onboarding { thinDivider }
        serviceTypeRow
    }

    private var serviceTypeRow: some View {
        HStack {
            Text("Service type")
            Spacer()
            Picker("Service", selection: presetBinding) {
                ForEach(presetOptions) { preset in
                    Text(preset.pickerLabel).tag(preset.id)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 230, alignment: .trailing)
            .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.provider)
        }
    }

    @ViewBuilder private var destinationCaption: some View {
        if let speechDestinationCaption { Text(speechDestinationCaption).font(.caption).foregroundStyle(.secondary) }
    }

    // Lineup plus the draft's current preset — a connection that resolved to a preset this build's catalog
    // omits (Custom in a restricted lineup) must stay selectable, not leave the picker without its selection.
    private var presetOptions: [ConnectionPreset] {
        var presets = ConnectionPreset.all
        let current = draft.selectedPreset
        if !presets.contains(where: { $0.id == current.id }) { presets.append(current) }
        return presets
    }

    @ViewBuilder private var usedByRow: some View {
        let users = (usedForSpeech ? ["Speech (every dictation)"] : []) + dependentModeNames
        Text(users.isEmpty ? (presentation == .speech ? "Not in use" : "No modes yet") : users.joined(separator: ", "))
            .foregroundStyle(users.isEmpty ? .tertiary : .secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var endpointRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            textRow("Base URL", value: draft.baseURL, prompt: "Required", validation: UserInputValidation.endpointIssue) { draft.baseURL = $0 }
                .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.baseURL)
            Text(presentation == .speech ? "Example: http://192.168.1.20:8000/v1" : "Example: http://127.0.0.1:11234/v1")
                .font(.caption).foregroundStyle(.secondary)
            if draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                requiredLabel("Base URL is required.")
            } else if let issue = draft.baseURLIssue {
                IssueText(issue.message)
            }
        }
    }

    @ViewBuilder private var authenticationRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            authenticationMechanismRow
            credentialFields
        }
    }

    @ViewBuilder private var authenticationMechanismRow: some View {
        if !draft.selectedPreset.isManaged || draft.selectedPreset.offersAuthChoice {
            let segments = authSegments
            HStack {
                Text("Sign in with")
                Spacer()
                Picker("Credential", selection: authMethodBinding) {
                    ForEach(segments, id: \.self) { method in
                        Text(authMethodLabel(method)).tag(method)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: segments.count > 2 ? 310 : 220)
                .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.auth)
            }
        }
    }

    // Preset's allowed methods plus the draft's current one — a connection whose TOML carries a method the
    // preset no longer offers must stay selectable, not vanish.
    private var authSegments: [Connection.AuthMethod] {
        var methods = draft.selectedPreset.allowedAuthMethods
        let current = draft.effectiveAuthMethod
        if !methods.contains(current) { methods.append(current) }
        return methods
    }

    private func authMethodLabel(_ method: Connection.AuthMethod) -> String {
        switch method {
        case .none: "No Auth"
        case .apiKey: "API Key"
        case .tokenCommand: "Command"
        }
    }

    @ViewBuilder private var credentialFields: some View {
        switch draft.effectiveAuthMethod {
        case .none:
            Label("No Authorization header", systemImage: "globe")
                .font(.caption).foregroundStyle(.secondary)
        case .apiKey:
            apiKeyFields
        case .tokenCommand:
            tokenCommandFields
        }
    }

    private var apiKeyFields: some View {
        VStack(alignment: .leading, spacing: presentation == .onboarding ? 4 : 8) {
            if presentation == .onboarding {
                HStack {
                    Text("API key")
                    Spacer()
                    SecureField("API key", text: apiKeyBinding, prompt: Text("Paste API key"))
                        .labelsHidden()
                        .multilineTextAlignment(.leading)
                        .textFieldStyle(.plain)
                        .frame(maxWidth: 260)
                        .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.apiKey)
                }
                if !hasStoredKey, !draft.hasUnsavedAPIKey {
                    requiredLabel("Add an API key to connect.")
                } else if let issue = draft.apiKeyIssue {
                    IssueText(issue.message)
                }
                HStack {
                    Label("Stored when you connect", systemImage: "key")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    keysLink
                }
            } else {
                if hasStoredKey && !draft.hasUnsavedAPIKey && !replacingAPIKey {
                    HStack {
                        Label("API key saved", systemImage: "key.fill")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Replace key…") { replacingAPIKey = true }
                            .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.replaceKey)
                    }
                } else {
                    HStack {
                        Text("API key")
                        Spacer()
                        SecureField("API key", text: apiKeyBinding, prompt: Text("Paste API key"))
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .textFieldStyle(.plain)
                            .frame(maxWidth: 360)
                            .onSubmit(saveKey)
                            .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.apiKey)
                    }
                    HStack {
                        if draft.hasUnsavedAPIKey {
                            Label("Unsaved API key", systemImage: "exclamationmark.circle.fill")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if let issue = draft.apiKeyIssue {
                            IssueText(issue.message)
                        }
                        Spacer()
                        Button("Save key", action: saveKey)
                            .disabled(!draft.hasUnsavedAPIKey || draft.apiKeyIssue != nil)
                            .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.saveKey)
                    }
                }
                HStack {
                    Text(draft.selectedPreset.isCustom
                         ? "Use No Auth if this endpoint accepts unauthenticated requests."
                         : "Hosted providers require a saved key.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    keysLink
                }
            }
        }
    }

    @ViewBuilder private var keysLink: some View {
        if let url = draft.selectedPreset.keysURL {
            Link("Get an API key", destination: url)
                .font(.caption)
                .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.getKeyLink)
        }
    }

    private var tokenCommandFields: some View {
        VStack(alignment: .leading, spacing: presentation == .onboarding ? 4 : 6) {
            textRow(
                "Command",
                value: draft.tokenCommand,
                prompt: "Command that prints a token", validation: { UserInputValidation.identifierIssue($0, required: true) }
            ) { value in
                draft.authMethod = .tokenCommand
                draft.tokenCommand = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.tokenCommand)
            if draft.tokenCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                requiredLabel(
                    presentation == .onboarding
                    ? "Enter the command that prints a fresh token or key."
                    : "Enter the command that prints a fresh bearer token.")
            } else if let issue = draft.tokenCommandIssue {
                IssueText(issue.message)
            }
            Text(presentation == .onboarding
                 ? "stdout: raw token or JSON token fields."
                 : "Runs before requests. stdout can be a raw token or JSON containing access_token, token, id_token, or status.token.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var modelRows: some View {
        VStack(alignment: .leading, spacing: presentation == .onboarding ? 4 : 6) {
            modelComboRow
            if let modelInputIssue {
                IssueText(modelInputIssue.message)
            } else if shownDraft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if hasSavedSpeechModel {
                    Text("Not set. Choose a model to use this service for a mode's rewrite.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    requiredLabel("Model ID is required.")
                }
            } else if let issue = shownDraft.modelIssue {
                IssueText(issue.message)
            }
            HStack {
                Button(draft.isFetchingModels ? "Finding models" : "Find models") {
                    onFetchModels(draft.requestAPIKey)
                }
                .disabled(fetchModelsDisabled)
                .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.fetchModels)
                if draft.isFetchingModels { ProgressView().controlSize(.small) }
                Spacer()
                modelDiscoveryStatus
            }
            if let reason = modelFetchDisabledReason {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var modelComboRow: some View {
        let combo = ModelComboBox(
            text: $draft.model, items: draft.availableModels,
            prompt: "Choose or type a model ID",
            validation: { UserInputValidation.identifierIssue($0, required: !hasSavedSpeechModel) },
            onValidationIssue: { modelInputIssue = $0 },
            edits: edits,
            onTyping: typed,
            onCommit: { commit(nil) })
            .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.model)
        return Group {
            switch presentation {
            case .onboarding:
                HStack {
                    Text("Model")
                    Spacer()
                    combo.frame(maxWidth: 420)
                }
            case .settings, .speech:
                combo.frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private var modelDiscoveryStatus: some View {
        switch draft.modelDiscoveryState {
        case .loaded where !draft.availableModels.isEmpty:
            Text("\(draft.availableModels.count) found").font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.foundModel)
        case .failed(let message):
            IssueText(message, severity: .advisory)
                .lineLimit(1)
        default:
            EmptyView()
        }
    }

    private func textRow(_ title: String, value: String, prompt: String? = nil, validation: ((String) -> UserInputValidation.Issue?)? = nil, update: @escaping (String) -> Void) -> some View {
        Group {
            switch presentation {
            case .onboarding:
                HStack {
                    Text(title)
                    Spacer()
                    TextField("", text: Binding(
                        get: { value },
                        set: { update($0); commit(nil) }
                    ), prompt: prompt.map(Text.init))
                        .labelsHidden()
                        .accessibilityLabel(title)
                        .multilineTextAlignment(.leading)
                        .textFieldStyle(.plain)
                        .frame(maxWidth: 260)
                }
            case .settings, .speech:
                CommittedTextField(title, text: value, prompt: prompt, autofocus: title == "Service name" && autofocusName, validation: validation, edits: edits) { next in
                    update(next)
                    commit(nil)
                }
            }
        }
    }

    private var thinDivider: some View {
        Divider().padding(.vertical, 6)
    }

    private var presetBinding: Binding<String> {
        Binding(
            get: { draft.selectedPreset.id },
            set: { id in
                guard let preset = presetOptions.first(where: { $0.id == id }) else { return }
                draft.applyPreset(preset, updateDefaultName: presentation == .onboarding)
                commit(nil)
            })
    }

    private var authMethodBinding: Binding<Connection.AuthMethod> {
        Binding(
            get: { draft.effectiveAuthMethod },
            set: { value in
                draft.changeAuthMethod(to: value)
                commit(nil)
            })
    }

    private var apiKeyBinding: Binding<String> {
        Binding(
            get: { draft.apiKey },
            set: { draft.apiKey = $0 })
    }

    private var fetchModelsDisabled: Bool {
        draft.isFetchingModels || (presentation == .onboarding
            ? !draft.canFetchModelsForSetup
            : !draft.canFetchModelsInSettings(hasStoredKey: hasStoredKey, permits: permits))
    }

    private var modelFetchDisabledReason: String? {
        switch presentation {
        case .onboarding:
            draft.setupModelFetchDisabledReason
        case .settings, .speech:
            draft.modelFetchDisabledReasonInSettings(hasStoredKey: hasStoredKey, permits: permits)
        }
    }

    @ViewBuilder private var testStatus: some View {
        switch testState {
        case .testing:
            Text("Testing…").font(.caption).foregroundStyle(.secondary)
        case .passed:
            Label("Connection works", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green)
        case .failed:
            Label("Could not connect", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.red)
        case nil:
            EmptyView()
        }
    }

    private var reasoningRow: some View {
        SettingRow(
            title: "Reasoning",
            result: reasoningStatus,
            help: ReasoningChoices.caption(support: draft.reasoningSupport)
                + " Model default sends no setting and lets the model decide.",
            combinesAccessibilityChildren: false,
            controlBelowLabel: true
        ) {
            Picker("Reasoning", selection: Binding(
                get: { draft.params.reasoning },
                set: { draft.params.reasoning = $0; commit(nil) }
            )) {
                ForEach(draft.reasoningOptions, id: \.storedValue) { option in
                    Text(ReasoningReport.preferenceName(option)).tag(option)
                }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.reasoning)
        }
    }

    private var reasoningStatus: String? {
        guard ReasoningChoices.isListed(draft.params.reasoning, support: draft.reasoningSupport) else {
            return "Not listed for this model"
        }
        return draft.reasoningSupport?.publishesReasoning == true ? nil : "Supported levels unknown"
    }

    private var outputRoomRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            CommittedTextField(
                "Minimum output allowance", text: String(draft.params.maxTokens), suffix: "tokens",
                validation: UserInputValidation.outputRoomIssue,
                onIssueChange: { outputRoomInputIssue = $0 },
                edits: edits
            ) { next in
                guard let value = Int(next.trimmingCharacters(in: .whitespacesAndNewlines)),
                      value >= Connection.Params.minimumMaxTokens else { return }
                draft.params.maxTokens = value
                commit(nil)
            }
            .accessibilityIdentifier(AccessibilityID.Settings.AI.Editor.outputRoom)
            Text(outputRoomCaption).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var outputRoomCaption: String {
        var caption = "\(Branding.appName) increases this for longer dictations and reasoning. Increase it if rewrites are cut off."
        if let ceiling = draft.outputCeiling { caption += " This model's limit is \(ceiling.formatted())." }
        if outputRoomInputIssue != nil { caption += " Rewrites use \(draft.params.maxTokens.formatted()) until a valid number is entered." }
        return caption
    }

    private var connectionOptionsSummary: String {
        draft.selectedPreset.isCustom ? "Custom endpoint and sign-in" : "Change service type"
    }

    // Base URL lives inside the collapsed "Connection options" section, so a cleared endpoint must raise
    // the section's dot and auto-expand it — otherwise the required message hides behind the header.
    private var connectionOptionsError: Bool {
        draft.selectedPreset.isCustom
            && draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var connectionStatus: (text: String, icon: String, kind: PaneBadge.Kind) {
        switch testState {
        case .passed: ("Ready", "checkmark.circle.fill", .prominent)
        case .testing: ("Testing", "ellipsis.circle", .neutral)
        case .failed: ("Needs attention", "exclamationmark.triangle.fill", .warning)
        case nil: untestedStatus
        }
    }

    // Reports sign-in shape, not "No key" — a no-auth or token-command service used to always show
    // "No key" here, contradicting its own auth row.
    private var untestedStatus: (text: String, icon: String, kind: PaneBadge.Kind) {
        switch draft.effectiveAuthMethod {
        case .none: ("No auth", "globe", .neutral)
        case .tokenCommand: ("Token command", "terminal", .neutral)
        case .apiKey: hasStoredKey ? ("Key saved", "key.fill", .neutral) : ("No key", "key", .neutral)
        }
    }

    private func saveKey() {
        guard draft.hasUnsavedAPIKey, draft.apiKeyIssue == nil else { return }
        draft.authMethod = .apiKey
        draft.tokenCommand = ""
        let key = draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        commit(key)
        draft.apiKey = ""
        replacingAPIKey = false
    }

    private func normalizeAuthForProvider() {
        guard presentation != .onboarding, draft.provider != .openaiCompatible, draft.authMethod == .none else { return }
        draft.authMethod = .apiKey
        draft.tokenCommand = ""
        commit(nil)
    }

    private var shownDraft: AIConnectionDraft {
        var shown = draft
        if let typedModel { shown.model = typedModel }
        return shown
    }

    private func typed(_ model: String) {
        switch presentation {
        case .onboarding: draft.model = model
        case .settings, .speech: typedModel = model
        }
    }

    private func commit(_ apiKey: String?) {
        guard presentation != .onboarding else { return }
        onCommit(draft, apiKey)
    }
}
