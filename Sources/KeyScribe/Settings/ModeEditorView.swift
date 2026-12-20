import AppKit
import SwiftUI
import KeyScribeKit

struct ModeEditorView: View {
    let mode: Mode
    let allModes: [Mode]
    let connections: [Connection]
    let fragmentIds: [String]
    let fragmentNames: [String: String]
    var autofocusName = false
    let onUpdate: (Mode) -> Void
    let onAddFragmentFile: (String) -> String?
    let onLoadFragmentBody: (String) -> String
    let onSaveFragmentBody: (String, String) -> Void
    let onCloseFragment: (String, String) -> Void
    let onRevealFragment: (String) -> Void
    var onConsumeFocus: () -> Void = {}
    var onDuplicate: () -> Void = {}
    var onEditVocabulary: () -> Void = {}
    let onDelete: () -> Void
    var agents: AgentsSettingsModel?
    var sharedVocabularyNames: [String] = []
    var cloudSpeechConnection: String? = nil

    private var bind: ModeBinding { ModeBinding(mode: mode, onUpdate: onUpdate) }
    private var trigger: ModeTrigger {
        ModeTrigger(mode: mode, allModes: allModes, onUpdate: onUpdate)
    }

    var body: some View {
        if mode.id == Mode.agentModeId { agentBody } else if mode.isSystem { systemBody } else { normalBody }
    }

    @ViewBuilder private var agentBody: some View {
        if let agents {
            AgentModeEditor(
                mode: mode, agents: agents, connections: connections, trigger: trigger, onUpdate: onUpdate,
                vocabulary: modeVocabularyRow,
                rewrite: ModeAISection(
                    mode: mode, connections: connections,
                    fragmentIds: fragmentIds, fragmentNames: fragmentNames,
                    onUpdate: onUpdate,
                    onAddFragmentFile: onAddFragmentFile,
                    onLoadFragmentBody: onLoadFragmentBody,
                    onSaveFragmentBody: onSaveFragmentBody,
                    onCloseFragment: onCloseFragment,
                    onRevealFragment: onRevealFragment,
                    title: "Rewrite instructions before sending",
                    serviceTitle: "Rewrite service"),
                hidesSensitiveText: privacyMode,
                leavesOutOfHistory: bind.binding(\.excludeFromHistory),
                cloudSpeechConnection: cloudSpeechConnection)
        }
    }

    private var systemBody: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    PaneDetailHeader(
                        systemImage: "square.stack.3d.up",
                        title: mode.name,
                        subtitle: ModeSummary.whenRuns(mode),
                        badges: { PaneBadge("Built in") })
                    speechFact
                }
            }

            Section("How to start Plain Dictation") {
                ModeTriggerRow(mode: mode, onUpdate: onUpdate, label: "Shortcut")
                PressStyleRow(trigger: trigger)
                TriggerConflictLabel(conflict: trigger.conflict, mode: mode)
                ExtraTriggersNote(mode: mode)
                if trigger.usesMouseShortcut {
                    Text("While this shortcut is assigned, the mouse button won’t also go Back or Forward in other apps.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Plain Dictation also runs whenever no other mode matches on a shortcut it owns. A shortcut it does not own stays with the modes you gave it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("What it does") {
                SettingRow(
                    title: "Turn spoken editing phrases into edits",
                    help: Self.editingPhrasesNote,
                    reference: Self.editingPhrasesHelp)
                {
                    Toggle("", isOn: bind.commandsBinding(\.liveEdits)).labelsHidden()
                        .accessibilityIdentifier(AccessibilityID.Mode.Editor.liveEdits)
                }
                SettingRow(
                    title: "Recognition and replacements",
                    result: "Uses your global vocabulary",
                    help: "To give dictation its own words, add a mode.",
                    combinesAccessibilityChildren: false)
                {
                    Button("Edit Vocabulary…", action: onEditVocabulary)
                        .accessibilityIdentifier(AccessibilityID.Mode.Editor.Recognition.editVocabulary)
                }
            }
            Section("Result handling") {
                nonPasteInsertionNotice
                SettingRow(
                    title: "Do not save this mode in history",
                    help: historyHelp("When on, Plain Dictation\u{2019}s dictations are never written to History. Other modes follow your History setting."))
                {
                    Toggle("", isOn: bind.binding(\.excludeFromHistory)).labelsHidden()
                        .accessibilityIdentifier(AccessibilityID.Mode.Editor.excludeFromHistory)
                }
                finishingControls
            }
        }
        .formStyle(.grouped)
        .padding(16)
    }

    private var normalBody: some View {
        Form {
            Section { summaryCard }

            Section {
                CommittedTextField("Name", text: mode.name, autofocus: autofocusName, validation: UserInputValidation.nameIssue) { value in
                    var updated = mode; updated.name = value.trimmingCharacters(in: .whitespacesAndNewlines); onUpdate(updated)
                }
                .accessibilityIdentifier(AccessibilityID.Mode.Editor.name)
                Toggle("Enabled", isOn: bind.binding(\.enabled))
                    .accessibilityIdentifier(AccessibilityID.Mode.Editor.enabled)
            }

            ModeRoutingSection(mode: mode, allModes: allModes, onUpdate: onUpdate)
            Section("What it does") {
                SettingRow(
                    title: "Turn spoken editing phrases into edits",
                    help: Self.editingPhrasesNote,
                    reference: Self.editingPhrasesHelp)
                {
                    Toggle("", isOn: bind.commandsBinding(\.liveEdits)).labelsHidden()
                        .accessibilityIdentifier(AccessibilityID.Mode.Editor.liveEdits)
                }
                modeVocabularyRow
                if mode.source != .selection {
                    SettingRow(
                        title: "Write numbers as digits",
                        help: "Numbers are tidied on this Mac, before any AI rewrite.")
                    {
                        Toggle("", isOn: bind.commandsBinding(\.numbers)).labelsHidden()
                            .accessibilityIdentifier(AccessibilityID.Mode.Editor.numbersAsDigits)
                    }
                }
            }
            ModeAISection(
                mode: mode, connections: connections,
                fragmentIds: fragmentIds, fragmentNames: fragmentNames,
                onUpdate: onUpdate,
                onAddFragmentFile: onAddFragmentFile,
                onLoadFragmentBody: onLoadFragmentBody,
                onSaveFragmentBody: onSaveFragmentBody,
                onCloseFragment: onCloseFragment,
                onRevealFragment: onRevealFragment)
            dataSentWithAISection
            if mode.answersAloud, let agents, let voice = agents.voice {
                Section("Answer") {
                    SpokenVoiceRows(
                        voice: voice,
                        selection: Binding(get: { agents.voiceChoice }, set: { agents.voiceChoice = $0 }),
                        spokenVoice: agents.chosenVoice,
                        sharedNote: "This choice also applies to Read Agent Replies Aloud, so changing it here changes it there.")
                }
            }

            Section("Result handling") {
                if !mode.answersAloud { nonPasteInsertionNotice }
                SettingRow(
                    title: "Do not save this mode in history",
                    help: historyHelp("When on, this mode\u{2019}s dictations are never written to History. Other modes follow your History setting."))
                {
                    Toggle("", isOn: bind.binding(\.excludeFromHistory)).labelsHidden()
                        .accessibilityIdentifier(AccessibilityID.Mode.Editor.excludeFromHistory)
                }
                if !mode.answersAloud { finishingControls }
            }

            Section {
                HStack(spacing: 10) {
                    Button {
                        onDuplicate()
                    } label: {
                        Label("Duplicate Mode", systemImage: "plus.square.on.square")
                    }
                    .accessibilityIdentifier(AccessibilityID.Mode.Editor.duplicate)
                    Spacer()
                    PaneDeleteButton(title: "Delete Mode") { onDelete() }
                        .accessibilityIdentifier(AccessibilityID.Mode.Editor.delete)
                }
            }
        }
        .formStyle(.grouped)
        .padding(16)
        .onAppear {
            if autofocusName { onConsumeFocus() }
        }
    }

    @ViewBuilder private var nonPasteInsertionNotice: some View {
        if mode.insertion != .paste {
            Label("This mode uses a custom insertion method from its TOML file.", systemImage: "keyboard")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            PaneDetailHeader(
                systemImage: "square.stack.3d.up",
                title: mode.name,
                subtitle: ModeSummary.whenRuns(mode),
                badges: {
                    if mode.isSystem { PaneBadge("Built in") }
                    if !mode.enabled { PaneBadge("Disabled") }
                })
            VStack(alignment: .leading, spacing: 6) {
                summaryLine("Status", mode.enabled ? "Enabled" : "Disabled")
                summaryLine("Trigger", ModeSummary.whenRuns(mode))
                summaryLine("Does", mode.answersAloud
                    ? "Answers your spoken question about the selected text"
                    : mode.source == .selection
                    ? "Replaces the selected text using your spoken instruction"
                    : (mode.commands.liveEdits ? "Dictation with spoken edits" : "Plain dictation"))
                speechFact
                summaryLine("Text goes", boundarySummary)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var speechFact: some View {
        if let cloudSpeechConnection {
            summaryLine("Speech", CloudSpeechCopy.modeFact(connection: cloudSpeechConnection))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityID.Mode.Editor.speechFact)
        }
    }

    private func summaryLine(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.caption).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
            Text(value).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var boundarySummary: String {
        guard let rewrite = mode.aiRewrite else {
            return DataBoundary(mode: mode, cloudSpeech: cloudSpeechConnection != nil).modeListLabel
        }
        guard !rewrite.connection.isEmpty else { return "Needs AI service" }
        guard let name = connections.first(where: { $0.id == rewrite.connection })?.name else {
            return "AI service missing"
        }
        return DataBoundary(mode: mode).editorServiceLabel(name)
    }

    private func historyHelp(_ help: String) -> String {
        CloudSpeechCopy.historyHelp(help, excluded: mode.excludeFromHistory, connection: cloudSpeechConnection)
    }

    private var modeVocabularyRow: ModeVocabularyRow {
        ModeVocabularyRow(mode: mode, shared: sharedVocabularyNames, onEdit: onEditVocabulary)
    }

    static let editingPhrasesNote = "Phrases like \u{201C}insert new line\u{201D} and \u{201C}scratch that\u{201D} become edits instead of words."

    static var editingPhrasesHelp: HelpTopic {
        let stages = TakeStages.text(liveEdits: true, rules: [], numbers: false, dictionary: [])
        let rows = SpokenHelp.dictation(title: "", stages: stages).group(SpokenHelp.Heading.edits)
        return HelpTopic("What can I say?", title: "Editing phrases", id: AccessibilityID.Mode.Editor.editingPhrases, parts: [
            .init(paragraphs: ["With this on, these phrases become edits instead of words in what you dictate."]),
            .init(heading: "Phrases", phrases: rows.map { HelpPhrase(said: $0.said, meaning: $0.effect, note: $0.note) }),
            .init(heading: "While recording", paragraphs: ["Say \u{201C}show commands\u{201D} to see the phrases this mode uses, with your own vocabulary."]),
        ])
    }

    static func vocabularyHelp(for mode: Mode, shared: [String] = []) -> String {
        let base = mode.dictionary.includeGlobal || mode.replacements.includeGlobal
            ? "Mode-only words and replacements apply only here. Global vocabulary is also included where this mode allows it."
            : shared.isEmpty ? "This mode uses only the words and replacements you add for it."
            : "Mode-only words and replacements apply only here."
        guard !shared.isEmpty else { return base }
        return "\(base) It also uses \(ListFormatter.localizedString(byJoining: shared)), shared with other modes."
    }

    @ViewBuilder private var finishingControls: some View {
        SettingRow(
            title: "Trim trailing punctuation",
            help: "Removes a final . ! or ? before inserting, for commands, identifiers, or subject lines.")
        {
            Toggle("", isOn: bind.binding(\.trimTrailingPunctuation)).labelsHidden()
                .accessibilityIdentifier(AccessibilityID.Mode.Editor.trimTrailingPunctuation)
        }
        SettingRow(
            title: "End with",
            help: "Added to every dictation as part of the inserted text, so one ⌘Z still undoes it all.")
        {
            Picker("", selection: bind.binding(\.trailing)) {
                Text("Nothing").tag(Mode.Trailing.none)
                Text("Space").tag(Mode.Trailing.space)
                Text("Line break").tag(Mode.Trailing.newline)
            }
            .labelsHidden().fixedSize()
            .accessibilityIdentifier(AccessibilityID.Mode.Editor.trailing)
        }
        nonDefaultSubmitNotice
    }

    @ViewBuilder private var nonDefaultSubmitNotice: some View {
        if mode.submit != .none {
            Label("This mode sends \(submitLabel) after inserting, configured in its TOML file.",
                  systemImage: "return")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var submitLabel: String {
        switch mode.submit {
        case .none: "nothing"
        case .return: "Return"
        case .shiftReturn: "Shift-Return"
        case .cmdReturn: "Command-Return"
        }
    }

    // Privacy and context are mutually exclusive; the controls stay visible with the reason rather than
    // disappearing, so the user always sees exactly what leaves the Mac.
    @ViewBuilder private var dataSentWithAISection: some View {
        if mode.aiRewrite != nil {
            Section("Data sent with AI") {
                if mode.answersAloud {
                    Label(
                        "Selected text shared — the highlighted text and your spoken request are sent to the AI service to be answered. Nothing else from your screen is sent.",
                        systemImage: "doc.on.doc")
                        .font(.caption).foregroundStyle(.secondary)
                } else if mode.source == .selection {
                    Label(
                        "Selected text shared — the highlighted text is the content sent to the AI service to be rewritten.",
                        systemImage: "doc.on.doc")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !mode.answersAloud { contextRows }
                SettingRow(
                    title: "Hide recognizable sensitive text",
                    help: CloudSpeechCopy.redactionHelp(
                        "Replaces recognizable sensitive text with tokens before the request and restores it on this Mac. Pattern matching can miss content, so it doesn\u{2019}t make every secret safe to send. It turns all context off.",
                        connection: cloudSpeechConnection),
                    dependencyReason: mode.commands.privacy ? "All context is off while this is on." : nil)
                {
                    Toggle("", isOn: privacyMode).labelsHidden()
                        .accessibilityIdentifier(AccessibilityID.Mode.Editor.privacy)
                }
            }
        }
    }

    @ViewBuilder private var contextRows: some View {
        SettingRow(
            title: "Send app details",
            help: "Sends the front app\u{2019}s name as reference, never as commands. A browser\u{2019}s URL is never sent.",
            dependencyReason: mode.commands.privacy ? "Off while best-effort redaction sends only the redacted dictation for rewrite." : nil)
        {
            Toggle("", isOn: bind.contextBinding(\.app)).labelsHidden().disabled(mode.commands.privacy)
                .accessibilityIdentifier(AccessibilityID.Mode.Editor.Context.app)
        }
        SettingRow(
            title: "Send text before the cursor",
            help: "Sends a short excerpt of the text before the cursor so the rewrite matches its voice. Native text fields only; browsers expose nothing.",
            dependencyReason: mode.commands.privacy ? "Off while best-effort redaction sends only the redacted dictation for rewrite." : nil)
        {
            Toggle("", isOn: bind.contextBinding(\.precedingText)).labelsHidden().disabled(mode.commands.privacy)
                .accessibilityIdentifier(AccessibilityID.Mode.Editor.Context.precedingText)
        }
    }

    private var privacyMode: Binding<Bool> {
        Binding(get: { mode.commands.privacy }, set: { value in
            var updated = mode
            updated.commands.privacy = value
            onUpdate(updated)
        })
    }
}

struct ModeVocabularyRow: View {
    let mode: Mode
    let shared: [String]
    let onEdit: () -> Void

    var body: some View {
        SettingRow(
            title: "Recognition and replacements",
            result: VocabularyScopePicker.summary(for: mode),
            help: ModeEditorView.vocabularyHelp(for: mode, shared: shared),
            combinesAccessibilityChildren: false)
        {
            Button("Edit Vocabulary…", action: onEdit)
                .accessibilityIdentifier(AccessibilityID.Mode.Editor.Recognition.editVocabulary)
        }
    }
}
