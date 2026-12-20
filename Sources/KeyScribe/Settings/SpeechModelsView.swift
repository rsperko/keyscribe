import SwiftUI
import KeyScribeKit

enum SpeechModelSelection: Hashable {
    case local(String)
    case cloud(String)
}

struct SpeechModelsView: View {
    @ObservedObject var model: SpeechModelsModel
    @ObservedObject var settings: SettingsModel
    @State private var selection: SpeechModelSelection?
    @State private var modelBehaviorExpanded = false
    @State private var modelActionsExpanded = false
    @State private var showingAddCloudModel = false
    @State private var pendingCloudDelete: String?

    private var cloud: CloudSpeechModelsModel? {
        model.cloudModels.flatMap { $0.isAvailable ? $0 : nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            PaneNoticeBanner(notices: model.rows.compactMap { row in
                row.errorText.map { PaneNotice(title: "\(row.info.displayName): \($0)") }
            } + [cloud?.error.map { PaneNotice(title: $0) }].compactMap { $0 })
            HStack(spacing: 0) {
                listColumn
                Divider()
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .onAppear {
            if selectedLocalRow == nil, selectedCloudRow == nil {
                selection = cloud?.current.map { .cloud($0.id) } ?? activeRow.map { .local($0.id) }
            }
        }
        .sheet(isPresented: $showingAddCloudModel) {
            if let cloud {
                AddCloudModelChooser(
                    presets: cloud.presets,
                    existing: cloud.existingConnections,
                    savedSignIns: cloud.savedSignIns(for:),
                    onAddPreset: { preset in
                        if let id = cloud.addFromPreset(preset) { selection = .cloud(id) }
                        showingAddCloudModel = false
                    },
                    onAddExisting: { connection in
                        if cloud.addFromExistingConnection(connection.id) { selection = .cloud(connection.id) }
                        showingAddCloudModel = false
                    },
                    onCancel: { showingAddCloudModel = false })
            }
        }
        .confirmationDialog(
            "Delete this cloud model?",
            isPresented: Binding(
                get: { pendingCloudDelete != nil },
                set: { if !$0 { pendingCloudDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let id = pendingCloudDelete { cloud?.delete(id) }
                pendingCloudDelete = nil
                selection = cloud?.current.map { .cloud($0.id) } ?? activeRow.map { .local($0.id) }
            }
            .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.deleteConfirmConfirm)
            Button("Cancel", role: .cancel) { pendingCloudDelete = nil }
                .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.deleteConfirmCancel)
        } message: {
            if let id = pendingCloudDelete, let message = cloud?.deleteMessage(for: id) {
                Text(message)
            }
        }
        .confirmationDialog(
            "Delete this speech model?",
            isPresented: Binding(
                get: { model.pendingDeleteId != nil },
                set: { if !$0 { model.cancelDelete() } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { model.confirmDelete() }
                .accessibilityIdentifier(AccessibilityID.Settings.Speech.deleteConfirmConfirm)
            Button("Cancel", role: .cancel) { model.cancelDelete() }
                .accessibilityIdentifier(AccessibilityID.Settings.Speech.deleteConfirmCancel)
        } message: {
            Text(deleteMessage)
        }
    }

    private var deleteMessage: String {
        let name = model.rows.first { $0.id == model.pendingDeleteId }?.info.displayName ?? "This model"
        if let backup = model.pendingReplacementBackupName {
            return "Deleting \(name)'s downloaded files makes \(backup) the backup on this Mac for cloud speech. This cannot be undone."
        }
        if model.pendingDeleteLeavesNoEngine {
            return "Deleting \(name)'s downloaded files leaves no model for speech recognition. This cannot be undone."
        }
        if model.rows.first(where: { $0.id == model.pendingDeleteId })?.isActive == true {
            return "Deleting \(name)'s downloaded files switches speech recognition to another installed model. This cannot be undone."
        }
        return "Deleting \(name)'s downloaded files removes this model. This cannot be undone."
    }

    // There is no bottom action bar — acquisition is the selected catalog detail's Download button, never
    // a name menu.
    private var listColumn: some View {
        VStack(spacing: 0) {
            performanceControls
            Divider()
            if let cloud {
                SpeechForDictationCard(
                    current: cloud.currentLabel,
                    backup: cloud.current == nil ? nil : cloud.backupName,
                    onUseOnThisMac: cloud.current == nil ? nil : { cloud.useOnThisMac() })
                Divider()
            }
            List(selection: $selection) {
                Section {
                    ForEach(model.onThisMacRows) { modelRow($0) }
                } header: {
                    PaneListSectionHeader("On This Mac")
                }
                if let cloud {
                    Section {
                        if cloud.rows.isEmpty {
                            Text("Hard for speech recognition to follow you? You can add a cloud model here.")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .selectionDisabled()
                                .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.empty)
                        }
                        ForEach(cloud.rows) { cloudRow($0, in: cloud) }
                        Button("Add Cloud Model…", systemImage: "plus") { showingAddCloudModel = true }
                            .buttonStyle(.borderless)
                            .selectionDisabled()
                            .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.add)
                    } header: {
                        PaneListSectionHeader("Cloud")
                    }
                }
                if !model.availableRows.isEmpty {
                    Section {
                        ForEach(model.availableRows) { modelRow($0) }
                    } header: {
                        PaneListSectionHeader("Available to Download")
                    }
                }
            }
            .accessibilityIdentifier(AccessibilityID.Settings.Speech.list)
        }
        .frame(width: PaneMetrics.listWidth)
    }

    private var performanceControls: some View {
        DisclosureSection(isExpanded: $modelBehaviorExpanded) {
            DisclosureSummaryLabel(title: "Keep speech recognition ready", summary: settings.evictionSummary)
        } content: {
            Picker("When idle", selection: $settings.eviction) {
                ForEach(settings.evictions, id: \.id) { Text($0.label).tag($0.id) }
            }
            .accessibilityIdentifier(AccessibilityID.Settings.Speech.eviction)
            Text(settings.evictionFooter)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier(AccessibilityID.Settings.Speech.advancedModelBehavior)
        .padding(10)
    }

    private func modelRow(_ row: SpeechModelsModel.Row) -> some View {
        PaneListRow(title: row.info.displayName, subtitle: listSubtitle(row), status: listStatus(row))
            .tag(SpeechModelSelection.local(row.id))
            .accessibilityIdentifier(AccessibilityID.Settings.Speech.row(row.id))
    }

    private func cloudRow(_ row: CloudSpeechModelsModel.Row, in cloud: CloudSpeechModelsModel) -> some View {
        let model = cloud.modelDraft(for: row.id)
        let subtitle = row.isSaved ? row.choice.model : (model.isEmpty ? "No model yet" : "\(model), test to add")
        return PaneListRow(title: row.connection.name, subtitle: subtitle, status: cloudStatus(row, in: cloud))
            .tag(SpeechModelSelection.cloud(row.id))
            .accessibilityIdentifier(AccessibilityID.Settings.Speech.Cloud.row(row.id))
    }

    private func cloudStatus(_ row: CloudSpeechModelsModel.Row, in cloud: CloudSpeechModelsModel) -> PaneRowStatus {
        if cloud.isCurrent(row.id) {
            return PaneRowStatus(text: "Current", systemImage: "checkmark.seal.fill", style: AnyShapeStyle(.tint))
        }
        if !row.isSaved, cloud.modelDraft(for: row.id).isEmpty, cloud.testStates[row.id] == nil {
            return PaneRowStatus(text: "No model set", systemImage: "exclamationmark.triangle.fill", style: AnyShapeStyle(.orange))
        }
        let services = cloud.aiServices
        let status = AIServiceStatus.derive(
            connection: row.connection, testState: cloud.testStates[row.id],
            hasKey: services.hasKey(row.connection), permits: services.permits, hasSpeechModel: true)
        return PaneRowStatus(text: status.text, systemImage: status.icon, style: status.style)
    }

    private var detail: some View {
        Group {
            if let selectedLocalRow {
                ScrollView {
                    choiceDetail(selectedLocalRow)
                        .id(selectedLocalRow.id)
                }
            } else if let cloud, let row = selectedCloudRow {
                CloudSpeechModelEditor(
                    cloud: cloud, row: row, backups: backupChoices,
                    onDelete: { pendingCloudDelete = row.id })
                    .id(row.id)
            } else {
                ContentUnavailableView("Choose a model", systemImage: "waveform")
            }
        }
    }

    private var backupChoices: [CloudSpeechEditorContent.Backup] {
        model.onThisMacRows.map {
            .init(id: $0.id, label: "\($0.info.displayName) — \(SpeechModelChoiceCopy.memoryUse(for: $0.info))")
        }
    }

    private func isCurrent(_ row: SpeechModelsModel.Row) -> Bool {
        row.isActive && !model.cloudModelIsCurrent
    }

    private func isBackup(_ row: SpeechModelsModel.Row) -> Bool {
        row.isActive && model.cloudModelIsCurrent
    }

    private func choiceDetail(_ row: SpeechModelsModel.Row) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if !row.isUsable {
                Text("AVAILABLE TO DOWNLOAD")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(AccessibilityID.Settings.Speech.catalogLabel(row.id))
            }
            PaneDetailHeader(
                systemImage: isCurrent(row) ? "checkmark.seal.fill" : "waveform",
                symbolStyle: isCurrent(row) ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary),
                title: row.info.displayName,
                subtitle: SpeechModelChoiceCopy.bestFor(row.info),
                badges: {
                    if row.info.isDefaultEnglish { PaneBadge("Recommended", kind: .prominent) }
                    if row.info.isLegacy { PaneBadge("Legacy") }
                })

            if let legacy = SpeechModelChoiceCopy.legacyNotice(for: row.info) {
                IssueText(legacy, severity: .advisory, font: .callout)
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("Accuracy").foregroundStyle(.secondary)
                    Text(SpeechModelChoiceCopy.accuracyLine(row.info))
                        .fixedSize(horizontal: false, vertical: true)
                }
                GridRow {
                    Text("Speed").foregroundStyle(.secondary)
                    Text(SpeechModelChoiceCopy.speed(row.info.speed))
                }
                GridRow(alignment: .top) {
                    Text("Languages").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(languageScope(row.info))
                        if let names = SpeechModelChoiceCopy.languageNames(row.info) {
                            Text(names)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                GridRow {
                    Text("Storage").foregroundStyle(.secondary)
                    Text(storageLabel(row))
                }
                GridRow {
                    Text("Memory").foregroundStyle(.secondary)
                    Text(memoryLabel(row.info))
                }
            }
            .font(.callout)

            if let status = model.modelStatuses[row.id] {
                Text(status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(AccessibilityID.Settings.Speech.modelStatus(row.id))
            }

            if row.isActive, let notice = model.activeNotice {
                IssueText(notice, severity: .advisory, font: .callout)
            }

            Divider()

            if isBackup(row), let cloudName = cloud?.current?.name {
                Label("Backup on this Mac — transcribes when \(cloudName) can't take a dictation.", systemImage: "lifepreserver")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            primaryAction(for: row)

            if hasModelActions(row) {
                DisclosureSection("Recognition and maintenance", isExpanded: $modelActionsExpanded) {
                    modelActions(for: row)
                }
                .accessibilityIdentifier(AccessibilityID.Settings.Speech.advanced(row.id))
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func primaryAction(for row: SpeechModelsModel.Row) -> some View {
        switch SpeechModelChoiceCopy.primaryAction(
            isActive: isCurrent(row),
            isUsable: row.isUsable,
            isDownloading: row.downloadFraction != nil,
            isVerifying: row.verifying,
            verificationFailed: row.verificationFailed
        ) {
        case .current:
            Label("Current model", systemImage: "checkmark.seal.fill")
                .foregroundStyle(.secondary)
        case .use:
            Button("Use This Model") {
                model.select(row.id)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier(AccessibilityID.Settings.Speech.primaryAction(row.id))
        case .download:
            Button("Download") { model.startDownload(row.id) }
                .buttonStyle(.borderedProminent)
                .disabled(row.operationInFlight)
                .accessibilityIdentifier(AccessibilityID.Settings.Speech.primaryAction(row.id))
        case .downloading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(row.downloadPhase ?? "Downloading…")
            }
        case .testing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Testing model…")
            }
        case .testAgain:
            Button("Test Again") { model.test(row.id) }
                .accessibilityIdentifier(AccessibilityID.Settings.Speech.testAgain(row.id))
        }
    }

    @ViewBuilder private func modelActions(for row: SpeechModelsModel.Row) -> some View {
        let canTest = row.isUsable
        let canReinstall = row.verificationFailed && !row.info.systemManaged
        let canDelete = !row.info.systemManaged && (row.isUsable || row.verificationFailed)
        VStack(alignment: .leading, spacing: 12) {
            if row.info.supportsRecognitionBias {
                Toggle("Use dictionary during recognition", isOn: recognitionBiasBinding(for: row))
                    .accessibilityIdentifier(AccessibilityID.Settings.Speech.recognitionBias(row.id))
            }
            if canTest || canReinstall || canDelete {
                HStack(spacing: 10) {
                    // Only one model may load/verify/delete at a time; show that rather than accepting the
                    // click and answering with a "busy" error.
                    if canTest {
                        Button {
                            model.test(row.id)
                        } label: {
                            Label("Test model", systemImage: "waveform.and.magnifyingglass")
                        }
                        .accessibilityIdentifier(AccessibilityID.Settings.Speech.test(row.id))
                        if row.testPassed {
                            Label("Passed", systemImage: "checkmark.circle.fill")
                                .font(.caption).foregroundStyle(.green)
                        }
                    }
                    if canReinstall {
                        Button {
                            model.reinstall(row.id)
                        } label: {
                            Label("Reinstall model", systemImage: "arrow.clockwise")
                        }
                        .accessibilityIdentifier(AccessibilityID.Settings.Speech.reinstall(row.id))
                    }
                    Spacer()
                    if canDelete {
                        PaneDeleteButton(title: "Delete model") { model.requestDelete(row.id) }
                            .disabled(model.deleteBlockReason(for: row.id) != nil)
                            .accessibilityIdentifier(AccessibilityID.Settings.Speech.delete(row.id))
                    }
                }
                .disabled(row.operationInFlight)
                if canDelete, let reason = model.deleteBlockReason(for: row.id) {
                    HStack {
                        Spacer()
                        Text(reason)
                            .font(.caption).foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier(AccessibilityID.Settings.Speech.deleteBlocked(row.id))
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    private var activeRow: SpeechModelsModel.Row? {
        model.rows.first(where: { $0.isActive })
    }

    private var selectedLocalRow: SpeechModelsModel.Row? {
        guard case .local(let id) = selection else { return nil }
        return model.rows.first { $0.id == id }
    }

    private var selectedCloudRow: CloudSpeechModelsModel.Row? {
        guard case .cloud(let id) = selection else { return nil }
        return cloud?.rows.first { $0.id == id }
    }

    private func recognitionBiasBinding(for row: SpeechModelsModel.Row) -> Binding<Bool> {
        Binding(
            get: { row.recognitionBiasOn },
            set: { model.setRecognitionBias($0, for: row.id) })
    }

    // Advanced (test / reinstall / delete / recognition bias) belongs only to a real local install — a
    // usable model or a quarantined failure with files still on disk. A pristine catalog preview shows
    // none of it, so recognition-bias alone no longer surfaces the section.
    private func hasModelActions(_ row: SpeechModelsModel.Row) -> Bool {
        row.isUsable || (!row.info.systemManaged && row.verificationFailed)
    }

    // A row carries either a colored state line (installed/in-flight models) or a gray metadata subtitle
    // (a pristine catalog entry — "English · 466 MB", never a redundant "Download available").
    private func listStatus(_ row: SpeechModelsModel.Row) -> PaneRowStatus? {
        if isCurrent(row) {
            return PaneRowStatus(text: "Current", systemImage: "checkmark.seal.fill", style: AnyShapeStyle(.tint))
        }
        if isBackup(row) {
            return PaneRowStatus(text: "Backup", systemImage: "lifepreserver", style: AnyShapeStyle(.secondary))
        }
        if let fraction = row.downloadFraction {
            return PaneRowStatus(
                text: "Downloading \(Int((fraction * 100).rounded()))%",
                systemImage: "arrow.down.circle", style: AnyShapeStyle(.tint))
        }
        if row.verifying {
            return PaneRowStatus(text: "Testing…", systemImage: "ellipsis.circle", style: AnyShapeStyle(.secondary))
        }
        if row.verificationFailed {
            return PaneRowStatus(
                text: "Needs attention", systemImage: "exclamationmark.triangle.fill", style: AnyShapeStyle(.orange))
        }
        if row.isUsable {
            return PaneRowStatus(text: "Ready", systemImage: "checkmark.circle.fill", style: AnyShapeStyle(.green))
        }
        return nil
    }

    private func listSubtitle(_ row: SpeechModelsModel.Row) -> String? {
        guard listStatus(row) == nil else { return nil }
        let facts = "\(languageScope(row.info)) · \(ByteCountFormatter.fileStyle.string(fromByteCount: row.info.approxDownloadBytes))"
        return row.info.isLegacy ? "Legacy · \(facts)" : facts
    }

    private func languageScope(_ info: SpeechModelInfo?) -> String {
        guard let info else { return "Speech recognition" }
        return SpeechModelChoiceCopy.languageScope(info)
    }

    private func storageLabel(_ row: SpeechModelsModel.Row) -> String {
        if row.info.systemManaged { return "Built into macOS" }
        let bytes = row.installedBytes ?? row.info.approxDownloadBytes
        // A quarantined (verificationFailed) model still has its files on disk even though it isn't
        // usable — "download" would wrongly imply nothing is stored.
        let label = (row.isUsable || row.verificationFailed) ? "on disk" : "download"
        return "\(ByteCountFormatter.fileStyle.string(fromByteCount: bytes)) \(label)"
    }

    private func memoryLabel(_ info: SpeechModelInfo) -> String {
        SpeechModelChoiceCopy.memoryUse(for: info)
    }
}
