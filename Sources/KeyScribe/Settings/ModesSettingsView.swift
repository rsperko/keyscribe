import AppKit
import SwiftUI
import KeyScribeKit

struct ModesSettingsView: View {
    @ObservedObject var model: ModesSettingsModel
    var brokenConnectionIds: Set<String> = []
    var agentHasError = false
    var cloudSpeechConnection: String? = nil
    var onOpenSpeechModels: () -> Void = {}
    var onEditVocabulary: (String) -> Void = { _ in }
    @EnvironmentObject private var recordingState: HotkeyRecordingState
    @State private var modePendingDelete: Mode?
    @State private var showingAddMode = false
    // The List selection is mirrored through local @State so SwiftUI's selection write never mutates the
    // ObservableObject during a view update (which logs "Publishing changes from within view updates" and
    // re-enters the backing NSTableView). model.selectedID is synced in `.onChange`, which runs outside the
    // update pass.
    @State private var selection: String?

    var body: some View {
        VStack(spacing: 0) {
            if !model.loadFailures.isEmpty {
                ModeLoadFailureBanner(failures: model.loadFailures)
                Divider()
            }
            ModesPaneNotices(model: model, voiceCommands: model.voiceCommands)
            if let applied = model.shownUndoMove {
                HStack {
                    Text(ShortcutMoveCopy(applied.move, notice: nil).done).font(.caption)
                    Spacer()
                    Button("Undo") { model.undoMove() }
                        .accessibilityIdentifier(AccessibilityID.Mode.List.moveShortcutUndo)
                }
                .padding(10)
                Divider()
            }
            paneBody
        }
    }

    private var paneBody: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if let cloudSpeechConnection {
                    ModesCloudSpeechLine(connection: cloudSpeechConnection, onOpen: onOpenSpeechModels)
                    Divider()
                }
                List(selection: $selection) {
                    Section {
                        ForEach(model.modes) { mode in
                            ModeSummaryRow(mode: mode, issue: issue(for: mode), cloudSpeech: cloudSpeechConnection != nil)
                                .tag(mode.id)
                                .accessibilityIdentifier(AccessibilityID.Mode.List.row(mode.id))
                        }
                    } header: {
                        PaneListSectionHeader("Your Modes")
                    }
                }
                .accessibilityIdentifier(AccessibilityID.Mode.List.list)
                .paneListActionBar {
                    Button("Add Mode…", systemImage: "plus") { showingAddMode = true }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier(AccessibilityID.Mode.List.add)
                }
            }
            .disabled(recordingState.isRecording)
            .frame(width: PaneMetrics.listWidth)

            Divider()

            Group {
                if let mode = model.selected {
                    VStack(spacing: 0) {
                        ModeFileNotice(
                            mode: mode, failure: model.loadFailure(for: mode.id),
                            unknownKeys: model.unknownKeys[mode.id] ?? [],
                            onReveal: { model.revealModeFile(mode.id) })
                        Group {
                            if mode.runsVoiceCommands {
                                VoiceCommandsEditorView(
                                    mode: mode, allModes: model.modes, onUpdate: { model.update($0) },
                                    onMoveShortcut: model.proposeMove(to:), model: model.voiceCommands,
                                    onEditVocabulary: { onEditVocabulary(mode.id) },
                                    sharedVocabularyNames: model.sharedVocabularyNames(for: mode),
                                    readsReplies: model.readsAgentReplies,
                                    cloudSpeechConnection: cloudSpeechConnection)
                            } else {
                                ModeEditorView(
                                    mode: mode, allModes: model.modes,
                                    connections: model.connections, fragmentIds: model.fragmentIds,
                                    fragmentNames: model.fragmentNames,
                                    autofocusName: model.lastCreatedId == mode.id,
                                    onUpdate: { model.update($0) },
                                    onAddFragmentFile: model.addFragmentFile(named:),
                                    onLoadFragmentBody: model.fragmentBody,
                                    onSaveFragmentBody: model.saveFragmentBody,
                                    onCloseFragment: model.closeFragment(_:fromMode:),
                                    onRevealFragment: model.revealFragment,
                                    onConsumeFocus: model.consumeCreated,
                                    onDuplicate: { model.duplicate(mode) },
                                    onEditVocabulary: { onEditVocabulary(mode.id) },
                                    onDelete: { modePendingDelete = mode },
                                    agents: model.agents,
                                    sharedVocabularyNames: model.sharedVocabularyNames(for: mode),
                                    cloudSpeechConnection: cloudSpeechConnection)
                            }
                        }
                        .disabled(model.loadFailure(for: mode.id) != nil)
                    }
                    .id(mode.id)
                } else {
                    ContentUnavailableView(
                        "Choose a mode", systemImage: "square.stack.3d.up",
                        description: Text("Select one of your modes to edit it, or add a new one."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { model.reload(); selection = model.selectedID }
        .onChange(of: selection) { _, id in if model.selectedID != id { model.selectedID = id } }
        .onChange(of: model.selectedID) { _, id in if selection != id { selection = id } }
        .sheet(isPresented: $showingAddMode) {
            AddModeChooser(
                templates: model.allTemplates,
                cloudSpeech: cloudSpeechConnection != nil,
                onAddBlank: {
                    model.create()
                    showingAddMode = false
                },
                onAddTemplate: { template in
                    model.materializeTemplate(template.id)
                    showingAddMode = false
                },
                onCancel: { showingAddMode = false })
        }
        .alert(moveCopy?.title ?? "", isPresented: Binding(
            get: { model.pendingMove != nil },
            set: { if !$0 { model.cancelMove() } }))
        {
            Button("Move Shortcut") {
                if moveNotice != nil { model.voiceCommands.notices.acknowledge(.apps) }
                model.confirmMove()
            }
            .accessibilityIdentifier(AccessibilityID.Mode.List.moveShortcutConfirm)
            Button("Cancel", role: .cancel) { model.cancelMove() }
                .accessibilityIdentifier(AccessibilityID.Mode.List.moveShortcutCancel)
        } message: {
            Text(moveCopy?.message ?? "")
        }
        .confirmationDialog(
            "Delete this mode?", isPresented: Binding(
                get: { modePendingDelete != nil },
                set: { if !$0 { modePendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let mode = modePendingDelete { model.delete(mode) }
                modePendingDelete = nil
            }
            .accessibilityIdentifier(AccessibilityID.Mode.List.deleteConfirmConfirm)
            Button("Cancel", role: .cancel) { modePendingDelete = nil }
                .accessibilityIdentifier(AccessibilityID.Mode.List.deleteConfirmCancel)
        } message: {
            Text("\(modePendingDelete?.name ?? "This mode") and its configuration will be removed. This cannot be undone.")
        }
    }

    private var moveNotice: String? {
        guard model.pendingMove?.destination.runsVoiceCommands == true,
              model.voiceCommands.notices.needsAcknowledgment(.apps) else { return nil }
        return VoiceCommandNotices.Kind.apps.message
    }

    private var moveCopy: ShortcutMoveCopy? {
        model.pendingMove.map { ShortcutMoveCopy($0, notice: moveNotice) }
    }

    private func issue(for mode: Mode) -> ModeSummaryIssue? {
        guard mode.enabled else { return nil }
        if mode.id == Mode.agentModeId, agentHasError { return .agentFailed }
        // A trigger the shadowing pass drops means this mode can never start — worth saying in the list,
        // since the trigger row that explains it is only visible once this mode is selected.
        if TriggerKeyConflicts.conflict(for: mode, in: model.registeredModes)?.kind == .unreachable {
            return .triggerUnreachable
        }
        if mode.runsVoiceCommands, VoiceCommandTriggers.isShutOut(model.modes) {
            return .voiceCommandsShutOut
        }
        guard let rewrite = mode.aiRewrite else { return nil }
        if rewrite.connection.isEmpty {
            return .needsService
        }
        if !model.connections.contains(where: { $0.id == rewrite.connection }) {
            return .missingService
        }
        if brokenConnectionIds.contains(rewrite.connection) {
            return .failedService
        }
        return nil
    }
}

private struct ModesCloudSpeechLine: View {
    let connection: String
    let onOpen: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "cloud").foregroundStyle(.secondary)
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    fact.fixedSize()
                    Text("·").foregroundStyle(.tertiary).accessibilityHidden(true)
                    link
                }
                VStack(alignment: .leading, spacing: 2) {
                    fact.fixedSize(horizontal: false, vertical: true)
                    link
                }
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.Mode.List.cloudSpeech)
    }

    private var fact: some View {
        Text(CloudSpeechCopy.everyMode(connection: connection)).foregroundStyle(.secondary)
    }

    private var link: some View {
        Button("Speech Models", action: onOpen)
            .buttonStyle(.link)
            .fixedSize()
            .accessibilityIdentifier(AccessibilityID.Mode.List.cloudSpeechOpen)
    }
}

private struct AddModeChooser: View {
    let templates: [Mode]
    let cloudSpeech: Bool
    let onAddBlank: () -> Void
    let onAddTemplate: (Mode) -> Void
    let onCancel: () -> Void
    @State private var selectedTemplateID: String?

    private var selectedTemplate: Mode? {
        templates.first { $0.id == selectedTemplateID } ?? templates.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Mode").font(.title2.bold())
            Text("Start with a template or make a blank mode.")
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 16) {
                List(selection: $selectedTemplateID) {
                    Section("Start from a template") {
                        ForEach(templates) { template in
                            Text(template.name).tag(template.id)
                        }
                    }
                }
                .frame(width: 220)

                if let template = selectedTemplate {
                    ModeStarterPreview(template: template, cloudSpeech: cloudSpeech) { onAddTemplate(template) }
                } else {
                    ContentUnavailableView("No templates available", systemImage: "square.stack.3d.up")
                }
            }
            Divider()
            HStack {
                Text("Or start with an empty mode.").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .accessibilityIdentifier(AccessibilityID.Mode.List.chooserCancel)
                Button("New Blank Mode", action: onAddBlank)
            }
        }
        .padding(24)
        .frame(width: 760, height: 560)
        .onAppear { selectedTemplateID = templates.first?.id }
    }
}

private struct ModeStarterPreview: View {
    let template: Mode
    let cloudSpeech: Bool
    let onAdd: () -> Void

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                Text("STARTER MODE")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                PaneDetailHeader(
                    systemImage: "square.stack.3d.up",
                    title: template.name,
                    subtitle: ModeStore.templateSummary(for: template.id))

                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        Text("How to use").foregroundStyle(.secondary)
                        Text(ModeSummary.whenRuns(template))
                    }
                    GridRow {
                        Text("Runs").foregroundStyle(.secondary)
                        Text(DataBoundary(mode: template, cloudSpeech: cloudSpeech).templateRunsLabel)
                    }
                }
                .font(.callout)

                if let example = ModeStore.templateExample(for: template.id) {
                    ExampleCard(heard: example.heard, result: example.result)
                }

                Divider()

                Button("Add Mode", action: onAdd)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(AccessibilityID.Mode.Preview.add(template.id))
                Text("Added modes start Disabled — review the settings, then turn it on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}

struct ExampleCard: View {
    let heard: String
    let result: String
    var resultLabel = "You get"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row(label: "You say", text: heard, style: AnyShapeStyle(.secondary))
            row(label: resultLabel, text: result, style: AnyShapeStyle(.primary))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private func row(label: String, text: String, style: AnyShapeStyle) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.callout).foregroundStyle(style)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// Surfaces a malformed mode file instead of letting it vanish (a silent routing change). A mode with a prior
// good copy keeps running on it; one that never loaded is skipped.
private struct ModeLoadFailureBanner: View {
    let failures: [ModeStore.LoadFailure]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(failures, id: \.id) { failure in
                IssueText(failure.usedLastKnownGood
                    ? "“\(failure.id)” has an error in its file — still running its last working version. Fix the file to apply changes. \(failure.message)"
                    : "“\(failure.id)” couldn’t be loaded and was skipped. Check its file under Application Support. \(failure.message)",
                    severity: failure.usedLastKnownGood ? .advisory : .failure, font: .callout)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.orange.opacity(0.12))
    }
}

// A mode running on its last working version is read-only here: any save would replace the user's broken
// edit with that version. Keys the decoder never read are named, since editing them does nothing.
private struct ModeFileNotice: View {
    let mode: Mode
    let failure: ModeStore.LoadFailure?
    let unknownKeys: [UnknownConfigKey]
    let onReveal: () -> Void

    var body: some View {
        if failure != nil || !unknownKeys.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if let failure {
                    IssueText(
                        "\(mode.id).toml has an error, so this mode can’t be changed here until the file is fixed. \(failure.message)",
                        font: .callout)
                }
                if !unknownKeys.isEmpty {
                    IssueText(
                        "\(Branding.appName) doesn’t read \(unknownKeys.map(\.description).joined(separator: ", ")) in \(mode.id).toml, so it has no effect. Fix or remove it in the file before changing this mode here, so it isn’t deleted.",
                        severity: .advisory, font: .callout)
                }
                Button("Show in Finder", action: onReveal)
                    .accessibilityIdentifier(AccessibilityID.Mode.Editor.revealFile)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .accessibilityIdentifier(AccessibilityID.Mode.Editor.fileNotice)
            Divider()
        }
    }
}

private struct ModeSummaryRow: View {
    let mode: Mode
    var issue: ModeSummaryIssue?
    var cloudSpeech = false

    var body: some View {
        PaneListRow(title: mode.name, subtitle: summary, badges: {
            if mode.isSystem { PaneBadge("Built in") }
            if !mode.enabled { PaneBadge("Disabled") }
            if let issue {
                Circle().fill(.red).frame(width: 7, height: 7)
                    .help(issue.help)
                    .accessibilityLabel("Needs attention")
            }
        })
    }

    private var summary: String {
        guard mode.enabled else { return "Disabled" }
        return [ModeSummary.whenRuns(mode), issue?.summary ?? destination]
            .joined(separator: " · ")
    }

    private var destination: String {
        DataBoundary(mode: mode, cloudSpeech: cloudSpeech).modeListLabel
    }
}

private enum ModeSummaryIssue {
    case needsService
    case missingService
    case failedService
    case triggerUnreachable
    case voiceCommandsShutOut
    case agentFailed

    var summary: String {
        switch self {
        case .needsService: "Needs AI service"
        case .missingService: "AI service missing"
        case .failedService: "AI service failed"
        case .triggerUnreachable, .voiceCommandsShutOut: "Shortcut never fires"
        case .agentFailed: "Needs attention"
        }
    }

    var help: String {
        switch self {
        case .needsService: "Choose an AI service for this enabled mode."
        case .missingService: "The selected AI service no longer exists."
        case .failedService: "This mode's AI service failed its last connection test."
        case .triggerUnreachable: "Another mode claims the same press, written a different way, so no shortcut on this mode fires."
        case .voiceCommandsShutOut: "Another mode uses this shortcut, and it keeps it, so Voice Commands never starts. Select Voice Commands and choose Move Shortcut to take it, or record a different shortcut."
        case .agentFailed: "A connection or saved conversation choice needs attention. Select Agent, then Connections, to fix it."
        }
    }
}

// Shared user-facing summary phrasing (ui_components.md "Mode summary") — plain words, never bundle IDs
// or raw regex.
enum ModeSummary {
    // The one place the spoken-phrase format lives, so menu, list, and gallery never phrase it differently.
    // Sentence-leading form is capitalized ("Say …"); inline/annotation form is not.
    static func spokenPhrase(_ phrase: String, capitalized: Bool) -> String {
        "\(capitalized ? "Say" : "say") \"\(phrase)\""
    }

    static func triggerDescriptors(_ mode: Mode) -> [KeyDescriptor] {
        TriggerKeyConflicts.liveTriggers(in: mode)
            .filter { mode.triggerKeys[$0.index].startsDictation }
            .map(\.descriptor)
    }

    static func extraTriggersNote(_ mode: Mode) -> String? {
        let parsed = TriggerKeyConflicts.parsedTriggers(in: mode)
        let primaryStyle = mode.triggerKeys.first?.effectivePressStyle
        let live = parsed.filter { $0.index > 0 && $0.sameAs == nil }
        let isStop = { (entry: TriggerKeyConflicts.ParsedTrigger) in
            mode.triggerKeys[entry.index].pressStyle == PressStyle.stopOnly.rawValue
        }
        let extras = live.filter { !isStop($0) }.map { entry in
            let style = mode.triggerKeys[entry.index].effectivePressStyle
            guard style != primaryStyle else { return entry.descriptor.displayString }
            return "\(entry.descriptor.displayString) (\(style.title))"
        }
        let stops = live.filter(isStop).map(\.descriptor.displayString)
        var sentences: [String] = []
        switch (extras.isEmpty, stops.isEmpty) {
        case (false, true):
            sentences.append("Also starts with \(extras.joined(separator: " or ")), configured in its TOML file.")
        case (true, false):
            sentences.append("Stops with \(stops.joined(separator: " or ")), configured in its TOML file.")
        case (false, false):
            sentences.append("Also starts with \(extras.joined(separator: " or ")). Stops with \(stops.joined(separator: " or ")). Both configured in its TOML file.")
        case (true, true):
            break
        }
        for entry in parsed {
            guard let earlier = entry.sameAs else { continue }
            let shortcut = entry.descriptor.displayString
            let sentence = entry.descriptor == earlier
                ? "\(shortcut) is listed twice; the second is ignored."
                : "\(shortcut) is ignored because it is the same press as \(earlier.displayString)."
            if !sentences.contains(sentence) { sentences.append(sentence) }
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    static func triggerDisplay(_ descriptors: [KeyDescriptor]) -> String? {
        descriptors.isEmpty ? nil : descriptors.map(\.displayString).joined(separator: " or ")
    }

    static func triggerDisplay(_ mode: Mode) -> String? {
        triggerDisplay(triggerDescriptors(mode))
    }

    static func whenRuns(_ mode: Mode) -> String {
        let constrained = !mode.constraints.isEmpty
        // The Direct floor: shortcut first (it owns Fn), plus its fallback role.
        if mode.runsVoiceCommands || mode.id == Mode.agentModeId { return triggerDisplay(mode) ?? "Off — no shortcut" }
        if mode.isDirect { return triggerDisplay(mode) ?? "Fallback" }
        // A constrained mode with no shortcut/phrase never auto-runs (Fn goes to Plain Dictation) — it's
        // menu-reachable, so don't imply it's automatic.
        if let shortcuts = triggerDisplay(mode) {
            return constrained ? "\(shortcuts) in matching apps" : shortcuts
        }
        if let phrase = mode.triggerPhrases.first {
            let said = spokenPhrase(phrase, capitalized: true)
            return constrained ? "\(said) in matching apps" : said
        }
        if constrained { return "App rule — add a shortcut to use it" }
        return "Pick from the menu"
    }

    static func availabilityDescription(_ mode: Mode) -> String {
        mode.constraints.isEmpty
            ? "Available in every app and website. Add a place to limit this mode to it."
            : "Available only in these places."
    }
}

private struct ModesPaneNotices: View {
    @ObservedObject var model: ModesSettingsModel
    @ObservedObject var voiceCommands: VoiceCommandsSettingsModel

    var body: some View {
        let fileNotice = model.selected?.runsVoiceCommands == true ? voiceCommands.fileNotice : nil
        PaneNoticeBanner(notices: [model.notice, fileNotice].compactMap { $0 })
    }
}
