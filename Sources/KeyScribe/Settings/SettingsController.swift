import AppKit
import SwiftUI
import KeyScribeKit

typealias Settings = KeyScribeKit.Settings

// `detect` is the single signals→problems mapping, shared by the menu badge and the Settings sidebar
// (ui_design.md §6) so they never disagree.
enum SettingsProblem: Equatable, CaseIterable {
    case malformedConfig
    case microphonePermission
    case accessibilityPermission
    case accessibilityNeedsRelaunch
    case activeEngineUnavailable
    case modelSelfTestFailed
    case aiConnectionTestFailed
    case aiConnectionMisconfigured
    case modeNeedsAIService
    case modeUsesFailedConnection
    case hotkeyConflict
    case modeTriggerUnreachable
    case agentConnectionFailed

    var pane: SettingsDestination {
        switch self {
        case .malformedConfig: .advanced
        case .microphonePermission, .accessibilityPermission, .accessibilityNeedsRelaunch: .permissions
        case .activeEngineUnavailable, .modelSelfTestFailed: .speechModels
        case .aiConnectionTestFailed, .aiConnectionMisconfigured: .aiServices
        case .modeNeedsAIService, .modeUsesFailedConnection, .modeTriggerUnreachable, .agentConnectionFailed: .modes
        case .hotkeyConflict: .general
        }
    }

    // We never passively probe a provider to judge a connection (privacy invariant; a missing key is fine
    // for a local/no-auth endpoint), so the authoritative AI health signal is a user-initiated Test
    // Connection that failed; `aiConnectionMisconfigured` is the structural check (no model / no base URL).
    static func detect(
        hasConfigError: Bool, microphoneGranted: Bool,
        accessibilityGranted: Bool,
        accessibilityTapActive: Bool = true,
        activeEngineUsable: Bool = true,
        modelSelfTestFailed: Bool = false,
        aiConnectionTestFailed: Bool = false,
        aiConnectionMisconfigured: Bool = false, modeNeedsAIService: Bool = false,
        modeUsesFailedConnection: Bool = false,
        hotkeyConflict: Bool = false,
        modeTriggerUnreachable: Bool = false,
        agentConnectionFailed: Bool = false
    ) -> [SettingsProblem] {
        var problems: [SettingsProblem] = []
        if hasConfigError { problems.append(.malformedConfig) }
        if !microphoneGranted { problems.append(.microphonePermission) }
        if !accessibilityGranted { problems.append(.accessibilityPermission) }
        else if !accessibilityTapActive { problems.append(.accessibilityNeedsRelaunch) }
        if !activeEngineUsable { problems.append(.activeEngineUnavailable) }
        if modelSelfTestFailed { problems.append(.modelSelfTestFailed) }
        if aiConnectionTestFailed { problems.append(.aiConnectionTestFailed) }
        if aiConnectionMisconfigured { problems.append(.aiConnectionMisconfigured) }
        if modeNeedsAIService { problems.append(.modeNeedsAIService) }
        if modeUsesFailedConnection { problems.append(.modeUsesFailedConnection) }
        if hotkeyConflict { problems.append(.hotkeyConflict) }
        if modeTriggerUnreachable { problems.append(.modeTriggerUnreachable) }
        if agentConnectionFailed { problems.append(.agentConnectionFailed) }
        return problems
    }
}

// Lifted out of the view so the controller can drive it (deep-opening to a pane just sets this before
// the window shows).
@MainActor
final class SettingsNavigationModel: ObservableObject {
    @Published var destination: SettingsDestination? = .general
    @Published var vocabularyScope: VocabularyScopeDestination = .global
    @Published var composerSeed: ComposerSeed?

    func openVocabulary(for modeID: String) {
        vocabularyScope = modeID == Mode.directId ? .global : .mode(modeID)
        destination = .vocabulary
    }
}

@MainActor
final class SettingsProblemModel: ObservableObject {
    @Published var flaggedPanes: Set<SettingsDestination> = []
    @Published private(set) var agentHasError = false
    // The menu-bar dot reads this, never its own detection, so the Settings poll moves both together.
    var onErrorsChanged: ((Bool) -> Void)?
    // Only republish when the set changes, so unchanged poll ticks don't re-render the whole split view.
    func update(_ problems: [SettingsProblem]) {
        let agentFailed = problems.contains(.agentConnectionFailed)
        if agentHasError != agentFailed { agentHasError = agentFailed }
        let panes = Set(problems.map(\.pane))
        guard panes != flaggedPanes else { return }
        let hadErrors = !flaggedPanes.isEmpty
        flaggedPanes = panes
        if hadErrors != !panes.isEmpty { onErrorsChanged?(!panes.isEmpty) }
    }

    @Published private(set) var advisoryPanes: Set<SettingsDestination> = []

    func updateAdvisories(_ panes: Set<SettingsDestination>) {
        if panes != advisoryPanes { advisoryPanes = panes }
    }

    // Advisories reach only the sidebar, never the menu bar, and an error on the same pane outranks one.
    func marker(for pane: SettingsDestination) -> IssueText.Severity? {
        if flaggedPanes.contains(pane) { return .failure }
        if advisoryPanes.contains(pane) { return .advisory }
        return nil
    }
}

@MainActor
final class SettingsController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let model: SettingsModel
    private let speechModels: SpeechModelsModel
    private let dictionary: DictionarySettingsModel
    private let replacements: ReplacementsSettingsModel
    private let shared: SharedVocabulariesModel
    private let modes: ModesSettingsModel
    let agents: AgentsSettingsModel
    private let aiServices: AIServiceSettingsModel
    let history: HistoryPaneModel
    var rewriteAgain: ((HistoryEntry) async -> DictationController.RewriteAgain)? {
        didSet { history.rewriteAgain = rewriteAgain }
    }
    private let problems = SettingsProblemModel()
    private let navigation = SettingsNavigationModel()
    var onOpenChange: ((Bool) -> Void)?
    var isOpen: Bool { window?.isVisible == true }
    private let detectProblems: () -> [SettingsProblem]
    private let accessibilityTapActive: () -> Bool
    private let onRelaunch: () -> Void
    // Captured in `present()` BEFORE we activate our own window (once NSApp.activate runs the frontmost
    // app is KeyScribe itself), refreshed by the activation observer while the History pane shows, and
    // cleared when the window closes. Stable across in-window pane navigation.
    private var historyPreviousApp: NSRunningApplication?
    private var historyActivationObserver: NSObjectProtocol?
    private var loadedHistorySignature: String?
    // Permissions are granted out-of-process; poll while the window is open so a flag clears as soon as the
    // user fixes it. Owned here (not a view `.task`) because the window is retained (`isReleasedWhenClosed
    // = false`) — a view-owned task would never cancel and would run for the process lifetime.
    private var problemPollTask: Task<Void, Never>?
    // Shared with the recorders and the app, which suspends the global hotkey monitor while a recorder is
    // capturing so the chord can't fire an existing shortcut.
    let recordingState = HotkeyRecordingState()
    private var historyReplacementsLauncher: HistoryReplacementsLauncher?
    private let modesDir: URL
    private let betaOption: BetaUpdateOption?
    private var rulePreviewSource: ((ReplacementPreview.Destination) -> RulePreviewModel.Source)?

    init(
        settings: Settings, speechModels: SpeechModelsModel, repository: ConfigRepository, surfaces: ResolvedSurfaces,
        agentIntegrations: AgentIntegrations = .builtIn, historyStore: HistoryStore,
        onChange: @escaping (Settings) -> Void, onReload: @escaping () -> Void,
        onResetHUDPosition: @escaping () -> Void,
        onPreviewSound: @escaping (Int) -> Void,
        detectProblems: @escaping () -> [SettingsProblem],
        accessibilityTapActive: @escaping () -> Bool = { true },
        betaOption: BetaUpdateOption? = nil,
        onRelaunch: @escaping () -> Void = {},
        onEraseAllData: @escaping () -> Void = {}
    ) {
        self.detectProblems = detectProblems
        self.accessibilityTapActive = accessibilityTapActive
        self.betaOption = betaOption
        self.onRelaunch = onRelaunch
        model = SettingsModel(
            settings: settings, onChange: onChange, onReload: onReload,
            onResetHUDPosition: onResetHUDPosition, onPreviewSound: onPreviewSound,
            onEraseAllData: onEraseAllData,
            voiceCommandNotices: VoiceCommandNotices(supportDir: repository.supportDir),
            agentNames: agentIntegrations.names,
            hasCloudSpeech: speechModels.cloudModels?.hasSpeechUploader == true)
        self.speechModels = speechModels
        modesDir = repository.modesDir
        dictionary = DictionarySettingsModel(repository: repository)
        replacements = ReplacementsSettingsModel(repository: repository)
        shared = SharedVocabulariesModel(repository: repository)
        modes = ModesSettingsModel(
            repository: repository, voiceCommandsEnabled: settings.features.isEnabled(.voiceCommands),
            agentsEnabled: settings.features.isEnabled(.agents))
        modes.setAskAboutSelectionEnabled(settings.features.isEnabled(.askAboutSelection))
        let agentsDir = AgentRuntime.bridgeDirectory(supportDir: repository.supportDir)
        agents = AgentsSettingsModel(
            describeTerminal: { TerminalDescription.describe(pid: $0, surfaces: surfaces) },
            agentsDir: agentsDir, setups: ConnectorSetupRegistry(directory: agentsDir),
            connectors: agentIntegrations.connectors(
                agentsDir: agentsDir, pluginName: KeyScribePaths.variant.connectorSlug, surfaces: ConnectorSurfaces(surfaces)),
            hosts: agentIntegrations.hosts.map(\.kind))
        modes.agents = agents
        agents.listing = false
        agents.load(spokenResult: settings.agents.spokenResult)
        agents.onSpokenResultChange = { [model] in model.setSpokenResult($0) }
        agents.load(hosts: settings.agents.hosts)
        agents.onHostsChange = { [model] in model.setHosts($0) }
        aiServices = speechModels.cloudModels?.aiServices ?? AIServiceSettingsModel(repository: repository, permits: AIServiceCatalog.permits)
        history = HistoryPaneModel(
            store: historyStore,
            addDictionaryWord: { repository.addDictionaryWord($0, to: $1) },
            analyzeDictionaryWord: { VocabularyAdvisor.analyze(.word($0), in: repository.vocabularyScope(for: $1)) },
            addReplacement: { repository.addReplacement(heard: $0, replace: $1, to: $2) },
            openSettings: { _ in })
        super.init()
        historyReplacementsLauncher = HistoryReplacementsLauncher { [weak self] word, destination, name, onSaved in
            HistoryReplacementsModel(
                word: word, destination: destination, destinationName: name,
                historyEnabled: self?.model.historyEnabled ?? true,
                dependencies: .init(
                    loadSnapshot: { try historyStore.snapshot() },
                    fingerprint: { historyStore.fingerprint() },
                    vocabulary: {
                        .init(
                            global: ReplacementsSet(rules: repository.replacementRules()),
                            globalWords: repository.dictionaryWords(),
                            modes: ModeStore.loadAll(in: repository.modesDir),
                            shared: repository.sharedVocabularies())
                    },
                    save: { destination, expected, proposed, word in
                        try repository.saveReplacementBatch(
                            to: destination, expected: expected, proposed: proposed, requiringWord: word)
                    }),
                onSaved: onSaved)
        }
        rulePreviewSource = { [weak self] scope in
            let loadHistory: @Sendable () throws -> [HistorySnapshot.Item] = { try historyStore.snapshot().items }
            let (modesDir, supportDir) = (repository.modesDir, repository.supportDir)
            let config: @Sendable () -> RuleEffectPreview.Config = {
                RuleEffectPreview.Config(
                    modes: ModeStore.loadAll(in: modesDir),
                    dictionary: DictionaryStore.loadOrDefault(supportDir: supportDir),
                    replacements: ReplacementsStore.loadOrDefault(supportDir: supportDir),
                    shared: SharedVocabularyStore.load(in: SharedVocabularyStore.directory(in: supportDir)).vocabularies)
            }
            let historyEnabled = self?.model.historyEnabled ?? true
            return RulePreviewModel.Source(scope: scope, config: config, history: historyEnabled ? loadHistory : nil)
        }
        history.mishearingsFinder = { [weak self] word, scope, onSaved in self?.mishearingsFinder(word, scope, onSaved) }
        history.mishearingHints = { entry in
            let supportDir = repository.supportDir
            let modesDir = repository.modesDir
            let heard = entry.heard
            let modeName = entry.modeName
            return await HistoryReplacementsModel.offMain {
                let vocabulary = HistoryReplacementsModel.Vocabulary(
                    global: ReplacementsStore.loadOrDefault(supportDir: supportDir),
                    globalWords: DictionaryStore.loadOrDefault(supportDir: supportDir).words,
                    modes: ModeStore.loadAll(in: modesDir),
                    shared: SharedVocabularyStore.load(in: SharedVocabularyStore.directory(in: supportDir)).vocabularies)
                return HistoryReplacementsModel.mishearingHints(heard: heard, modeName: modeName, vocabulary: vocabulary)
            }
        }
        history.openSettings = { [weak self] destination in self?.navigation.destination = destination }
        agents.onOpenAIServices = { [weak self] in self?.navigation.destination = .aiServices }
        history.voiceCommandsEnabled = { repository.voiceCommandsEnabled }
        modes.voiceCommands.previousApp = { [weak self] in self?.historyPreviousApp }
        history.copyText = { TextInserter.copyToClipboard($0) }
        aiServices.onCreateModeWithConnection = { [weak self] connectionId in
            guard let self else { return }
            self.modes.createWithConnection(connectionId: connectionId)
            self.navigation.destination = .modes
        }
    }

    // The History finder for a word in a correction scope; nil when there is no saved History to search.
    func mishearingsFinder(
        _ word: String, _ scope: CorrectionDestination.Scope, _ onSaved: @escaping (Int) -> Void
    ) -> HistoryReplacementsModel? {
        guard let launcher = historyReplacementsLauncher else { return nil }
        let destination: ReplacementPreview.Destination
        let name: String
        switch scope {
        case .global:
            destination = .global
            name = "Global"
        case .mode(let id):
            destination = .mode(id)
            name = ModeStore.loadAll(in: modesDir).first { $0.id == id }?.name ?? id
        case .shared(let id):
            destination = .shared(id)
            shared.reload()
            name = shared.vocabulary(id)?.name ?? id
        }
        return launcher.make(word, destination, name, onSaved)
    }

    func update(settings: Settings) {
        model.apply(settings)
        agents.load(spokenResult: settings.agents.spokenResult)
        agents.load(hosts: settings.agents.hosts)
        modes.setVoiceCommandsEnabled(settings.features.isEnabled(.voiceCommands))
        modes.setAgentsEnabled(settings.features.isEnabled(.agents))
        modes.setAskAboutSelectionEnabled(settings.features.isEnabled(.askAboutSelection))
        speechModels.syncActive(settings.stt.engine)
        speechModels.syncSTT(settings.stt)
    }

    func refreshProblems() { problems.update(detectProblems()) }

    var onErrorsChanged: ((Bool) -> Void)? {
        get { problems.onErrorsChanged }
        set { problems.onErrorsChanged = newValue }
    }

    func refreshConfigIssues(_ issues: [ConfigFileIssue]) {
        if model.configIssues != issues { model.configIssues = issues }
        problems.updateAdvisories(issues.contains { !$0.isError } ? [.advanced] : [])
    }

    // Connections whose last user-run Test Connection failed — drives the error badge.
    var failedConnectionIds: Set<String> { aiServices.failedTestIds }

    func presentMode(id: String) {
        modes.selectedID = id
        present(.modes)
    }

    func presentSharedVocabulary(id: String, draft: ComposerSeed? = nil) {
        shared.reload()
        navigation.composerSeed = draft
        navigation.vocabularyScope = .shared(id)
        present(.vocabulary)
    }

    func presentAIService(id: String) {
        aiServices.reload()
        aiServices.selectedID = aiServices.connections.first(where: { $0.id == id })?.id
        present(.aiServices)
    }

    func present(_ destination: SettingsDestination? = nil) {
        // Capture BEFORE activating our own window — after NSApp.activate the frontmost app is KeyScribe.
        // Skip when we are already frontmost (a re-invoke while Settings is key) so a real prior app isn't
        // overwritten with self. Re-seeds on every open, replacing any stale value from a previous session.
        let priorApp = NSWorkspace.shared.frontmostApplication
        if priorApp?.bundleIdentifier != Bundle.main.bundleIdentifier {
            historyPreviousApp = priorApp
        }
        refreshProblems()
        startProblemPoll()
        agents.listing = true
        onOpenChange?(true)
        if let destination { navigation.destination = destination }
        if let window {
            if !window.isVisible { AppActivationPolicy.pushRegular() }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let root = SettingsRootView(
            general: model, speechModels: speechModels, dictionary: dictionary,
            replacements: replacements, shared: shared, aiServices: aiServices, modes: modes, history: history,
            problems: problems, navigation: navigation, recordingState: recordingState,
            accessibilityTapActive: accessibilityTapActive, betaOption: betaOption, onRelaunch: onRelaunch,
            onHistoryPaneChange: { [weak self] active in self?.handleHistoryPaneChange(active: active) },
            historyReplacements: historyReplacementsLauncher,
            rulePreviewSource: rulePreviewSource)
        let hosting = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: hosting)
        window.title = "\(Branding.appName) Settings"
        window.styleMask = [.titled, .closable, .resizable]
        window.collectionBehavior = .fullScreenNone
        window.setContentSize(NSSize(width: 940, height: 640))
        window.minSize = NSSize(width: 760, height: 520)
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self
        AppActivationPolicy.pushRegular()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    func windowWillClose(_ notification: Notification) {
        problemPollTask?.cancel()
        problemPollTask = nil
        agents.listing = false
        onOpenChange?(false)
        // "Navigated away" equals "closed" for retained transcript state — a memory/privacy invariant.
        handleHistoryPaneChange(active: false)
        // Drop the paste-target only on real close (not on pane-switch, where it must persist) so a reopen
        // re-seeds a fresh one in present() instead of pasting into a stale app from a prior session.
        historyPreviousApp = nil
        AppActivationPolicy.popRegular()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // Dictations may have landed (or retention changed) while Settings was open in the background — the
        // signature-gated reload is cheap, so re-check when the window regains focus while History is showing.
        if navigation.destination == .history { reloadHistoryIfNeeded() }
        if navigation.destination == .vocabulary {
            Task { await history.refreshHistoryAvailability() }
        }
    }

    // Reload on entering the History pane; release on leaving — no parsed transcripts stay retained while
    // History is off screen (memory/privacy invariant). Also drives the previousApp tracking observer.
    private func handleHistoryPaneChange(active: Bool) {
        if active {
            // previousApp is seeded in present() (before activation) and refreshed by the observer — not
            // re-captured here, where the frontmost app is already KeyScribe. It must also survive an
            // in-window pane switch away and back, so it is cleared only on window close, not here.
            registerHistoryActivationObserver()
            history.sweepRetention(days: model.retentionDays)
            reloadHistoryIfNeeded()
        } else {
            removeHistoryActivationObserver()
            history.releaseForClose()
            loadedHistorySignature = nil
        }
    }

    func historyRetentionChanged(days: Int) {
        history.sweepRetention(days: days)
        historyDidChange()
    }

    func historyDidChange() {
        guard window?.isVisible == true, navigation.destination == .history else { return }
        history.reload()
        loadedHistorySignature = history.storeSignature()
    }

    private func reloadHistoryIfNeeded() {
        let signature = history.storeSignature()
        guard signature != loadedHistorySignature else { return }
        history.reload()
        loadedHistorySignature = signature
    }

    private func registerHistoryActivationObserver() {
        guard historyActivationObserver == nil else { return }
        let selfBundleId = Bundle.main.bundleIdentifier
        historyActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Track only while the History pane is selected and the window is visible, so switching
                // panes doesn't keep re-seeding previousApp.
                guard let self, self.navigation.destination == .history, self.window?.isVisible == true,
                      let app = NSWorkspace.shared.frontmostApplication,
                      app.bundleIdentifier != selfBundleId else { return }
                self.historyPreviousApp = app
            }
        }
    }

    private func removeHistoryActivationObserver() {
        if let historyActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(historyActivationObserver)
        }
        historyActivationObserver = nil
    }

    private func startProblemPoll() {
        problemPollTask?.cancel()
        problemPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                self.refreshProblems()
                if self.navigation.destination == .vocabulary {
                    await self.history.refreshHistoryAvailability()
                }
            }
        }
    }
}

struct SettingsRootView: View {
    @ObservedObject var general: SettingsModel
    @ObservedObject var speechModels: SpeechModelsModel
    @ObservedObject var dictionary: DictionarySettingsModel
    @ObservedObject var replacements: ReplacementsSettingsModel
    @ObservedObject var shared: SharedVocabulariesModel
    @ObservedObject var aiServices: AIServiceSettingsModel
    @ObservedObject var modes: ModesSettingsModel
    @ObservedObject var history: HistoryPaneModel
    @ObservedObject var problems: SettingsProblemModel
    @ObservedObject var navigation: SettingsNavigationModel
    @ObservedObject var recordingState: HotkeyRecordingState
    var accessibilityTapActive: () -> Bool = { true }
    var betaOption: BetaUpdateOption?
    var onRelaunch: () -> Void = {}
    var onHistoryPaneChange: (Bool) -> Void = { _ in }
    var historyReplacements: HistoryReplacementsLauncher? = nil
    var rulePreviewSource: ((ReplacementPreview.Destination) -> RulePreviewModel.Source)? = nil
    // The sidebar selection is mirrored through local @State so SwiftUI's selection write never mutates the
    // navigation ObservableObject during a view update (which logs "Publishing changes from within view
    // updates" and re-enters the backing NSTableView). navigation.destination is synced in `.onChange`,
    // which runs outside the update pass.
    @State private var destination: SettingsDestination?

    private func shadowedHotkeys() -> Set<String> {
        var ordered = HotkeyConflicts.modeRegistrants(modes.registeredModes)
        ordered.append(.init(id: GlobalHotkey.vocabularyId, key: general.addVocabularyShortcut))
        ordered.append(.init(id: GlobalHotkey.pasteLastId, key: general.pasteLastShortcut))
        return HotkeyConflicts.shadowed(ordered)
    }

    private func sidebarAccessibilityLabel(_ destination: SettingsDestination) -> String {
        switch problems.marker(for: destination) {
        case .failure: "\(destination.title), needs attention"
        case .advisory: "\(destination.title), has a warning"
        case nil: destination.title
        }
    }

    var body: some View {
        NavigationSplitView {
            List(SettingsDestination.allCases, selection: $destination) { destination in
                HStack {
                    Label(destination.title, systemImage: destination.symbol)
                    Spacer()
                    if let marker = problems.marker(for: destination) {
                        Circle().fill(marker == .failure ? Color.red : Color.orange).frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(sidebarAccessibilityLabel(destination))
                .accessibilityIdentifier(AccessibilityID.Settings.Sidebar.id(for: destination))
                .tag(destination)
            }
            .disabled(recordingState.isRecording)
            .navigationTitle("Settings")
            .frame(minWidth: 180)
        } detail: {
            switch destination ?? .general {
            case .general:
                let shadowed = shadowedHotkeys()
                GeneralSettingsView(
                    model: general,
                    vocabularyShadowed: shadowed.contains(GlobalHotkey.vocabularyId),
                    pasteLastShadowed: shadowed.contains(GlobalHotkey.pasteLastId),
                    directMode: modes.modes.first(where: { $0.id == Mode.directId }),
                    onEditPlainDictation: {
                        modes.selectedID = Mode.directId
                        navigation.destination = .modes
                    })
            case .speechModels:
                SpeechModelsView(model: speechModels, settings: general)
            case .vocabulary:
                VocabularySettingsView(
                    dictionary: dictionary, replacements: replacements, shared: shared, modes: modes,
                    navigationSelection: $navigation.vocabularyScope,
                    composerSeed: $navigation.composerSeed,
                    onEditMode: { id in
                        modes.selectedID = id
                        navigation.destination = .modes
                    },
                    historyReplacements: history.hasStoredHistory ? historyReplacements : nil,
                    rulePreviewSource: rulePreviewSource)
                    .task {
                        if historyReplacements != nil { await history.refreshHistoryAvailability() }
                    }
            case .aiServices:
                AIServiceSettingsView(model: aiServices)
            case .modes:
                ModesSettingsView(
                    model: modes, brokenConnectionIds: aiServices.failedTestIds, agentHasError: problems.agentHasError,
                    cloudSpeechConnection: speechModels.cloudModels?.currentConnectionName,
                    onOpenSpeechModels: { navigation.destination = .speechModels }
                ) { modeID in
                    navigation.openVocabulary(for: modeID)
                }
            case .history:
                HistoryPaneView(model: history, settings: general)
            case .permissions:
                PermissionsSettingsView(
                    accessibilityTapActive: accessibilityTapActive, onRelaunch: onRelaunch)
            case .advanced:
                AdvancedSettingsView(model: general, betaOption: betaOption)
            }
        }
        .frame(minWidth: 760, idealWidth: 940, minHeight: 520, idealHeight: 640)
        .environmentObject(recordingState)
        .onAppear {
            destination = navigation.destination
            if navigation.destination == .history { onHistoryPaneChange(true) }
        }
        .onChange(of: destination) { _, new in if navigation.destination != new { navigation.destination = new } }
        .onChange(of: navigation.destination) { old, new in
            if destination != new { destination = new }
            if new == .history { onHistoryPaneChange(true) }
            else if old == .history { onHistoryPaneChange(false) }
        }
    }
}

enum SettingsDestination: CaseIterable, Hashable, Identifiable {
    case general
    case speechModels
    case vocabulary
    case aiServices
    case modes
    case history
    case permissions
    case advanced

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .speechModels: "Speech Models"
        case .vocabulary: "Vocabulary"
        case .aiServices: "AI Services"
        case .modes: "Modes"
        case .history: "History"
        case .permissions: "Permissions"
        case .advanced: "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .speechModels: "waveform"
        case .vocabulary: "text.book.closed"
        case .aiServices: "wand.and.stars"
        case .modes: "square.stack.3d.up"
        case .history: "clock"
        case .permissions: "lock"
        case .advanced: "slider.horizontal.3"
        }
    }
}

private struct AdvancedSettingsView: View {
    @ObservedObject var model: SettingsModel
    let betaOption: BetaUpdateOption?
    @State private var confirmingErase = false

    private func featureToggle(_ feature: Feature) -> some View {
        Toggle(isOn: model.binding(for: feature)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title)
                Text(feature.summary(agents: model.agentNames))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier(AccessibilityID.Settings.Advanced.feature(feature.id))
    }

    var body: some View {
        Form {
            Section("Configuration") {
                Button("Reveal Config in Finder") { model.revealConfig() }
                    .accessibilityIdentifier(AccessibilityID.Settings.Advanced.revealConfig)
                Button("Reload Configuration") { model.reload() }
                    .accessibilityIdentifier(AccessibilityID.Settings.Advanced.reloadConfig)
                ForEach(model.configIssues) { issue in
                    PaneNoticeRow(notice: PaneNotice(
                        issue: issue, fileURL: KeyScribePaths.supportDir.appendingPathComponent(issue.relativePath)))
                        .accessibilityIdentifier(AccessibilityID.Settings.Advanced.configIssue(issue.relativePath))
                }
                Text("Config edits are detected automatically. A file that can’t be read, or a key \(Branding.appName) doesn’t recognize, is reported here rather than silently ignored. To have an agent build or edit a mode, open the agent in the config folder; its AGENTS.md explains the format.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Diagnostics") {
                HStack(spacing: 8) {
                    Button("Copy Diagnostics") { model.copyDiagnostics() }
                        .accessibilityIdentifier(AccessibilityID.Settings.Advanced.copyDiagnostics)
                    if let message = model.diagnosticsStatus {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Copies a summary of this install — version, permissions, speech model, mode settings, and how your recent dictations ended — for pasting into a bug report. It contains no transcript text, clipboard contents, or API keys.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Interface repair") {
                Button("Reset HUD Position") { model.resetHUDPosition() }
                    .accessibilityIdentifier(AccessibilityID.Settings.Advanced.resetHUDPosition)
                Text("Drag the HUD to flick it to any edge or corner; it stays there. Reset returns it to the bottom center.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !model.experimentalFeatures.isEmpty {
                Section("Experimental features") {
                    ForEach(model.experimentalFeatures, id: \.self) { feature in
                        featureToggle(feature)
                        ForEach(feature.dependents, id: \.self) { dependent in
                            featureToggle(dependent)
                                .padding(.leading, 20)
                                .disabled(!model.isEnabled(feature))
                        }
                    }
                    Text("Opt in to features still under development. They default off and may change or be removed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .alert(VoiceCommandNotices.Kind.apps.title, isPresented: $model.confirmingVoiceCommands) {
                    Button("Enable Voice Commands") { model.confirmVoiceCommands() }
                        .accessibilityIdentifier(AccessibilityID.Mode.VoiceCommands.appNoticeConfirm)
                    Button("Cancel", role: .cancel) {}
                        .accessibilityIdentifier(AccessibilityID.Mode.VoiceCommands.appNoticeCancel)
                } message: {
                    Text(VoiceCommandNotices.Kind.apps.message)
                }
            }
            if let betaOption {
                Section("Updates") {
                    Toggle(betaOption.label, isOn: $model.betaUpdates)
                        .accessibilityIdentifier(AccessibilityID.Settings.Advanced.betaUpdates)
                    Text(betaOption.help)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Reset \(Branding.appName)") {
                Button(role: .destructive) { confirmingErase = true } label: {
                    Label("Erase All \(Branding.appName) Data…", systemImage: "trash").foregroundStyle(.red)
                }
                .accessibilityIdentifier(AccessibilityID.Settings.Advanced.eraseAllData)
                Text("Permanently deletes your modes, settings, AI services, saved keys, and dictation history, then restarts \(Branding.appName). Downloaded speech models and system permissions are kept. This cannot be undone.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(16)
        .alert("Erase all \(Branding.appName) data?", isPresented: $confirmingErase) {
            Button("Erase All Data", role: .destructive) { model.eraseAllData() }
                .accessibilityIdentifier(AccessibilityID.Settings.Advanced.eraseConfirmConfirm)
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier(AccessibilityID.Settings.Advanced.eraseConfirmCancel)
        } message: {
            Text("This permanently deletes your modes, settings, AI services, saved keys, and dictation history, and restarts \(Branding.appName). Downloaded speech models and system permissions are kept. This cannot be undone.")
        }
    }
}

@MainActor
final class SettingsModel: ObservableObject {
    @Published var sounds: Bool { didSet { persist() } }
    @Published var soundVolume: Double { didSet { if !draggingSoundVolume { persist() } } }
    @Published var keepDisplayAwake: Bool { didSet { persist() } }
    @Published var otherAudio: OtherAudio { didSet { persist() } }
    @Published var outputsLeftUnchanged: [String] { didSet { persist() } }
    @Published private(set) var currentOutput: CurrentOutput?
    private let readCurrentOutput: () -> CurrentOutput?
    private let watchOutput: @MainActor (@escaping @MainActor () -> Void) -> Void
    private var watchingOutput = false

    struct CurrentOutput: Equatable, Sendable {
        let route: String
        let name: String
    }

    func leavesUnchanged(_ output: CurrentOutput) -> Binding<Bool> {
        Binding(
            get: { self.outputsLeftUnchanged.contains(output.route) },
            set: { on in
                guard on != self.outputsLeftUnchanged.contains(output.route) else { return }
                if on { self.outputsLeftUnchanged.append(output.route) } else {
                    self.outputsLeftUnchanged.removeAll { $0 == output.route }
                }
            })
    }

    func refreshCurrentOutput() {
        currentOutput = readCurrentOutput()
    }

    func watchCurrentOutput() {
        refreshCurrentOutput()
        guard !watchingOutput else { return }
        watchingOutput = true
        watchOutput { [weak self] in self?.refreshCurrentOutput() }
    }
    @Published var hudAppearance: HUDAppearance { didSet { persist() } }
    @Published var loadOnLogin: Bool { didSet { persist() } }
    @Published var betaUpdates: Bool { didSet { persist() } }
    @Published var historyEnabled: Bool { didSet { persist() } }
    @Published var retentionDays: Int { didSet { persist() } }
    @Published var eviction: String { didSet { persist() } }
    @Published var addVocabularyShortcut: String { didSet { persist() } }
    @Published var pasteLastShortcut: String { didSet { persist() } }
    // Feature-flag enabled state, keyed by Feature.id, populated for every Feature.allCases. One toggle each.
    @Published var featureStates: [String: Bool] { didSet { persist() } }
    @Published var confirmingVoiceCommands = false
    let voiceCommandNotices: VoiceCommandNotices
    let agentNames: [String]
    @Published private(set) var diagnosticsStatus: String?
    @Published var configIssues: [ConfigFileIssue] = []
    private var diagnosticsStatusTask: Task<Void, Never>?
    // Empty string = follow the system default input; any other value is a CoreAudio device UID.
    @Published var inputDeviceUID: String { didSet { persist() } }
    // Name last seen for `inputDeviceUID`, so a disconnected preferred device still reads as itself in the
    // picker. Refreshed from the live device whenever one is connected.
    private var storedInputDeviceName: String?

    struct InputDeviceOption: Identifiable, Equatable {
        let id: String
        let label: String
        let connected: Bool
    }

    // Picker rows: "Follow macOS Input" first, then every connected input device. If the saved preference
    // points at a disconnected device, append a trailing disabled row (last-seen name) so the picker renders
    // the current selection instead of silently snapping.
    var inputDeviceOptions: [InputDeviceOption] {
        var options = [InputDeviceOption(id: "", label: "Use Mac’s current input", connected: true)]
        let live = currentAudioSnapshot().devices
        options += live.map { InputDeviceOption(id: $0.uid, label: $0.name, connected: true) }
        if !inputDeviceUID.isEmpty, !live.contains(where: { $0.uid == inputDeviceUID }) {
            let name = storedInputDeviceName ?? "Preferred device"
            options.append(InputDeviceOption(id: inputDeviceUID, label: "\(name) (not connected)", connected: false))
        }
        return options
    }

    var microphoneStatusText: String {
        let snapshot = currentAudioSnapshot()
        return Self.microphoneStatusText(
            inputDeviceUID: inputDeviceUID,
            storedInputDeviceName: storedInputDeviceName,
            liveDevices: snapshot.devices,
            systemDefault: snapshot.systemDefault)
    }

    nonisolated static func microphoneStatusText(
        inputDeviceUID: String,
        storedInputDeviceName: String?,
        liveDevices: [AudioInputDevices.Device],
        systemDefault: AudioInputDevices.Device?
    ) -> String {
        let systemName = systemDefault?.name ?? "No Mac input"
        guard !inputDeviceUID.isEmpty else {
            return systemDefault == nil ? "No Mac input available." : "Using your Mac’s input: \(systemName)."
        }
        if let selected = liveDevices.first(where: { $0.uid == inputDeviceUID }) {
            guard let systemDefault, systemDefault.uid != selected.uid else {
                return "Using \(selected.name)."
            }
            return "Using \(selected.name). Your Mac’s input is \(systemDefault.name)."
        }
        let preferredName = storedInputDeviceName ?? "Selected microphone"
        return systemDefault == nil
            ? "\(preferredName) is unavailable. No Mac input available."
            : "\(preferredName) is unavailable. Using your Mac’s input: \(systemName)."
    }

    var evictions: [(id: String, label: String)] {
        [
            ("fastest", "Fastest — keep model and mic ready"),
            ("balanced", "Balanced — release after \(Self.idleLabel(settings.stt.evictionIdleSeconds)) idle"),
            ("frugal", "Frugal — load only when dictating"),
        ]
    }

    var evictionSummary: String {
        let label = evictions.first { $0.id == eviction }?.label ?? "Fastest"
        let shortLabel = label.components(separatedBy: " — ").first ?? label
        return shortLabel == "Fastest" ? "Fastest start-up" : shortLabel
    }

    var evictionFooter: String {
        let info = SpeechModelCatalog.entry(for: settings.stt.engine)
        return EvictionCopy.footer(
            policy: Eviction(rawValue: eviction) ?? .fastest,
            modelName: info?.displayName ?? "the active model",
            systemManaged: info?.systemManaged ?? false,
            idleLabel: Self.idleLabel(settings.stt.evictionIdleSeconds))
    }

    static func idleLabel(_ seconds: Int?) -> String {
        let s = seconds ?? Int(EvictionPolicy.defaultIdleSeconds)
        if s % 3600 == 0 { return "\(s / 3600) hr" }
        if s % 60 == 0 { return "\(s / 60) min" }
        return "\(s) sec"
    }

    let experimentalFeatures: [Feature]
    private var settings: Settings
    private let onChange: (Settings) -> Void
    private let onReload: () -> Void
    private let onResetHUDPosition: () -> Void
    private let onPreviewSound: (Int) -> Void
    private let onEraseAllData: () -> Void
    private var audioSnapshot: (loadedAt: Date, devices: [AudioInputDevices.Device], systemDefault: AudioInputDevices.Device?)?
    private static let audioSnapshotTTL: TimeInterval = 1
    private var loading = false
    // A continuous Slider writes its binding on every drag tick, and each persist() rewrites settings.toml
    // AND runs applySettingsEffects — which re-registers the Carbon hotkeys and the mouse tap. Hold the
    // writes until the drag ends, the way CommittedTextField commits on end-of-edit. The guard sits on
    // soundVolume's own didSet, NOT inside persist(): a drag whose end never arrives (the window closed
    // mid-gesture) would otherwise strand the flag and silently block every other setting from saving.
    // Narrowed like this, the worst case is that the in-flight volume rides along on the next edit.
    private var draggingSoundVolume = false

    init(
        settings: Settings, onChange: @escaping (Settings) -> Void,
        onReload: @escaping () -> Void, onResetHUDPosition: @escaping () -> Void,
        onPreviewSound: @escaping (Int) -> Void = { _ in },
        onEraseAllData: @escaping () -> Void = {},
        voiceCommandNotices: VoiceCommandNotices? = nil,
        agentNames: [String] = [],
        hasCloudSpeech: Bool = false,
        currentOutput: @escaping () -> CurrentOutput? = SettingsModel.systemCurrentOutput,
        watchOutput: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = SystemOutputAudio.watchCurrentRoute
    ) {
        self.settings = settings
        experimentalFeatures = Feature.topLevel.filter { hasCloudSpeech || $0 != .cloudTranscription }
        self.readCurrentOutput = currentOutput
        self.watchOutput = watchOutput
        self.agentNames = agentNames
        self.voiceCommandNotices = voiceCommandNotices ?? VoiceCommandNotices(supportDir: KeyScribePaths.supportDir)
        self.onChange = onChange
        self.onReload = onReload
        self.onResetHUDPosition = onResetHUDPosition
        self.onPreviewSound = onPreviewSound
        self.onEraseAllData = onEraseAllData
        sounds = settings.duringDictation.sounds
        soundVolume = Double(settings.duringDictation.soundVolumePercent) / 100
        keepDisplayAwake = settings.duringDictation.keepDisplayAwake
        otherAudio = settings.duringDictation.otherAudio
        outputsLeftUnchanged = settings.duringDictation.outputsLeftUnchanged
        hudAppearance = settings.hud.appearance
        loadOnLogin = settings.loadOnLogin
        betaUpdates = settings.updates.beta
        historyEnabled = settings.history.enabled
        retentionDays = settings.history.retentionDays
        eviction = settings.stt.eviction.rawValue
        addVocabularyShortcut = settings.shortcuts.addVocabulary
        pasteLastShortcut = settings.shortcuts.pasteLastDictation
        inputDeviceUID = settings.audio.inputDeviceUID ?? ""
        storedInputDeviceName = settings.audio.inputDeviceName
        featureStates = Self.featureStates(from: settings.features)
    }

    nonisolated static func systemCurrentOutput() -> CurrentOutput? {
        guard let device = SystemOutputAudio.defaultOutputDeviceID(),
              let route = SystemOutputAudio.routeKey(device) else { return nil }
        let name = SystemOutputAudio.selectedSourceName(device) ?? AudioInputDevices.name(forDeviceID: device) ?? "Unnamed output"
        return CurrentOutput(route: route, name: name)
    }

    static func featureStates(from features: Settings.Features) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: Feature.allCases.map { ($0.id, features.isSwitchedOn($0)) })
    }

    func binding(for feature: Feature) -> Binding<Bool> {
        Binding(
            get: { self.featureStates[feature.id] ?? false },
            set: { enabled in
                if enabled, feature == .voiceCommands, self.voiceCommandNotices.needsAcknowledgment(.apps) {
                    self.confirmingVoiceCommands = true
                } else {
                    self.featureStates[feature.id] = enabled
                }
            })
    }

    func isEnabled(_ feature: Feature) -> Bool { featureStates[feature.id] ?? false }

    func confirmVoiceCommands() {
        voiceCommandNotices.acknowledge(.apps)
        confirmingVoiceCommands = false
        featureStates[Feature.voiceCommands.id] = true
    }

    func apply(_ settings: Settings) {
        loading = true
        self.settings = settings
        sounds = settings.duringDictation.sounds
        soundVolume = Double(settings.duringDictation.soundVolumePercent) / 100
        keepDisplayAwake = settings.duringDictation.keepDisplayAwake
        otherAudio = settings.duringDictation.otherAudio
        outputsLeftUnchanged = settings.duringDictation.outputsLeftUnchanged
        hudAppearance = settings.hud.appearance
        loadOnLogin = settings.loadOnLogin
        betaUpdates = settings.updates.beta
        historyEnabled = settings.history.enabled
        retentionDays = settings.history.retentionDays
        eviction = settings.stt.eviction.rawValue
        addVocabularyShortcut = settings.shortcuts.addVocabulary
        pasteLastShortcut = settings.shortcuts.pasteLastDictation
        inputDeviceUID = settings.audio.inputDeviceUID ?? ""
        storedInputDeviceName = settings.audio.inputDeviceName
        featureStates = Self.featureStates(from: settings.features)
        loading = false
    }

    func revealConfig() {
        NSWorkspace.shared.activateFileViewerSelecting([KeyScribePaths.supportDir])
    }

    func copyDiagnostics() {
        let report = DiagnosticsCollector.collect().render()
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        diagnosticsStatus = pasteboard.setString(report, forType: .string)
            ? "Copied to the clipboard."
            : "Could not copy to the clipboard."
        diagnosticsStatusTask?.cancel()
        diagnosticsStatusTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled else { return }
            self.diagnosticsStatus = nil
        }
    }

    func reload() { onReload() }

    func resetHUDPosition() { onResetHUDPosition() }

    func soundVolumeEditingChanged(_ editing: Bool) {
        draggingSoundVolume = editing
        guard !editing else { return }
        persist()
        previewSound()
    }

    func previewSound() { onPreviewSound(soundVolumePercent) }

    func setHosts(_ value: [String]) {
        guard settings.agents.hosts != value else { return }
        settings.agents.hosts = value
        onChange(settings)
    }

    func setSpokenResult(_ value: SpokenResultSettings) {
        guard settings.agents.spokenResult != value else { return }
        settings.agents.spokenResult = value
        onChange(settings)
    }

    private var soundVolumePercent: Int { Int((soundVolume * 100).rounded()) }

    func eraseAllData() { onEraseAllData() }

    private func currentAudioSnapshot() -> (devices: [AudioInputDevices.Device], systemDefault: AudioInputDevices.Device?) {
        let now = Date()
        if let audioSnapshot, now.timeIntervalSince(audioSnapshot.loadedAt) < Self.audioSnapshotTTL {
            return (audioSnapshot.devices, audioSnapshot.systemDefault)
        }
        let fresh = (loadedAt: now, devices: AudioInputDevices.available(), systemDefault: AudioInputDevices.systemDefaultInput())
        audioSnapshot = fresh
        return (fresh.devices, fresh.systemDefault)
    }

    private func persist() {
        guard !loading else { return }
        settings.duringDictation = .init(
            otherAudio: otherAudio, keepDisplayAwake: keepDisplayAwake,
            sounds: sounds, soundVolumePercent: soundVolumePercent, outputsLeftUnchanged: outputsLeftUnchanged)
        settings.hud.appearance = hudAppearance
        settings.loadOnLogin = loadOnLogin
        settings.updates.beta = betaUpdates
        settings.history = .init(enabled: historyEnabled, retentionDays: retentionDays)
        settings.stt.eviction = Eviction(rawValue: eviction) ?? .fastest
        settings.shortcuts = .init(
            addVocabulary: addVocabularyShortcut,
            pasteLastDictation: pasteLastShortcut)
        if inputDeviceUID.isEmpty {
            storedInputDeviceName = nil
        } else if let live = currentAudioSnapshot().devices.first(where: { $0.uid == inputDeviceUID }) {
            storedInputDeviceName = live.name
        }
        // Mutate in place: `keepCaptures`/`keepCapturesMaxMB` live in this table but have no UI, so
        // rebuilding it would reset a hand-edited capture archive on every unrelated settings change.
        settings.audio.inputDeviceUID = inputDeviceUID.isEmpty ? nil : inputDeviceUID
        settings.audio.inputDeviceName = inputDeviceUID.isEmpty ? nil : storedInputDeviceName
        for feature in Feature.allCases {
            settings.features.setEnabled(featureStates[feature.id] ?? false, for: feature)
        }
        onChange(settings)
    }
}
