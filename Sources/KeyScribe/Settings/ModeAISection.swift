import AppKit
import SwiftUI
import KeyScribeKit

struct ModeAISection: View {
    let mode: Mode
    let connections: [Connection]
    let fragmentIds: [String]
    let fragmentNames: [String: String]
    let onUpdate: (Mode) -> Void
    let onAddFragmentFile: (String) -> String?
    let onLoadFragmentBody: (String) -> String
    let onSaveFragmentBody: (String, String) -> Void
    let onCloseFragment: (String, String) -> Void
    let onRevealFragment: (String) -> Void
    var title: String?
    var serviceTitle = "AI service"
    @State private var newFragmentName = ""
    @State private var editingFragment: String?
    @State private var creatingFragment = false
    @State private var fragmentFlush = PromptEditorFlush()

    var body: some View {
        Section(title ?? (mode.answersAloud ? "Answer with AI" : "Improve with AI")) {
            if connections.isEmpty {
                if let aiServiceIssueText {
                    IssueText(aiServiceIssueText)
                }
                Text(mode.answersAloud
                    ? "Add an AI service in Settings before this mode can answer."
                    : "Add an AI service in Settings before a mode can rewrite the transcript.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                if let aiServiceIssueText {
                    IssueText(aiServiceIssueText)
                }
                SettingRow(
                    title: serviceTitle,
                    result: aiServiceLabel,
                    help: serviceHelp)
                {
                    Picker("", selection: rewriteSelection) {
                        Text(mode.answersAloud ? "None" : "No cloud rewrite").tag("")
                        ForEach(connections) { connection in
                            Text(connection.name).tag(connection.id)
                        }
                    }
                    .labelsHidden().fixedSize()
                    .accessibilityIdentifier(AccessibilityID.Mode.Editor.aiService)
                }
                if mode.aiRewrite != nil {
                    PromptEditor(
                        title: mode.answersAloud ? "Answer instruction" : "Writing instruction",
                        placeholder: mode.answersAloud
                            ? "Describe how the AI should answer\u{2026}" : "Describe how the AI should rewrite your dictation\u{2026}",
                        text: mode.aiRewrite?.prompt ?? "",
                        expandID: AccessibilityID.Mode.Editor.instructionExpand,
                        expandDoneID: AccessibilityID.Mode.Editor.instructionExpandDone
                    ) { value in
                        updateRewrite { $0.prompt = value }
                    }
                    .accessibilityIdentifier(AccessibilityID.Mode.Editor.instruction)
                    reusableInstructions
                }
            }
        }
    }

    private var serviceHelp: String {
        switch ((mode.aiRewrite?.connection ?? "").isEmpty, mode.answersAloud) {
        case (true, true): "Nothing is sent. Choose a service for this mode to answer."
        case (true, false): "No text is sent for rewriting."
        case (false, true): "The selected text and your request go to this service. If it fails, nothing is read aloud and the selection is unchanged."
        case (false, false): "Your transcript goes to this service to be rewritten. If it fails, the transcript is inserted unchanged."
        }
    }

    static let reusableInstructionsHelp = HelpTopic(
        "About reusable instructions", title: "Reusable writing instructions",
        id: AccessibilityID.Mode.Editor.aboutReusableInstructions,
        parts: [
            .init(paragraphs: ["Shared style rules you can attach to any mode."]),
            .init(heading: "Examples", paragraphs: [
                "A \u{201C}my voice\u{201D} style guide.",
                "A standard sign-off.",
                "A glossary of names to spell right.",
                "Tone rules like \u{201C}keep it terse.\u{201D}",
            ]),
            .init(heading: "How they apply", paragraphs: [
                "They apply in the order listed, even when your dictation already reads cleanly.",
                "When one conflicts with the mode\u{2019}s writing instruction, the reusable instruction wins, so a tweak you always want is more reliable here than in the mode\u{2019}s own instruction.",
            ]),
            .init(heading: "Sharing", paragraphs: ["Editing an instruction changes it for every mode that uses it."]),
        ])

    @ViewBuilder private var reusableInstructions: some View {
        let attached = mode.aiRewrite?.fragments ?? []
        if attached.isEmpty {
            addInstructionMenu
            reusableInstructionsNote
        } else {
            Text("Reusable writing instructions")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(attached, id: \.self) { id in
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                    Text(fragmentName(id)).font(.callout)
                    Spacer()
                    Button("Edit") { editingFragment = id }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier(AccessibilityID.Mode.Editor.fragmentEdit(id))
                        .popover(isPresented: Binding(
                            get: { editingFragment == id },
                            set: { if !$0 { closeFragmentEditor(id) } })) {
                            fragmentEditor(id)
                        }
                    Button("Remove", role: .destructive) { removeFragment(id) }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier(AccessibilityID.Mode.Editor.fragmentRemove(id))
                }
            }
            .onMove(perform: moveFragment)
            addInstructionMenu
            reusableInstructionsNote
        }
    }

    private var reusableInstructionsNote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Reuse writing instructions across modes.")
                .font(.caption).foregroundStyle(.secondary)
            HelpLink(Self.reusableInstructionsHelp)
        }
    }

    @ViewBuilder private var addInstructionMenu: some View {
        Menu {
            if !unusedFragmentIds.isEmpty {
                ForEach(unusedFragmentIds, id: \.self) { id in
                    Button(fragmentName(id)) { addFragment(id) }
                        .accessibilityIdentifier(AccessibilityID.Mode.Editor.addFragment(id))
                }
                Divider()
            }
            Button { creatingFragment = true } label: {
                Label("New instruction…", systemImage: "plus")
            }
            .accessibilityIdentifier(AccessibilityID.Mode.Editor.newInstruction)
        } label: {
            Label("Add instruction", systemImage: "plus.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityIdentifier(AccessibilityID.Mode.Editor.addInstruction)
        .alert("New reusable instruction", isPresented: $creatingFragment) {
            TextField("Name, e.g. Email style", text: $newFragmentName)
                .accessibilityIdentifier(AccessibilityID.Mode.Editor.newInstructionName)
                .formFieldLabel("Name, e.g. Email style")
            Button("Create", action: commitNewFragment)
                .disabled(UserInputValidation.nameIssue(newFragmentName) != nil)
                .accessibilityIdentifier(AccessibilityID.Mode.Editor.newInstructionCreate)
            Button("Cancel", role: .cancel) { newFragmentName = "" }
                .accessibilityIdentifier(AccessibilityID.Mode.Editor.newInstructionCancel)
        } message: {
            Text("Creates a reusable instruction you can edit here and attach to any mode.")
        }
    }

    @ViewBuilder private func fragmentEditor(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(fragmentName(id)).font(.headline)
            Label("Shared — editing this changes it for every mode that uses it.",
                  systemImage: "person.2")
                .font(.caption).foregroundStyle(.secondary)
            PromptEditor(
                title: fragmentName(id),
                placeholder: "Describe the reusable instruction\u{2026}",
                text: onLoadFragmentBody(id),
                commitsOnChange: true,
                flush: fragmentFlush,
                expandID: AccessibilityID.Mode.Editor.fragmentExpand,
                expandDoneID: AccessibilityID.Mode.Editor.fragmentExpandDone
            ) { body in
                onSaveFragmentBody(id, body)
            }
            .accessibilityIdentifier(AccessibilityID.Mode.Editor.fragmentBody)
            HStack {
                Button { onRevealFragment(id) } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }
                .buttonStyle(.link).font(.caption)
                .accessibilityIdentifier(AccessibilityID.Mode.Editor.fragmentReveal)
                Spacer()
                Button("Done") { closeFragmentEditor(id) }.keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier(AccessibilityID.Mode.Editor.fragmentDone)
            }
        }
        .padding(16)
        .frame(width: 460)
    }

    private func fragmentName(_ id: String) -> String {
        let name = fragmentNames[id]
        return (name?.isEmpty == false) ? name! : id
    }

    private var aiServiceLabel: String {
        guard let id = mode.aiRewrite?.connection,
              !id.isEmpty else {
            if mode.aiRewrite != nil { return "Choose an AI service" }
            return "No cloud rewrite"
        }
        guard let name = connections.first(where: { $0.id == id })?.name else { return "Missing AI service" }
        return name
    }

    private var aiServiceIssueText: String? {
        guard mode.enabled else { return nil }
        return mode.rewriteServiceIssue(in: connections)?.message
    }

    private var unusedFragmentIds: [String] {
        let used = Set(mode.aiRewrite?.fragments ?? [])
        return fragmentIds.filter { !used.contains($0) }
    }

    private func commitNewFragment() {
        let name = newFragmentName.trimmingCharacters(in: .whitespacesAndNewlines)
        newFragmentName = ""
        guard UserInputValidation.nameIssue(name) == nil, let id = onAddFragmentFile(name) else { return }
        addFragment(id)
        editingFragment = id
    }

    private func closeFragmentEditor(_ id: String) {
        guard editingFragment == id else { return }
        let modeId = mode.id
        // Flush the debounced edit before closeFragment's empty-check (it deletes an empty-bodied
        // instruction); the popover's onDisappear does not fire reliably for a fast Done.
        fragmentFlush.flush()
        editingFragment = nil
        onCloseFragment(id, modeId)
    }

    private func addFragment(_ id: String) {
        guard var rewrite = mode.aiRewrite, !rewrite.fragments.contains(id) else { return }
        rewrite.fragments.append(id)
        var updated = mode
        updated.aiRewrite = rewrite
        onUpdate(updated)
    }

    private func removeFragment(_ fragment: String) {
        guard var rewrite = mode.aiRewrite else { return }
        rewrite.fragments.removeAll { $0 == fragment }
        var updated = mode
        updated.aiRewrite = rewrite
        onUpdate(updated)
    }

    private func moveFragment(from source: IndexSet, to destination: Int) {
        guard var rewrite = mode.aiRewrite else { return }
        rewrite.fragments.move(fromOffsets: source, toOffset: destination)
        var updated = mode
        updated.aiRewrite = rewrite
        onUpdate(updated)
    }

    private var rewriteSelection: Binding<String> {
        Binding(
            get: { mode.aiRewrite?.connection ?? "" },
            set: { id in
                var updated = mode
                updated.chooseConnection(id)
                onUpdate(updated)
            })
    }

    private func updateRewrite(_ update: (inout Mode.AIRewrite) -> Void) {
        guard var rewrite = mode.aiRewrite else { return }
        update(&rewrite)
        var updated = mode
        updated.aiRewrite = rewrite
        onUpdate(updated)
    }
}

extension Mode.RewriteServiceIssue {
    var summary: String {
        switch self {
        case .notChosen: "Needs AI service"
        case .missing: "AI service missing"
        case .noModel: "No rewrite model"
        }
    }

    var menuReason: String {
        switch self {
        case .notChosen, .missing: "needs an AI service"
        case .noModel: "needs a rewrite model"
        }
    }

    var message: String {
        switch self {
        case .notChosen: "Choose an AI service for this enabled mode."
        case .missing: "The selected AI service no longer exists."
        case .noModel: "The selected AI service has no rewrite model. Choose one in AI Services, or select another service."
        }
    }
}
