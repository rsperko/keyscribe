import AppKit
import Carbon.HIToolbox
import ServiceManagement
import KeyScribeKit

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private let agentIntegrations: AgentIntegrations
    private lazy var surfaces: Result<ResolvedSurfaces, Error> = Result { try agentIntegrations.resolve() }

    public init(agentIntegrations: AgentIntegrations = .builtIn) {
        self.agentIntegrations = agentIntegrations
        super.init()
    }

    private var resolvedSurfaces: ResolvedSurfaces {
        (try? surfaces.get()) ?? (try! AgentSurfaces().resolve())
    }

    private var settings = Settings.defaults
    private var savedSettings = Settings.defaults
    private var settingsIssue: ConfigFileIssue?
    private var provider: SpeechEngineProvider!
    private var config: ConfigCache!
    private var configWatcher: ConfigWatcher?
    // Lets the watcher tell the app's own config writes (skip) from external edits (reload).
    private let selfWriteGate = ConfigSelfWriteGate()
    private var configProblemAnnouncement = ConfigProblemAnnouncement()
    private var speechModels: SpeechModelsModel!
    private let hud = HUDController(escape: HUDPreview.escapeRegistrar(from: CommandLine.arguments))
    private let speakingHUD = SpeakingHUDController()
    private lazy var positionPicker = HUDPositionPickerController(
        currentAnchor: { [hud] in hud.currentAnchor },
        select: { [hud] in hud.setAnchor($0) },
        hudDisplay: { [hud] in hud.placementScreen().map(HUDPositionPickerController.Display.init) },
        appearance: { [weak self] in self?.settings.hud.appearance ?? .system })
    private var canMoveHUD: Bool {
        controller.canClearHUD && speakingHUD.shownName == nil
    }
    private var speakingPreview: SpeakingHUDController?
    private let menu = MenuBarController()
    private var hotkey: HotkeyMonitor!
    private var controller: DictationController!
    private var scriptedTakes: ScriptedTakeInbox?
    private var scriptedReplies: ScriptedReplies?
    private var firstRun: FirstRunController?
    private var settingsController: SettingsController!
    private var notices = NoticesController()
    private var history: HistoryStore!
    private var replacementUsage: ReplacementUsageStore!
    private var correctionPanel: CorrectionPanelController!
    private var agentRuntime: AgentRuntime?
    private var controlState: ControlStateServer?
    private var observingTools = false
    private var spokenResult: SpokenResultOutput?
    private var answers: SpokenAnswerOutput?
    private var answerOnPanel = false
    private var shownText = ""
    private var speechLowering: Set<String> = []
    private let spokenVoice = SpokenVoiceModel(installer: KokoroVoice.shared)
    private let voiceResidency = VoiceResidency.kokoro()
    private let spokenAttempts = SpokenAttempts()
    private lazy var spokenDiagnostics = SpokenReplyDiagnostics(attempts: spokenAttempts, history: { [weak self] in self?.history })
    private lazy var historySpeech = HistorySpeech()
    private let llmClient = HTTPLLMClient()
    private var configRepository: ConfigRepository!
    // Legacy crash recovery for audio state markers written by earlier builds.
    private var audioRestorer: SystemAudioStateRestorer!
    // System sleep suspends CoreAudio, so the resident capture engine's cached device binding is stale on
    // wake. Refresh it while idle (off the hot path) so the first post-wake dictation binds cleanly.
    private var wakeObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var lockMonitor: SessionLockMonitor?

    // Optional extension seams, nil by default — a build injects these (e.g. from main.swift) before
    // launch. With none set, lifecycle and bootstrap behave exactly as without them.
    public var updater: AppUpdater?
    public var usage: (any UsageSink)?
    public var cloudSpeech: CloudSpeechUploader?
    private var usageChannel: UsageChannel?
    private var lastSettingsReport: UsageSettings?
    var legacyImporter: LegacyConfigImporter?

    private let firstRunKey = ResetTool.firstRunKey
    private let forcePermissionsSetup = CommandLine.arguments.contains("--setup-permissions")
    private let forceResumeOnboarding = CommandLine.arguments.contains("--resume-onboarding")
    private let forceFirstRun = CommandLine.arguments.contains("--first-run")
    private let openSettingsOnLaunch = CommandLine.arguments.contains("--open-settings")
    private let listensForInput = !CommandLine.arguments.contains("--no-input")
    private let hudPreview = HUDPreview.state(from: CommandLine.arguments)

    public func applicationWillTerminate(_: Notification) {
        controller?.cancel()
        agentRuntime?.stop()
        controlState?.stop()
    }

    private var launched = false

    private func startControlState() {
        let server = ControlStateServer(directory: KeyScribePaths.supportDir.appendingPathComponent("control", isDirectory: true))
        do {
            try server.start()
            controlState = server
        } catch {
            Log.control.error("control-state socket not started: \(String(describing: error), privacy: .public)")
        }
    }

    enum ReopenAction: Equatable {
        case ignore
        case firstRun
        case settings
    }

    static func reopenAction(launched: Bool, firstRunActive: Bool) -> ReopenAction {
        guard launched else { return .ignore }
        return firstRunActive ? .firstRun : .settings
    }

    enum LaunchAttention: Equatable {
        case none
        case permissions
    }

    // Keyed on the grant, never on the tap: granted-but-tap-inactive is the just-granted state the
    // Permissions pane already explains with its relaunch banner. Opens once per loss, not per launch: a
    // previous launch already without access opens nothing, whether the user declined the permission or
    // just has not repaired it yet -- the code cannot tell those apart, and the menu-bar badge still
    // says so. A missing marker reads as lost, so an install upgraded from a build that never recorded
    // one is pointed at the repair once.
    static func launchAttention(
        firstRunCompleted: Bool, accessibilityGranted: Bool, accessibilityGrantedAtLastLaunch: Bool?
    ) -> LaunchAttention {
        guard firstRunCompleted, !accessibilityGranted, accessibilityGrantedAtLastLaunch != false else { return .none }
        return .permissions
    }

    static func routeLaunchAttention(
        firstRunCompleted: Bool, accessibilityGranted: Bool, defaults: UserDefaults,
        present: (SettingsDestination) -> Void
    ) {
        let previous = defaults.object(forKey: ResetTool.accessibilityAtLastLaunchKey) as? Bool
        defaults.set(accessibilityGranted, forKey: ResetTool.accessibilityAtLastLaunchKey)
        let attention = launchAttention(
            firstRunCompleted: firstRunCompleted, accessibilityGranted: accessibilityGranted,
            accessibilityGrantedAtLastLaunch: previous)
        if attention == .permissions {
            Log.config.info("accessibility missing since last launch; opening Settings on Permissions")
            present(.permissions)
        }
    }

    // An LSUIElement app has no Dock icon, so the status item is its only other entry point. When that
    // item is gone -- hidden, dragged out of the menu bar, tucked away by a menu-bar manager, or pushed
    // off a full/notched bar -- double-clicking the app is the user's remaining way in.
    public func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        switch Self.reopenAction(launched: launched, firstRunActive: firstRun != nil) {
        case .ignore: break
        case .firstRun: firstRun?.surface()
        case .settings: settingsController.present()
        }
        return true
    }

    public func applicationDidFinishLaunching(_: Notification) {
        DependencyLogging.configure()
        PasteboardReader.warm()
        if let hudPreview {
            hud.appearance = HUDPreview.appearance(from: CommandLine.arguments) ?? .system
            hud.canCancel = { true }
            hud.onEscapeCancel = { NSApp.terminate(nil) }
            hud.onCancelVoiceCommandChoice = { _ in NSApp.terminate(nil) }
            hud.onCloseHelp = { NSApp.terminate(nil) }
            if let anchor = HUDPreview.anchor(from: CommandLine.arguments) { hud.previewAnchor(anchor) }
            HUDChannel(hud: hud).present(hudPreview, hint: HUDPreview.hint(from: CommandLine.arguments))
            if CommandLine.arguments.contains("--hud-unfocused") {
                DispatchQueue.main.async { [hud] in hud.relinquishKeyFocus() }
            }
            return
        }
        if let preview = HUDPreview.speaking(from: CommandLine.arguments) {
            let previewDefaults = ScratchDefaults.make()
            if let anchor = HUDPreview.anchor(from: CommandLine.arguments) { HUDAnchorStore.save(anchor, previewDefaults) }
            let hud = SpeakingHUDController(
                defaults: previewDefaults,
                displays: HUDDisplays.live.withVisibleHeight(preview.screenHeight.map { CGFloat($0) }))
            hud.appearance = HUDPreview.appearance(from: CommandLine.arguments) ?? .system
            hud.show(name: preview.name, summary: preview.summary)
            if preview.expanded { hud.toggleSummary() }
            hud.onStop = { NSApp.terminate(nil) }
            speakingPreview = hud
            return
        }
        audioRestorer = SystemAudioStateRestorer(markerURL: KeyScribePaths.pendingSystemRestoreFile)
        audioRestorer.reconcile()
        runLegacyImportIfNeeded()
        loadSettings()
        CoreMLCompileCache.shared.startLaunchCleanup()
        let engines = EngineRegistry.makeAll(modelsDir: KeyScribePaths.modelsDir)
        ModelInstallStore.reconcile(engines: engines, selectedId: settings.stt.engine)
        Task.detached(priority: .utility) { ModelInstallStore.deleteRetiredInstallDirs() }
        let launchEngineId = EngineRegistry.launchEngineId(
            saved: settings.stt.engine, installed: ModelInstallStore.installedIds(),
            failed: ModelHealthStore.failedIds())
        let hasUsableEngine = !ModelInstallStore.installedIds().isEmpty
            || (SpeechModelCatalog.entry(for: launchEngineId)?.systemManaged ?? false)
        if hasUsableEngine {
            VADModel.ensureInBackground(in: KeyScribePaths.modelsDir)
        }
        provider = resolveProvider(engines: engines, activeId: launchEngineId)
        ModeStore.recordStarterOffersIfFresh(in: KeyScribePaths.modesDir, ledgerDir: KeyScribePaths.lkgDir)
        ensureSystemModes()
        let reconciled = ModeStore.reconcileSeeds(
            modesDir: KeyScribePaths.modesDir, ledgerDir: KeyScribePaths.lkgDir,
            settingsDir: KeyScribePaths.supportDir)
        if !reconciled.isEmpty {
            Log.models.info("seed reconcile: renamed=\(reconciled.renamed, privacy: .public) offered=\(reconciled.added, privacy: .public) updated=\(reconciled.updated, privacy: .public)")
            loadSettings()
        }
        AgentGuideWriter.refresh()
        config = ConfigCache(supportDir: KeyScribePaths.supportDir)
        replacementUsage = ReplacementUsageStore(
            supportDir: KeyScribePaths.supportDir,
            onChange: {
                Task { @MainActor in NotificationCenter.default.post(name: .replacementUsageDidChange, object: nil) }
            },
            onWriteFailure: { error in
                Log.config.error("replacement usage not saved: \(error.localizedDescription, privacy: .public)")
            },
            onUnreadableFile: { aside in
                Log.config.error("replacement usage file was unreadable; moved to \(aside.lastPathComponent, privacy: .public) and started fresh")
            })
        config.voiceCommandsEnabled = settings.features.isEnabled(.voiceCommands)
        config.agentsEnabled = settings.features.isEnabled(.agents)
        config.findsInAppsEnabled = settings.features.isEnabled(.findInApps)
        config.answersEnabled = settings.features.isEnabled(.askAboutSelection)
        configRepository = ConfigRepository(
            supportDir: KeyScribePaths.supportDir, config: config, selfWriteGate: selfWriteGate,
            replacementUsage: replacementUsage)
        configRepository.speechConnectionIDs = { [weak self] in self?.settings.stt.cloudModels.map(\.connection) ?? [] }
        configRepository.reconcileReplacementUsage()
        configRepository.onChange = { [weak self] in
            // A mode write can change enable state or trigger key, so re-register bindings. The FSEvents
            // watcher skips in-app writes (self-write echoes), so without this a mode's trigger never
            // rebinds until relaunch.
            self?.rebuildHotkeyMonitor()
            self?.refreshStatus()
            self?.controller.voiceCommandConfigurationChanged()
            // Off the write path, so saving never pays it and the next press does not either.
            Task { @MainActor [weak self] in
                self?.config.prewarm()
                self?.reportSettings()
            }
        }
        selfWriteGate.adopt(ConfigTreeSnapshot.capture(supportDir: KeyScribePaths.supportDir))
        configWatcher = ConfigWatcher(path: KeyScribePaths.supportDir.path) { [weak self, gate = selfWriteGate, dir = KeyScribePaths.supportDir] in
            // Off-main (FSEvents utility queue): skip the hop entirely on a pure self-write echo.
            guard gate.shouldReload(current: ConfigTreeSnapshot.capture(supportDir: dir)) else { return }
            Task { @MainActor in self?.reloadConfig() }
        }
        configProblemAnnouncement = ConfigProblemAnnouncement(baseline: configProblems)
        history = HistoryStore(supportDir: KeyScribePaths.supportDir)
        if let days = deletableHistoryDays(chosen: settings.history.retentionDays) {
            history.applyRetention(retentionDays: days).logFailures()
        }
        excludeHistoryFromBackups(settings.history)
        Task {
            await RequestAdaptationCache.shared.persist(to: KeyScribePaths.requestAdaptationsFile)
            await WireAPIOverrideCache.shared.persist(to: KeyScribePaths.wireOverridesFile)
        }
        Task.detached(priority: .utility) {
            CaptureLeftovers.sweep()
            try? await Task.sleep(for: .seconds(CaptureLeftovers.legacyMinimumAge))
            CaptureLeftovers.sweep()
        }
        Task.detached(priority: .utility) {
            while !Task.isCancelled {
                AgentClipboard.removeExpired(in: AgentClipboard.defaultFolder)
                try? await Task.sleep(for: AgentClipboard.pruneEvery)
            }
        }
        // Before the controller exists, so the first dictation already archives.
        CaptureArchive.publish(settings.audio)
        CaptureArchive.applyRetention()
        let scriptedCapture = KeyScribePaths.allowsDevelopmentTools ? ScriptedCapture(AudioCapture()) : nil
        controller = DictationController(
            settings: settings, provider: provider, config: config, history: history,
            replacementUsage: replacementUsage, hud: hud,
            permits: AIServiceCatalog.permits,
            audio: scriptedCapture,
            pressSnapshot: ContextProbe.initialSnapshot,
            snapshot: { [hud] in ContextProbe.snapshot(excludingWindow: hud.hudWindowID) },
            snapshotAsync: { [hud] in await ContextProbe.snapshotAsync(excludingWindow: hud.hudWindowID) },
            prefetchClipboard: { TextInserter.prefetchSnapshot() },
            discardPrefetchedClipboard: { TextInserter.discardPrefetchedSnapshot() },
            activeEngineUsable: { [weak self] engine in
                InstalledEngineFilter.shouldRun(engineId: engine.id)
                    && (self?.speechModels?.isEngineUsable(engine.id) ?? true)
            },
            isSessionLocked: { SessionLockMonitor.isSessionLocked() },
            llmClient: llmClient, cloudSpeech: cloudSpeech)
        usageChannel = usage.map { UsageChannel(sink: $0) }
        controller.attach(usage: usageChannel)
        spokenDiagnostics.attach(usage: usageChannel)
        controller.preloadActiveEngineIfNeeded()
        if let scriptedCapture {
            let engines = ScriptedEngines()
            let replies = ScriptedReplies(ledger: ScriptedReplies.ledger(supportDir: KeyScribePaths.supportDir, listensForInput: listensForInput))
            scriptedReplies = replies
            controller.engineForTake = engines.engine(for:)
            scriptedTakes = ScriptedTakeInbox(
                folder: ScriptedTakeInbox.folder(supportDir: KeyScribePaths.supportDir),
                runner: ScriptedTakeRunner(
                    target: controller, capture: scriptedCapture, engines: engines, agentModesOnly: !KeyScribePaths.variant.isDev,
                    replies: replies))
            scriptedTakes?.start()
        }
        hud.appearance = settings.hud.appearance
        hud.onTranscribeOnThisMac = { [weak self] in self?.controller.transcribeOnThisMac() }
        hud.onInsertLocalTranscript = { [weak self] in self?.controller.insertLocalTranscriptNow() }
        hud.onPasteLast = { [weak self] in self?.controller.pasteLast() }
        hud.onChooseVoiceCommand = { [weak self] id, identity in
            self?.controller.chooseVoiceCommand(choice: id, candidate: identity)
        }
        hud.onCancelVoiceCommandChoice = { [weak self] id in self?.controller.cancelVoiceCommandChoice(choice: id) }
        hud.canDismissChoice = { [weak self] id in self?.controller.isVoiceCommandChoicePending(id) ?? false }
        hud.onCloseHelp = { [weak self] in self?.controller.help.dismiss() }
        speakingHUD.onAnchorChange = { [weak self] in self?.hud.setAnchor($0) }
        hud.onHelpHover = { [weak self] hovering in self?.controller.help.hover(hovering) }
        hud.onOpenSpeechModels = { [weak self] in self?.settingsController.present(.speechModels) }
        hud.onOpenAIService = { [weak self] id in self?.settingsController.presentAIService(id: id) }
        UserInput.onInput = { [weak self] in self?.controller.noteUserInput(at: $0) }
        hud.onOpenAgents = { [weak self] mode, rows in
            self?.settingsController.presentMode(id: mode)
            self?.settingsController.agents.reveal(rows)
        }
        hud.canCancel = { [weak self] in self?.controller.isCancellable ?? false }
        hud.onKeyTaken = { [weak self] event in self?.controller.noteKeyReceivedByHUD(event) }
        hud.onVisibilityChange = { [weak self] visible in
            if visible {
                self?.positionPicker.cancel()
                self?.speakingHUD.withdrawSourceOpen()
            }
            SpeechSilencer.shared.dictationHUD(visible: visible)
        }
        hud.onEscapeCancel = { [weak self] in
            self?.hotkey?.cancelGestures()
            self?.controller.cancel()
            self?.refreshStatus()
        }

        correctionPanel = CorrectionPanelController(
            destinations: { [weak self] in self?.correctionDestinations() ?? [.global] },
            analyze: { [weak self] proposal, destination in
                guard let self else {
                    switch proposal {
                    case .word: return VocabularyAnalysis(action: .addWord)
                    case .replacement: return VocabularyAnalysis(action: .addReplacement)
                    }
                }
                return VocabularyAdvisor.analyze(proposal, in: self.configRepository.vocabularyScope(for: destination.scope))
            },
            addDictionaryWord: { [weak self] word, destination in
                self?.configRepository.addDictionaryWord(word, to: destination.scope) ?? .failed
            },
            addReplacement: { [weak self] heard, replace, regex, wholeDictation, destination in
                self?.configRepository.addReplacement(
                    heard: heard, replace: replace, regex: regex, wholeDictation: wholeDictation, to: destination.scope) ?? .failed
            },
            existingRule: { [weak self] heard, regex, destination in
                self?.configRepository.vocabularyScope(for: destination.scope).ownRule(heard: heard, regex: regex)
            },
            clipboardPaste: { [weak self] in self?.controller.clipboardPaste(for: nil) ?? ClipboardPaste() })

        menu.showsUpdateCheck = updater != nil
        menu.install()
        menu.onPasteLast = { [weak self] in self?.controller.pasteLast() }
        menu.onToggleSpokenUpdates = { [weak self] in self?.toggleSpokenUpdates() }
        menu.onOpenHistory = { [weak self] in self?.settingsController.present(.history) }
        menu.onOpenSettings = { [weak self] in self?.settingsController.present() }
        menu.onOpenSpeechModels = { [weak self] in self?.settingsController.present(.speechModels) }
        menu.onOpenModes = { [weak self] in self?.settingsController.present(.modes) }
        menu.onOpenSettingsPane = { [weak self] in self?.settingsController.present($0) }
        menu.onOpenNotices = { [weak self] in self?.notices.present() }
        menu.onMoveHUD = { [weak self] in
            guard let self, self.canMoveHUD else { return }
            self.controller.clearPassiveHUD()
            self.positionPicker.open()
        }
        menu.onMenuWillOpen = { [weak self] in
            guard let self else { return }
            self.menu.setMoveHUD(enabled: self.canMoveHUD)
            self.rebuildMenuItems()
            self.refreshStatus()
        }
        menu.onSelectNextMode = { [weak self] id in
            self?.controller.setNextModeOverride(id: id)
            self?.controller.acknowledgeNextMode()
            self?.refreshStatus()
        }
        menu.onSelectSpeechModel = { [weak self] id in self?.speechModels.select(id) }
        menu.onSelectCloudSpeechModel = { [weak self] id in self?.speechModels.cloudModels?.use(id) }
        menu.onAddVocabulary = { [weak self] in self?.correctionPanel.present() }
        menu.onUpdate = { [weak self] in self?.updater?.performUpdate() }
        updater?.setReceivesBetaUpdates(settings.updates.beta)
        updater?.onUpdateAvailable = { [weak self] in self?.menu.setUpdateAvailable(true) }
        startControlState()
        controller.onRecordingChanged = { [weak self] active in
            self?.menu.setDictating(active)
            self?.controlState?.publish(recording: active)
            if !active { self?.updater?.dictationDidFinish() }
        }
        controller.onPress = { [weak self] in
            self?.positionPicker.cancel()
            self?.speakingHUD.withdrawSourceOpen()
        }
        controller.onEngage = { [weak self] in self?.speakingHUD.withdrawSourceOpen() }
        controller.onBecameIdle = { [weak self] in
            guard let self else { return }
            // Resync gesture state on every return to idle. A controller-side end (the recording limit, a mic error,
            // a separate stop key) drops the machine to idle while a PressGesture still thinks it is recording, so
            // the next tap-to-toggle press would emit .commit into an idle machine (a no-op).
            self.hotkey?.resetIdleGestures()
            guard self.pendingHotkeyRebuild else { return }
            self.pendingHotkeyRebuild = false
            self.buildHotkeyMonitor()
        }

        speechModels = SpeechModelsModel(
            activeId: launchEngineId,
            stt: settings.stt,
            download: { [weak self] id, progress in
                guard let engine = self?.provider.engine(id) else { throw EngineUnavailable.notWired(id) }
                try await engine.load(progress: progress)
            },
            verify: { [weak self] id in
                guard let self, let engine = self.provider.engine(id) else { return .failed }
                switch await self.controller.selfTestForSettings(engine) {
                case true: return .passed
                case false: return .failed
                case nil: return .skipped
                }
            },
            evictEngine: { [weak self] id in
                guard let self, let engine = self.provider.engine(id) else { return }
                await self.controller.evictEngineForSettings(engine)
            },
            onDictionaryMatchingChange: { [weak self] stt in self?.setSTT(stt) },
            deferWhileBusy: { [weak self] work in
                guard let self else { work(); return }
                self.controller.runWhenIdle(work)
            },
            replacedActiveId: launchEngineId == settings.stt.engine ? nil : settings.stt.engine)
        Self.wireSpeechSelection(speechModels) { [weak self] in self?.selectSpeechEngine($0, $1) }
        Task { @MainActor [weak self] in
            guard await EngineRegistry.withdrawAppleSpeechIfLanguageUncovered(), let self else { return }
            self.speechModels.refreshCatalog()
            self.firstRun?.refreshCatalog()
            self.refreshStatus()
        }
        Task { [speechModels] in await speechModels?.retestChangedRoutes() }
        controller.onModelPreparationChange = { [weak self] in self?.refreshStatus() }
        controller.onModelPreparationFailed = { [weak self] id in self?.speechModels.test(id) }

        if case .failure(let error) = surfaces {
            Log.agents.error("agent integrations conflict, agents stay off: \(String(describing: error), privacy: .public)")
        }
        let aiServices = AIServiceSettingsModel(repository: configRepository, permits: AIServiceCatalog.permits)
        let cloudModels = CloudSpeechModelsModel(
            settings: settings, aiServices: aiServices, uploader: cloudSpeech,
            isLocalUsable: { [weak self] in self?.speechModels.isEngineUsable($0) == true },
            applyBeforeConnectionChange: { [weak self] in self?.setSTTBeforeConnectionChange($0) == true },
            apply: { [weak self] in self?.setSTT($0) })
        speechModels.attachCloudModels(cloudModels)
        configRepository.addChangeObserver { [weak self, weak cloudModels] in
            guard let cloudModels, cloudModels.isAvailable else { return }
            cloudModels.aiServices.reload()
            self?.refreshStatus()
        }
        settingsController = SettingsController(
            settings: settings, speechModels: speechModels, repository: configRepository, surfaces: resolvedSurfaces,
            agentIntegrations: agentIntegrations, historyStore: history,
            onChange: { [weak self] updated in self?.applySettings(updated) },
            onReload: { [weak self] in self?.reloadConfig() },
            onResetHUDPosition: { [weak self] in self?.hud.resetAnchor() },
            onPreviewSound: { [weak self] volume in
                self?.controller.previewStartCue(volumePercent: volume)
            },
            detectProblems: { [weak self] in self?.currentProblems() ?? [] },
            accessibilityTapActive: { [weak self] in self?.hotkey?.isTapActive ?? false },
            betaOption: updater?.betaOption,
            onRelaunch: { [weak self] in self?.relaunchForPermissionSetup() },
            onEraseAllData: { [weak self] in self?.eraseAllDataAndRelaunch() })
        settingsController.onErrorsChanged = { [weak self] in self?.menu.setErrorBadge($0) }
        if case .failure(let error) = surfaces {
            settingsController.agents.integrationsProblem = AgentIntegrations.describe(error)
        }
        settingsController.agents.voice = spokenVoice
        controller.spokenAttempts = spokenAttempts
        controller.deletableHistoryDays = { [weak self] in self?.deletableHistoryDays(chosen: $0) }
        controller.newConfigProblems = { [weak self] in
            guard let self else { return [] }
            return self.configProblemAnnouncement.next(current: self.configProblems)
        }
        settingsController.history.deletableDays = { [weak self] in self?.deletableHistoryDays(chosen: $0) }
        let history = settingsController.history
        history.spokenAudio = { [spokenAttempts] in spokenAttempts.attempt(forEntry: $0) }
        history.forgetSpokenAudio = { [weak self, spokenAttempts] ids in
            spokenAttempts.forget(entries: ids)
            if self?.controller.forgetSpokenReplies(ids) == true { self?.menu.setLastReply(available: false) }
        }
        history.readWithMacOSVoice = { [weak self] text, onEnd in self?.historySpeech.read(text, onEnd: onEnd) ?? .failed }
        setUpAnswers()
        spokenAttempts.onChange = { [weak history] in history?.spokenAudioChanged() }
        setUpSpokenDiagnostics(history)
        spokenVoice.onVoiceUsed = { [weak self] in self?.voiceIdle() }
        controller.onMemoryPressure = { [weak self] in
            guard let self else { return }
            if let spoken = self.spokenResult { spoken.releaseVoice() } else { self.voiceResidency.release() }
        }
        history.playHeldAudio = { [weak self] audio, onEnd in self?.historySpeech.play(audio, onEnd: onEnd) ?? .failed }
        history.stopHistorySpeech = { [weak self] in self?.historySpeech.stop() }
        controller.onSpokenReplyRecorded = { [weak self] heard, entry in
            self?.menu.setLastReply(available: true)
            self?.spokenVoice.replySaved(attempt: heard.attempt, entry: entry)
            self?.spokenDiagnostics.noteReply(heard.reply, entry: entry)
        }
        let showEntry = { [weak self] (entry: String) in
            self?.settingsController.present(.history)
            history.show(entry: entry)
        }
        menu.onOpenLastReply = { [weak self] in
            if let entry = self?.controller.lastSpokenReplyEntry { showEntry(entry) }
        }
        spokenVoice.showEntry = showEntry
        applyAgents()
        correctionPanel.openSharedVocabulary = { [weak self] id, draft in
            self?.settingsController.presentSharedVocabulary(id: id, draft: draft)
        }
        correctionPanel.mishearingsFinder = { [weak self] word, destination, onSaved in
            self?.settingsController.mishearingsFinder(word, destination.scope, onSaved)
        }
        controller.onHistoryUpdated = { [weak self] in self?.settingsController.historyDidChange() }
        settingsController.rewriteAgain = { [weak controller] entry in
            await controller?.rewriteAgain(entry) ?? .unavailable("\(Branding.appName) has quit.")
        }
        settingsController.recordingState.onChange = { [weak self] recording in
            self?.hotkey?.isSuspended = recording
        }
        let before = historyRetention
        refreshPreferredDeviceName()
        settleSettings(historyBefore: before)

        buildHotkeyMonitor()
        observeKeyboardLayoutChanges()
        observeFrontmostAppChanges()
        applyLoginItem(settings.loadOnLogin)
        if launchEngineId != settings.stt.engine { setEngine(launchEngineId) }

        // Start the tap now if permissions allow (idempotent); first-run retries via onReadyToDictate
        // once granted, so dictation works regardless of onboarding completion.
        startListening()
        let accessibilityGranted = Permissions.accessibilityStatus() == .granted
        let permissionsReady = Permissions.microphoneStatus() == .granted && accessibilityGranted
        var firstRunCompleted = false
        if forceFirstRun {
            // Dev flag: replay the full wizard regardless of the completion flag or permission state.
            presentFirstRun()
        } else if forceResumeOnboarding {
            // Relaunched from the onboarding permissions funnel — the grants now read fresh. Resume the
            // full wizard at the post-permissions step (must precede the permissionsReady branch below,
            // which would otherwise mark setup complete and show nothing, skipping AI + try-it).
            presentFirstRun(resumeOnboarding: true)
        } else if forcePermissionsSetup {
            presentFirstRun(permissionsOnly: true)
        } else if UserDefaults.standard.bool(forKey: firstRunKey) || permissionsReady {
            // Already set up (or returning) — don't re-show the wizard; record completion.
            UserDefaults.standard.set(true, forKey: firstRunKey)
            firstRunCompleted = true
        } else {
            presentFirstRun()
        }
        Self.routeLaunchAttention(
            firstRunCompleted: firstRunCompleted, accessibilityGranted: accessibilityGranted,
            defaults: .standard
        ) { [self] destination in
            // The UI-test landing flag below must keep landing on the default pane.
            guard !openSettingsOnLaunch else { return }
            settingsController.present(destination)
        }

        if openSettingsOnLaunch {
            // Test/dev flag: open the Settings window on launch so a UI test lands in a known state
            // instead of driving the LSUIElement status menu. Promote to a regular (Dock) app first so
            // XCUITest reliably sees the process reach the foreground -- an LSUIElement (.accessory) app
            // can stay "Running Background" through a cold-launch activate, timing out launch().
            NSApp.setActivationPolicy(.regular)
            settingsController.present()
            // A cold-launched agent app can settle back into the background before its first window takes
            // focus (the launching test harness is not frontmost), so re-assert activation once AppKit has
            // finished bringing the process up -- otherwise XCUITest's launch() times out on foreground.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                self?.settingsController.present()
            }
        }

        // Warm the HUD window, audio unit, cue sounds and resolved config so the FIRST dictation doesn't pay their
        // one-time realization on the hot path (handleStart reads config.resolved before the mic starts).
        // Deferred a tick so it never adds to launch itself.
        Task { @MainActor [weak self] in
            self?.hud.prewarm()
            self?.controller.prewarmCapture()
            self?.controller.prewarmCues()
            self?.config.prewarm()
            self?.reportSettings()
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.controller.refreshCaptureBinding() }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.controller.handleSystemSleep() }
        }

        lockMonitor = SessionLockMonitor { [weak self] in self?.controller.handleScreenLocked() }
        launched = true
    }

    // First-run only: before KeyScribe seeds or loads any config, let an injected importer populate the
    // support dir from a legacy app. Gated on the variant's support dir not yet existing, so it runs at
    // most once; no importer injected → no-op.
    private func runLegacyImportIfNeeded() {
        guard let legacyImporter else { return }
        let supportDir = KeyScribePaths.supportDir
        guard !FileManager.default.fileExists(atPath: supportDir.path) else { return }
        do { try legacyImporter.importIfNeeded(into: supportDir) }
        catch { Log.config.error("legacy import failed: \(error.localizedDescription, privacy: .public)") }
    }

    private func loadSettings() {
        do {
            settings = try SettingsStore.loadOrCreate(supportDir: KeyScribePaths.supportDir)
            savedSettings = settings
            settingsIssue = nil
        } catch {
            settings = Settings.defaults
            settingsIssue = .unreadable(
                SettingsStore.fileName, error: (error as? ConfigError) ?? .invalid("\(error)"), recovery: .defaults)
        }
    }

    private func resolveProvider(engines: [any SpeechEngine], activeId: String) -> SpeechEngineProvider {
        (try? SpeechEngineProvider(engines: engines, activeId: activeId))
            ?? (try! SpeechEngineProvider(engines: engines, activeId: SpeechModelCatalog.defaultEnglishId))
    }

    // The modes whose triggers stay registered while `frontBundleId` is frontmost. Constraints gate which
    // mode RUNS; without this they would not gate which key is CLAIMED, and a scoped mode's chord is
    // suppressed from the focused app by Carbon (or its mouse button swallowed outright) in every OTHER
    // app. Only bundle constraints can prove absence here — see `ModeResolver.canClaimKey`.
    private func claimableModes() -> [Mode] {
        config.modes.filter { $0.enabled && ModeResolver.canClaimKey($0, bundleId: frontBundleId) }
    }

    // Precedence order for the app-wide hotkey namespace: Modes (config order) then the two globals.
    // The losers of a chord collision are suppressed at dispatch so the higher-precedence owner fires
    // (first match wins; Modes beat the globals) — and the same set drives the Settings red-dot.
    private func shadowedHotkeyIds(in claimable: [Mode]) -> Set<String> {
        var ordered = HotkeyConflicts.modeRegistrants(claimable)
        ordered.append(.init(id: GlobalHotkey.vocabularyId, key: settings.shortcuts.addVocabulary))
        ordered.append(.init(id: GlobalHotkey.pasteLastId, key: settings.shortcuts.pasteLastDictation))
        return HotkeyConflicts.shadowed(ordered)
    }

    private func buildHotkeyMonitor() {
        guard listensForInput else {
            if hotkey == nil {
                hotkey = HotkeyMonitor(bindings: [], onStart: { _, _, _ in }, onCommit: { _ in })
            }
            return
        }
        // One claimable set feeds BOTH shadowing and the bindings. Diverge here and a mode filtered out of
        // the bindings still claims the press in `shadowed`, which drops the mode that should have taken
        // it — leaving the key with no binding at all rather than the surviving one.
        let claimable = claimableModes()
        let shadowed = shadowedHotkeyIds(in: claimable)
        let bindings: [HotkeyMonitor.Binding] = HotkeyConflicts.boundTriggers(in: claimable, shadowed: shadowed)
            .compactMap { bound in
                let tk = bound.trigger
                guard let desc = try? KeyDescriptor(parsing: tk.key) else { return nil }
                return .init(
                    triggerKey: tk.key, descriptor: desc,
                    style: tk.effectivePressStyle,
                    tapThreshold: Double(tk.tapThresholdMs) / 1000)
            }
        registeredClaimIds = claimable.map(\.id)
        let actionBindings = self.actionBindings(shadowed: shadowed)

        let layout = KeyboardLayout.current()
        let actionDescriptors = Dictionary(uniqueKeysWithValues: actionBindings
            .filter { $0.descriptor.chordKeyCode(in: layout) != nil }
            .map { ($0.id, $0.descriptor) })
        menu.setActionShortcuts(
            addVocabulary: actionDescriptors[HotkeyAction.addVocabulary.rawValue],
            pasteLast: actionDescriptors[HotkeyAction.pasteLast.rawValue])

        if hotkey == nil {
            hotkey = HotkeyMonitor(
                bindings: bindings, actionBindings: actionBindings,
                onStart: { [weak self] key, style, pressedAt in
                    self?.controller.handleStart(triggerKey: key, pressStyle: style, pressedAt: pressedAt)
                },
                onCommit: { [weak self] _ in
                    self?.controller.handleCommit()
                    self?.refreshStatus()
                },
                onAction: { [weak self] id in self?.handleHotkeyAction(id) },
                onCancel: { [weak self] key in self?.controller.cancelStartedByModifier(triggerKey: key) },
                onEngage: { [weak self] key in self?.controller.handleEngage(triggerKey: key) },
                onEngageDropped: { [weak self] key in self?.controller.handleEngageDropped(triggerKey: key) })
        } else {
            hotkey.update(bindings: bindings, actionBindings: actionBindings)
        }
    }

    // Which app's constraints the current registrations were built for. KeyScribe's own windows are
    // deliberately NOT tracked: activating Settings would unregister every scoped trigger and re-register
    // it on the way out, churning Carbon on each visit — and a trigger pressed from our own UI is not a
    // dictation into our own UI anyway.
    private var frontBundleId: String? = {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        return front == Bundle.main.bundleIdentifier ? nil : front
    }()

    private func observeFrontmostAppChanges() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            // Read off the notification before the actor hop: `note` is task-isolated, a String? is not.
            let activated = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .bundleIdentifier
            MainActor.assumeIsolated {
                guard let self else { return }
                // A bundle-less app (a helper, some CLI-launched processes) keeps the previous app's
                // registrations rather than falling back to `canClaimKey`'s nil = claim-everything. That
                // fallback is for an UNREADABLE frontmost app at launch; here the answer is known, and no
                // bundle constraint can ever match a bundle-less app, so registering every scoped mode
                // would claim keys that no mode could run on — each press resolving to no-mode and
                // aborting. Inheriting the last real app is the cheaper wrong answer of the two.
                guard let bundleId = activated,
                      bundleId != Bundle.main.bundleIdentifier,
                      bundleId != self.frontBundleId else { return }
                self.frontBundleId = bundleId
                self.controller.noteAppActivated(bundleId: bundleId)
                // Most switches change nothing — no scoped mode, or the same ones stay claimable — and a
                // rebuild tears down and re-registers every Carbon hot key, so only act on a real change.
                guard self.claimableModes().map(\.id) != self.registeredClaimIds else { return }
                self.rebuildHotkeyMonitor()
            }
        }
    }

    private func observeKeyboardLayoutChanges() {
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildHotkeyMonitor() }
        }
    }

    private enum HotkeyAction: String { case addVocabulary, pasteLast }

    // Only chord descriptors are honored — a modifier-only named key would also drive dictation and
    // makes no sense as a discrete action. An unparseable or non-chord string is silently skipped.
    private func actionBindings(shadowed: Set<String>) -> [HotkeyMonitor.ActionBinding] {
        let entries: [(HotkeyAction, String, String)] = [
            (.addVocabulary, settings.shortcuts.addVocabulary, GlobalHotkey.vocabularyId),
            (.pasteLast, settings.shortcuts.pasteLastDictation, GlobalHotkey.pasteLastId),
        ]
        return entries.compactMap { action, key, globalId in
            guard !shadowed.contains(globalId), !key.isEmpty,
                  let desc = try? KeyDescriptor(parsing: key), case .chord = desc else { return nil }
            return .init(id: action.rawValue, descriptor: desc)
        }
    }

    private func handleHotkeyAction(_ id: String) {
        guard !SessionLockMonitor.isSessionLocked() else { return }
        switch HotkeyAction(rawValue: id) {
        case .addVocabulary: correctionPanel.present()
        case .pasteLast: controller.pasteLast()
        case nil: break
        }
    }

    // Set when a config reload arrives mid-dictation: the hotkey rebuild is deferred to the next idle
    // moment (DictationController.onBecameIdle), so a key held during the reload isn't stranded by a
    // fresh PressGesture that never saw its key-down.
    private var pendingHotkeyRebuild = false

    // The claimable set the live registrations were built from, so an app switch that changes nothing
    // skips the rebuild entirely.
    private var registeredClaimIds: [String] = []

    // Drop the cached config and re-register per-mode bindings from the fresh modes. Called by the file
    // watcher (external edits) and the Settings reload button; the rebuild defers if a key is held (see
    // rebuildHotkeyMonitor).
    func reloadConfig() {
        let before = historyRetention
        // Re-seed/normalize the system Direct floor before reloading, so an external delete or hand-edit
        // of `_direct.toml` heals immediately (and Fn re-registers) instead of waiting for relaunch.
        ensureSystemModes()
        // Adopt the post-heal state BEFORE the reads below so this reload does not echo into a second one;
        // an edit landing after is caught by the next fire, never absorbed unread.
        selfWriteGate.adopt(ConfigTreeSnapshot.capture(supportDir: KeyScribePaths.supportDir))
        config.invalidate()
        // Absorb an external settings.toml edit (the Advanced pane promises edits are detected). Adopting
        // it into `settings` also means a later in-app toggle merges against the current on-disk value
        let reload = Self.settingsFileState(running: settings, saved: savedSettings, supportDir: KeyScribePaths.supportDir)
        switch reload.state {
        case .unchanged:
            settingsIssue = nil
            if reload.retriesSave { persistSettings(settings) }
            rebuildHotkeyMonitor()
        case .updated(let fresh):
            settingsIssue = nil
            savedSettings = fresh
            applySettingsEffects(fresh)   // rebuilds the hotkey monitor for us
            refreshPreferredDeviceName()
        case .invalid(let error):
            let kept: ConfigFileIssue.Recovery = settingsIssue.map { $0.kind == .unreadable(.defaults) } == true
                ? .defaults : .previousVersion
            settingsIssue = .unreadable(SettingsStore.fileName, error: error, recovery: kept)
            rebuildHotkeyMonitor()
        }
        if speechModels.cloudModels?.isAvailable == true { speechModels.cloudModels?.aiServices.reload() }
        settleSettings(historyBefore: before, replacesUnsaved: reload.replacesUnsaved)
        controller.voiceCommandConfigurationChanged()
        configRepository.notifyExternalChange()
        // Rebuild the frozen plan off this path so the first press after an edit doesn't pay the
        // modes/dictionary/fragments realization invalidate() just discarded (mirrors the launch warm).
        Task { @MainActor [weak self] in
            self?.config.prewarm()
            self?.reportSettings()
        }
    }

    private func startListening() {
        // start() registers the Carbon chord hotkeys (no permission needed) regardless of the tap, and
        // creates the modifier-only event tap only when Accessibility is already granted — untrusted it
        // defers tap creation and returns false (leaving chords working). So chord triggers never depend on
        // Accessibility, and we never poke tapCreate before the grant.
        _ = hotkey.start()
        refreshStatus()
    }

    enum SettingsFileState: Equatable {
        case unchanged
        case updated(Settings)
        case invalid(ConfigError)
    }

    static func settingsFileState(
        running: Settings, saved: Settings, supportDir: URL
    ) -> (state: SettingsFileState, replacesUnsaved: Bool, retriesSave: Bool) {
        let state = settingsFileState(current: saved, supportDir: supportDir)
        var madeByUser = running
        madeByUser.audio.inputDeviceName = saved.audio.inputDeviceName
        switch state {
        case .unchanged: return (state, false, running != saved)
        case .updated: return (state, madeByUser != saved, false)
        case .invalid: return (state, false, false)
        }
    }

    static func settingsFileState(current: Settings, supportDir: URL) -> SettingsFileState {
        do {
            let fresh = try SettingsStore.loadOrCreate(supportDir: supportDir)
            return fresh == current ? .unchanged : .updated(fresh)
        } catch {
            return .invalid((error as? ConfigError) ?? .invalid("\(error)"))
        }
    }

    nonisolated static func hotkeyConflictDetected(shadowed: Set<String>) -> Bool {
        shadowed.contains(GlobalHotkey.vocabularyId) || shadowed.contains(GlobalHotkey.pasteLastId)
    }

    static func speechEngineSelection(
        read: @escaping () -> Settings.STT, apply: @escaping (Settings.STT) -> Void
    ) -> (String, Bool) -> Void {
        { id, pickedLocal in
            var stt = read()
            if pickedLocal { stt.useLocalModel(id) }
            else { stt.setBackup(id) }
            apply(stt)
        }
    }

    private lazy var selectSpeechEngine = Self.speechEngineSelection(
        read: { [unowned self] in settings.stt },
        apply: { [unowned self] in setSTT($0) })

    private func setEngine(_ id: String) { selectSpeechEngine(id, false) }

    static func wireSpeechSelection(_ model: SpeechModelsModel, select: @escaping (String, Bool) -> Void) {
        model.onActiveChange = { select($0, false) }
        model.onLocalSelection = { select($0, true) }
    }

    private func setSTT(_ stt: Settings.STT) {
        guard stt != settings.stt else { return }
        var updated = settings
        updated.stt = stt
        applySettings(updated)
    }

    private func setSTTBeforeConnectionChange(_ stt: Settings.STT) -> Bool {
        var updated = settings
        updated.stt = stt
        return applySettings(updated, requireSaved: true)
    }

    @discardableResult
    private func applySettings(_ updated: Settings, requireSaved: Bool = false) -> Bool {
        let before = historyRetention
        let outcome = persistSettings(updated)
        if requireSaved, outcome != .saved { return false }
        applySettingsEffects(updated)
        settleSettings(historyBefore: before)
        if usageChannel != nil { Task { @MainActor [weak self] in self?.reportSettings() } }
        return true
    }

    @discardableResult
    private func persistSettings(_ updated: Settings) -> SettingsSave {
        let outcome = Self.saveSettings(updated, issue: settingsIssue, supportDir: KeyScribePaths.supportDir)
        if case .failed(let issue) = outcome {
            Log.config.error("settings write failed: \(issue.detail, privacy: .public)")
            settingsIssue = issue
            return outcome
        }
        if settingsIssue?.kind == .notSaved { settingsIssue = nil }
        guard outcome == .saved else { return outcome }
        savedSettings = updated
        recordSettingsSelfWrite()
        return outcome
    }

    // Every change to the running settings, the saved settings, or the settings problem ends here, so the status,
    // the announced problems, and what History may delete never fall behind any one path.
    private func settleSettings(historyBefore: HistoryRetentionState, replacesUnsaved: Bool = false) {
        if historyRetention != historyBefore {
            settingsController?.historyRetentionChanged(days: settings.history.retentionDays)
        }
        refreshStatus()
        if replacesUnsaved {
            _ = configProblemAnnouncement.next(current: configProblems)
            Log.config.error("settings changes that were not saved were replaced by an edit to \(SettingsStore.fileName, privacy: .public)")
            controller.announceSettingsReplaced()
        } else {
            controller.announceConfigProblems()
        }
    }

    private func reportSettings() {
        guard let usageChannel else { return }
        var effective = settings
        if cloudSpeech == nil { effective.features.setEnabled(false, for: .cloudTranscription) }
        let snapshot = UsageSettings(settings: effective, config: config.resolved, hosts: agentIntegrations.hosts.map(\.kind))
        guard snapshot != lastSettingsReport else { return }
        lastSettingsReport = snapshot
        usageChannel.send(.settings(snapshot))
    }

    enum SettingsSave: Equatable { case saved, held, failed(ConfigFileIssue) }

    // A write re-encodes the whole file, so while it holds a key nothing reads the change stays in memory only;
    // the settings.toml advisory says so.
    nonisolated static func saveSettings(_ updated: Settings, issue: ConfigFileIssue?, supportDir: URL) -> SettingsSave {
        if case .unreadable = issue?.kind { return .held }
        let file = supportDir.appendingPathComponent(SettingsStore.fileName)
        if let toml = try? String(contentsOf: file, encoding: .utf8), !SettingsStore.unknownKeys(in: toml).isEmpty {
            Log.config.error("settings not saved: \(SettingsStore.fileName, privacy: .public) has keys this app doesn't read")
            return .held
        }
        do {
            try SettingsStore.write(updated, to: supportDir)
            return .saved
        } catch {
            return .failed(.notSaved(SettingsStore.fileName, detail: error.localizedDescription))
        }
    }

    // Deleting history cannot be undone, so it follows only a retention settings.toml holds: an unsaved change
    // deletes no more than the saved value allows, and defaults standing in for an unreadable file delete nothing.
    nonisolated static func deletableHistoryDays(chosen: Int, saved: Settings, issue: ConfigFileIssue?) -> Int? {
        if issue?.kind == .unreadable(.defaults) { return nil }
        return max(chosen, saved.history.retentionDays)
    }

    private func deletableHistoryDays(chosen: Int) -> Int? {
        Self.deletableHistoryDays(chosen: chosen, saved: savedSettings, issue: settingsIssue)
    }

    struct HistoryRetentionState: Equatable { let chosen: Int; let deletable: Int? }

    nonisolated static func historyRetention(chosen: Int, saved: Settings, issue: ConfigFileIssue?) -> HistoryRetentionState {
        HistoryRetentionState(chosen: chosen, deletable: deletableHistoryDays(chosen: chosen, saved: saved, issue: issue))
    }

    private var historyRetention: HistoryRetentionState {
        Self.historyRetention(chosen: settings.history.retentionDays, saved: savedSettings, issue: settingsIssue)
    }

    private func recordSettingsSelfWrite() {
        selfWriteGate.recordSelfWrite(
            url: KeyScribePaths.supportDir.appendingPathComponent(SettingsStore.fileName),
            supportDir: KeyScribePaths.supportDir)
    }

    private func applyAgents() {
        let enabled = settings.features.isEnabled(.agents) && (try? surfaces.get()) != nil
        guard enabled != (agentRuntime != nil) else { return }
        if enabled {
            do {
                let setups = settingsController.agents.setups
                let surfaces = resolvedSurfaces
                let processes = AgentProcessTable(surfaces: surfaces)
                let runtime = try AgentRuntime(
                    supportDir: KeyScribePaths.supportDir, surfaces: surfaces, placeSources: agentIntegrations.placeSources.map { $0() },
                    discovery: agentIntegrations.discoveries(setups: setups, processes: processes), setups: setups,
                    legacyAgent: AgentKind.claude.id, hosts: agentIntegrations.hosts, addresses: agentIntegrations.agentAddresses,
                    hostAllowed: { [weak agents = settingsController.agents] in agents?.isTurnedOn(id: $0) ?? false })
                setups.onChange = { [weak hub = runtime.hub] in Task { @MainActor in await hub?.rescan(wantingHosts: true) } }
                runtime.hub.onNotice = { [weak self] in self?.controller.showAgentNotice($0, request: $1, conversation: $2) }
                runtime.hub.onForget = { [weak self] in self?.controller.forgetAgentReceipt(request: $0) }
                runtime.hub.onLeftInPromptBox = { [weak self] request, conversation, handle in
                    Task { await self?.controller.sendLeftInPromptBox(request: request, conversation: conversation, handle: handle) }
                }
                runtime.hub.onDelivery = { [weak self] in self?.controller.recordAgentDelivery($1, request: $0) }
                runtime.hub.onChange = { [weak self, weak hub = runtime.hub] in
                    guard let hub else { return }
                    self?.showAgents(hub)
                }
                settingsController.agents.onRename = { [weak hub = runtime.hub] in try hub?.rename($0, to: $1) }
                settingsController.agents.onReloadNames = { [weak hub = runtime.hub] in hub?.reloadNames() }
                settingsController.agents.renameCheck = { [weak hub = runtime.hub] in hub?.renameProblem($0, to: $1) }
                settingsController.agents.nativeRoster = { [weak hub = runtime.hub] in hub?.nativeRoster ?? AgentNativeRoster() }
                settingsController.agents.defaultName = { [weak hub = runtime.hub] in hub?.defaultName(for: $0) }
                settingsController.agents.onUseDefaultName = { [weak hub = runtime.hub] in try hub?.useDefaultName($0) }
                settingsController.agents.onRetire = { [weak runtime] in runtime?.retire(installation: $0) }
                settingsController.agents.onDisconnect = { [weak hub = runtime.hub] in hub?.disconnect($0) }
                settingsController.agents.onReconnect = { [weak hub = runtime.hub] in hub?.reconnect($0) }
                settingsController.agents.onRetrySavingExclusions = { [weak hub = runtime.hub] in hub?.retrySavingExclusions() }
                settingsController.agents.onShow = { [weak hub = runtime.hub] id in Task { _ = await hub?.open(id) } }
                settingsController.agents.onCancelReadAloud = { [weak hub = runtime.hub] in hub?.cancelReadAloud($0) }
                settingsController.agents.onCheckAgain = { [weak hub = runtime.hub] in Task { await hub?.rescan(rereadingTitles: true, wantingHosts: true) } }
                settingsController.agents.roster = { [weak self, weak hub = runtime.hub] in
                    guard let hub else { return AgentsSettingsModel.Roster() }
                    let hidden = hub.unnameable(onScreen: hub.onScreen)
                    return AgentsSettingsModel.Roster(
                        conversations: hidden.isEmpty ? hub.directory.conversations : hub.directory.conversations.filter { !hidden.contains($0.id) },
                        candidates: hub.candidates, disconnected: hub.disconnected,
                        olderConnectors: hub.olderConnectors, lastSeen: hub.lastSeen,
                        readAloud: hub.readAloud.union(self?.spokenResult?.pendingRequested ?? []), readNextAloud: hub.readNextAloud,
                        prompts: hub.openPrompts)
                }
                showAgents(runtime.hub)
                let spoken = SpokenResultOutput(
                    client: llmClient, permits: AIServiceCatalog.permits, speech: spokenVoice.makeSpeech(attempts: spokenAttempts),
                    settings: { [weak self] in self?.settings.agents.spokenResult ?? SpokenResultSettings() },
                    connection: { [weak self] id in self?.config.connections.connection(id: id) },
                    warm: { [voiceResidency] in voiceResidency.warm() },
                    release: { [voiceResidency] in voiceResidency.release() },
                    residency: { [weak self] in
                        (self?.settings.stt.eviction ?? .fastest, self?.settings.stt.evictionIdleSeconds.map(Double.init))
                    },
                    inFront: { [weak hub = runtime.hub] id in
                        await hub?.showsInFront(id, glancing: AgentFront.withoutAsking(surfaces)) ?? false
                    },
                    duck: { [weak self] in self?.lowerOtherAudio(for: "replies", $0) },
                    mayShow: { [weak self] in
                        guard let self, self.answerOnPanel else { return true }
                        return self.answers?.isActive != true && self.answers?.showsText != true
                    })
                runtime.hub.onResult = { [weak spoken, weak self, weak hub = runtime.hub] in
                    self?.scriptedReplies?.noteAnswer(origin: $4, answer: $2)
                    spoken?.finished(conversation: $0, handle: $1, answer: $2, requested: $3, origin: $4, cause: $5, agent: hub?.kind(of: $0)?.id)
                }
                runtime.hub.onEnded = { [weak spoken, weak self, weak hub = runtime.hub] in
                    self?.scriptedReplies?.noteEnded(origin: $4, body: $2)
                    spoken?.ended(conversation: $0, handle: $1, body: $2, requested: $3, origin: $4, agent: hub?.kind(of: $0)?.id)
                }
                runtime.hub.onAttention = { [weak spoken] in spoken?.attention(conversation: $0, handle: $1, $2, requested: $3) }
                runtime.hub.onWithdraw = { [weak spoken] in spoken?.withdraw(conversation: $0) }
                runtime.hub.stillWorkingWanted = { [weak spoken] in spoken?.wantsStillWorking ?? false }
                runtime.hub.onStillWorking = { [weak spoken] in spoken?.stillWorking(conversation: $0, handle: $1, while: $2) }
                runtime.hub.onStillWorkingEnded = { [weak spoken] in spoken?.stopStillWorking(conversation: $0) }
                runtime.hub.speaks = { [weak self] in self?.settings.agents.spokenResult.enabled ?? false }
                let bundled = Dictionary(
                    settingsController.agents.connectors.map { ($0.kind.id, $0.connector.bundledVersion) }, uniquingKeysWith: { first, _ in first })
                runtime.hub.bundledVersion = { bundled[$0] ?? nil }
                runtime.hub.onSilence = { [weak spoken] in spoken?.forget(conversation: $0) }
                spoken.onSpeaking = { [weak self] name in self?.showSpeaking(name) }
                spoken.onHeard = { [weak controller = self.controller, weak self] heard in
                    if let origin = heard.origin { self?.scriptedReplies?.noteRead(origin: origin) }
                    controller?.recordSpokenReply(heard)
                }
                spoken.onUnread = { [weak controller = self.controller, weak self] in
                    self?.scriptedReplies?.noteUnread(origin: $1, reason: $0.reason)
                    controller?.recordUnreadReply($0, origin: $1)
                }
                if let replies = scriptedReplies, !listensForInput {
                    spoken.onBusyChange = { [weak replies] in replies?.noteBusy($0) }
                }
                spoken.onPendingChange = { [weak self, weak hub = runtime.hub] in
                    guard let hub else { return }
                    self?.showAgents(hub)
                }
                spoken.attach(usage: usageChannel)
                spoken.voiceRoute = KokoroVoice.usageRoute
                spokenResult = spoken
                controller.spokenUpdates = spoken
                agentRuntime = runtime
                if !observingTools {
                    observingTools = true
                    ToolEnvironment.shared.observe { [weak self] in
                        Task { @MainActor in
                            guard let self, self.agentRuntime != nil else { return }
                            await self.settingsController.agents.maintain()
                        }
                    }
                }
                ToolEnvironment.shared.waitWhile { [weak self] in await MainActor.run { self?.controller?.isBusy ?? false } }
                ToolEnvironment.shared.turnedOn(true, keys: agentIntegrations.folderVariables)
                runtime.settingsOpen = settingsController.isOpen
                settingsController.onOpenChange = { [weak runtime] in runtime?.settingsOpen = $0 }
                controller.agents = runtime.hub
                if let history, runtime.hub.needsDictationSeed {
                    let since = Date().addingTimeInterval(-AgentRecency.dictatedLately)
                    Task { [weak hub = runtime.hub] in
                        let dictations = await Task.detached(priority: .utility) {
                            history.entries(since: since).map { AgentHistoryFacts.dictations(in: $0) }
                        }.value
                        if let dictations { hub?.seedDictations(dictations) }
                    }
                }
                Task { [weak self, weak agents = settingsController.agents] in
                    await agents?.maintain()
                    self?.settingsController.refreshProblems()
                }
            } catch {
                Log.agents.error("agent bridge did not start: \(String(describing: error), privacy: .public)")
            }
        } else {
            ToolEnvironment.shared.turnedOn(false)
            agentRuntime?.stop()
            agentRuntime = nil
            settingsController.agents.setups.onChange = nil
            settingsController.onOpenChange = nil
            spokenResult?.stop()
            spokenResult = nil
            voiceResidency.release()
            controller.agents = nil
            settingsController.agents.onRename = nil
            settingsController.agents.onReloadNames = nil
            settingsController.agents.renameCheck = nil
            settingsController.agents.nativeRoster = nil
            settingsController.agents.defaultName = nil
            settingsController.agents.onUseDefaultName = nil
            settingsController.agents.onRetire = nil
            settingsController.agents.onDisconnect = nil
            settingsController.agents.onReconnect = nil
            settingsController.agents.onRetrySavingExclusions = nil
            settingsController.agents.onShow = nil
            settingsController.agents.onCancelReadAloud = nil
            settingsController.agents.onCheckAgain = nil
            settingsController.agents.roster = nil
            settingsController.agents.show([])
        }
    }

    private func showAgents(_ hub: AgentHub) {
        let hadError = settingsController.agents.hasError
        settingsController.agents.changed(AgentsSettingsModel.Status(
            namesProblem: hub.namesProblem, namesNotSaved: hub.namesNotSaved, discoveryProblems: hub.discoveryProblems,
            discoveredSetups: hub.discoveredSetupsByAgent, exclusionsNotSaved: hub.exclusionsNotSaved))
        if hadError != settingsController.agents.hasError { settingsController.refreshProblems() }
    }

    private func setUpAnswers() {
        let answers = SpokenAnswerOutput(
            speech: spokenVoice.makeSpeech(reportsOutcome: false, sentenceAtATime: true),
            voice: { [weak self] in self?.settings.agents.spokenResult.voice },
            textOnly: { [weak self] in self?.settings.agents.spokenResult.textOnly ?? false },
            warm: { [weak self] in
                guard let self, self.spokenVoice.isReady else { return }
                self.voiceResidency.warm()
            },
            release: { [weak self] in self?.voiceIdle() },
            duck: { [weak self] in self?.lowerOtherAudio(for: "answer", $0) })
        answers.onShow = { [weak self] name, text, spoken in
            guard let self else { return }
            self.answerOnPanel = true
            self.spokenResult?.yieldPanel()
            self.shownText = text
            self.positionPicker.cancel()
            self.speakingHUD.appearance = self.settings.hud.appearance
            if spoken {
                self.speakingHUD.show(name: name, summary: text, answer: true, preparing: true)
            } else {
                self.speakingHUD.showText(name: name, text: text)
            }
        }
        answers.onSpeaking = { [weak self] in self?.speakingHUD.speaking() }
        answers.onEnded = { [weak self] in
            guard let self, self.answerOnPanel else { return }
            self.speakingHUD.finished()
        }
        answers.onClosed = { [weak self] in
            guard let self, self.answerOnPanel else { return }
            self.answerOnPanel = false
            self.speakingHUD.hide()
            self.spokenResult?.panelFreed()
        }
        answers.onFirstAudio = { [weak self] milliseconds in
            Log.insertion.notice("answer: first audio \(Int(milliseconds.rounded()), privacy: .public)ms after release")
            self?.controller.noteAnswerFirstAudio(milliseconds: milliseconds)
        }
        speakingHUD.onStop = { [weak self] in
            guard let self else { return }
            if self.answerOnPanel { self.answers?.stop() } else { self.spokenResult?.stop() }
        }
        speakingHUD.onClose = { [weak self] in
            guard let self else { return }
            if self.answerOnPanel { self.answers?.close() } else { self.spokenResult?.dismissed() }
        }
        speakingHUD.onCopy = { [weak self] in
            guard let self, self.speakingHUD.offersCopy else { return false }
            return TextInserter.copyToClipboard(self.shownText)
        }
        self.answers = answers
        controller.answers = answers
    }

    private func lowerOtherAudio(for speaker: String, _ lower: Bool) {
        let wasLowered = !speechLowering.isEmpty
        if lower { speechLowering.insert(speaker) } else { speechLowering.remove(speaker) }
        guard wasLowered != !speechLowering.isEmpty else { return }
        controller.lowerOtherAudioForSpeech(!speechLowering.isEmpty)
    }

    private func setUpSpokenDiagnostics(_ pane: HistoryPaneModel) {
        SystemConditions.start()
        let diagnostics = spokenDiagnostics
        diagnostics.listen = { [weak self] wav in await self?.controller.listenToSpokenReply(wav: wav) ?? .unavailable }
        diagnostics.currentVoice = { [weak self] in self?.settingsController.agents.chosenVoice ?? SpokenVoices.recommended }
        diagnostics.onChange = { [weak pane] in pane?.diagnosticsChanged() }
        pane.diagnostics = diagnostics
        diagnostics.voiceReady = { [weak self] in self?.spokenVoice.isReady ?? false }
        controller.keepLastReply = { [weak self, weak diagnostics] in
            guard let self, let diagnostics, let heard = self.controller.lastHeardReply else { return .nothingHeard }
            guard let id = heard.entry else { return .notSaved(heard.conversation) }
            guard let entry = self.history?.entries(limit: 1, where: { $0.id == id }).first else { return .nothingHeard }
            return diagnostics.keep(entry, asked: .spoken)
        }
    }

    private func voiceIdle() {
        if let spoken = spokenResult {
            spoken.voiceUsedElsewhere()
        } else if settings.stt.eviction != .fastest {
            voiceResidency.release()
        }
    }

    private func showSpeaking(_ speaking: SpokenResultOutput.Speaking?) {
        if answerOnPanel {
            guard speaking != nil, answers?.isActive != true, answers?.showsText != true else { return }
            answerOnPanel = false
        }
        guard let speaking else { return speakingHUD.hide() }
        positionPicker.cancel()
        speakingHUD.appearance = settings.hud.appearance
        let hub = speaking.conversation == nil ? nil : agentRuntime?.hub
        if speaking.textOnly {
            shownText = speaking.text
            speakingHUD.showText(name: speaking.name, text: speaking.text, awaitingSource: hub != nil)
        } else {
            speakingHUD.show(name: speaking.name, summary: speaking.text, awaitingSource: hub != nil)
        }
        if let hub, let id = speaking.conversation { offerConversation(id, named: speaking.name, in: hub) }
    }

    private func offerConversation(_ id: String, named name: String, in hub: AgentHub) {
        let shown = speakingHUD.shown
        Task { @MainActor [weak self, weak hub] in
            guard let hub, await hub.opensConversation(id), let self else { return }
            self.speakingHUD.offer(SpeakingSource(title: name), for: shown) { [weak hub] stillWanted in
                guard let hub else { return .reported(.init(SpeakingSources.gone)) }
                let result = await hub.open(id, stillWanted: stillWanted)
                return SpeakingSources.conversation(result, listed: hub.directory.conversations.contains { $0.id == id })
            }
        }
    }

    private func toggleSpokenUpdates() {
        var updated = settings
        updated.agents.spokenResult.enabled.toggle()
        applySettings(updated)
    }

    private func ensureSystemModes() {
        ModeStore.ensureSystemModes(
            in: KeyScribePaths.modesDir, voiceCommands: settings.features.isEnabled(.voiceCommands),
            agents: settings.features.isEnabled(.agents))
    }

    // Apply the runtime consequences of a settings change WITHOUT writing to disk. `applySettings` persists
    // then calls this; `reloadConfig` calls it after re-reading an external edit off disk (no write,
    // so an externally-changed field isn't round-tripped and clobbered).
    private func applySettingsEffects(_ updated: Settings) {
        let previousHistory = settings.history
        let voiceCommandsChanged = updated.features.isEnabled(.voiceCommands) != settings.features.isEnabled(.voiceCommands)
        let agentsChanged = updated.features.isEnabled(.agents) != settings.features.isEnabled(.agents)
        let previousAudio = settings.audio
        let previousUpdates = settings.updates
        let hostsChanged = updated.agents.hosts != settings.agents.hosts
        // Compared against the provider, not the old setting: launch already activated a replacement for a
        // retired saved id, and persisting it must not evict the engine that preload is warming.
        if updated.stt.engine != provider.active.id {
            let previous = provider.active
            if (try? provider.setActive(updated.stt.engine)) != nil {
                controller.evictSwitchedAwayEngine(previous)
                // Selecting an engine is intent to use it, so start loading and warming it now if installed.
                controller.preloadActiveEngineIfNeeded()
            }
        }
        settings = updated
        spokenResult?.settingsChanged()
        answers?.settingsChanged()
        if !updated.agents.spokenResult.enabled { agentRuntime?.hub.speechTurnedOff() }
        if hostsChanged, let hub = agentRuntime?.hub { Task { await hub.rescan(wantingHosts: true) } }
        if updated.history != previousHistory { excludeHistoryFromBackups(updated.history) }
        // Sweep on change too, so a lowered budget reclaims now rather than after the next dictation.
        if updated.audio != previousAudio {
            CaptureArchive.publish(updated.audio)
            CaptureArchive.applyRetention()
        }
        if voiceCommandsChanged || agentsChanged {
            ensureSystemModes()
            selfWriteGate.adopt(ConfigTreeSnapshot.capture(supportDir: KeyScribePaths.supportDir))
            config.voiceCommandsEnabled = updated.features.isEnabled(.voiceCommands)
            config.agentsEnabled = updated.features.isEnabled(.agents)
        }
        config.findsInAppsEnabled = updated.features.isEnabled(.findInApps)
        config.answersEnabled = updated.features.isEnabled(.askAboutSelection)
        if !config.answersEnabled { answers?.close() }
        controller.updateSettings(updated)
        applyAgents()
        hud.appearance = updated.hud.appearance
        rebuildHotkeyMonitor()
        applyLoginItem(updated.loadOnLogin)
        updater?.setReceivesBetaUpdates(updated.updates.beta)
        if previousUpdates.beta, !updated.updates.beta { menu.setUpdateAvailable(false) }
        if let cloudModels = speechModels.cloudModels {
            let wasAvailable = cloudModels.isAvailable
            cloudModels.sync(updated)
            if cloudModels.isAvailable && !wasAvailable { cloudModels.aiServices.reload() }
        }
        settingsController.update(settings: updated)
    }

    private func excludeHistoryFromBackups(_ setting: Settings.History) {
        guard let history, setting.enabled || FileManager.default.fileExists(atPath: history.dir.path) else { return }
        BackupExclusion.ensureExcluded(history.dir)
    }

    // Rebuilding the hotkey monitor replaces its bindings and clears gesture state; doing that while a
    // key is held/latched would drop the pending release edge, so defer to the next idle moment
    // (DictationController.onBecameIdle drains `pendingHotkeyRebuild`).
    private func rebuildHotkeyMonitor() {
        if controller.isBusy { pendingHotkeyRebuild = true }
        else { buildHotkeyMonitor() }
    }

    // Keep the stored friendly name for the preferred input device fresh: if it is connected now and its
    // name has drifted (renamed device, or a name we never captured), update and persist. A disconnected
    // preferred device keeps its last-seen name so the picker still reads as itself.
    private func refreshPreferredDeviceName() {
        guard let uid = settings.audio.inputDeviceUID,
              let device = AudioInputDevices.available().first(where: { $0.uid == uid }),
              settings.audio.inputDeviceName != device.name else { return }
        // Mutate the one field, never rebuild the table: a fresh `.init` would silently reset every other
        // [audio] key (keep_captures and its budget) to defaults and persist that over the user's file.
        settings.audio.inputDeviceName = device.name
        persistSettings(settings)
        settingsController.update(settings: settings)
    }

    private func applyLoginItem(_ enabled: Bool) {
        guard KeyScribePaths.managesLoginItem() else { return }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
        } catch {}
    }

    private func presentFirstRun(permissionsOnly: Bool = false, resumeOnboarding: Bool = false) {
        firstRun = FirstRunController(
            activeEngineId: provider.active.id, installedEngineIds: ModelInstallStore.installedIds(),
            download: { [weak self] id, progress in
                guard let engine = self?.provider.engine(id) else { throw EngineUnavailable.notWired(id) }
                try await engine.load(progress: progress)
                do {
                    try self?.speechModels?.noteInstalled(id)
                } catch {
                    throw FirstRunDownloadError.installStateNotSaved
                }
            },
            selectEngine: { [weak self] id in self?.setEngine(id) },
            onReadyToDictate: { [weak self] in
                self?.startListening()
                self?.controller.prewarmCapture()
            },
            permissionsOnly: permissionsOnly,
            resumeOnboarding: resumeOnboarding,
            repository: configRepository,
            // The full onboarding wizard resumes itself after the permission relaunch; the
            // permissions-only repair flow (reached from Settings) stays a permissions-only relaunch.
            onRelaunch: { [weak self] in self?.relaunchForPermissionSetup(resumeOnboarding: !permissionsOnly) },
            tapActive: { [weak self] in self?.hotkey?.isTapActive ?? false },
            offersCloudSpeechLater: speechModels?.cloudModels?.isAvailable == true
        ) { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(true, forKey: firstRunKey)
            self.controller.onDictationCompleted = nil
            self.firstRun = nil
            self.startListening()
            self.controller.prewarmCapture()
        }
        controller.onDictationCompleted = { [weak self] completion in
            self?.firstRun?.noteDictation(completion)
        }
        // Suspend the global hotkey monitor while the trial's ShortcutWell captures, mirroring the Settings
        // wiring — otherwise holding a modifier to record it starts a dictation mid-capture.
        firstRun?.recordingState.onChange = { [weak self] recording in
            self?.hotkey?.isSuspended = recording
        }
        firstRun?.present()
    }

    private func correctionDestinations() -> [CorrectionDestination] {
        CorrectionDestination.list(for: config.modes, shared: config.shared)
    }

    // Relaunch into guided setup so the new process reads the just-granted Accessibility verdict fresh
    // (it is cached at launch). First reset any denied ListenEvent record: a pre-fix build calling
    // tapCreate before the grant could leave one that permanently suppresses the modifier tap even after
    // Accessibility is granted; clearing heals those installs (no-op on a clean machine). User-initiated,
    // so it cannot loop.
    private func relaunchForPermissionSetup(resumeOnboarding: Bool = false) {
        ResetTool.resetInputMonitoring()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = [resumeOnboarding ? "--resume-onboarding" : "--setup-permissions"]
        relaunch(
            configuration,
            guidance: "Quit \(Branding.appName) from the menu bar and open it again to apply the new permission.")
    }

    // Erase all on-disk data + BYOK Keychain keys, then relaunch into a clean first run. The fresh
    // instance is spawned before this one terminates so the menu-bar app does not just vanish; with the
    // onboarding flag cleared (and TCC grants intact) it lands on the first-run wizard.
    private func eraseAllDataAndRelaunch() {
        Task { @MainActor in
            await RequestAdaptationCache.shared.reset()
            await WireAPIOverrideCache.shared.reset()
            ResetTool(supportDir: KeyScribePaths.supportDir, defaults: .standard).run(.eraseAll)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            relaunch(
                configuration,
                guidance: "Your \(Branding.appName) data was erased. Quit \(Branding.appName) from the menu bar and open it again to finish the reset.")
        }
    }

    // Terminate only once the replacement instance is actually running: a discarded launch error made every
    // failure (a translocated or moved bundle, a rejected launch) look like the app silently vanishing.
    private func relaunch(_ configuration: NSWorkspace.OpenConfiguration, guidance: String) {
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { [weak self] app, error in
            Task { @MainActor [weak self] in
                if app != nil { AppQuit.shared.quit(nil); return }
                self?.reportRelaunchFailure(error, guidance: guidance)
            }
        }
    }

    private func reportRelaunchFailure(_ error: Error?, guidance: String) {
        let reason = error?.localizedDescription ?? "the new instance did not start"
        Log.config.error("relaunch failed: \(reason, privacy: .public)")
        if let firstRun {
            firstRun.noteRelaunchFailed()
        } else {
            AppActivationPolicy.pushRegular()
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "\(Branding.appName) could not relaunch itself"
            alert.informativeText = "\(guidance)\n\n\(reason)"
            alert.addButton(withTitle: "OK")
            alert.runModal()
            AppActivationPolicy.popRegular()
        }
    }

    private func refreshStatus() {
        menu.setHasResult(controller.hasResult)
        settingsController?.refreshProblems()
        settingsController?.refreshConfigIssues(configProblems)

        if let summary = ConfigFileIssue.menuSummary(configErrors) {
            menu.setStatus(summary, opening: .advanced)
        } else if Permissions.microphoneStatus() != .granted {
            menu.setStatus("Microphone access needed…", opening: .permissions)
        } else if Permissions.accessibilityStatus() != .granted {
            menu.setStatus("Accessibility access needed…", opening: .permissions)
        } else if !(hotkey?.isTapActive ?? true) {
            menu.setStatus("Relaunch to finish setup…", opening: .permissions)
        } else if speechModels.cloudModels?.current == nil, controller.preparingEngineId == provider.active.id {
            menu.setStatus("Getting \(speechModels.activeName) ready…")
        } else {
            // The mode portion names the one-shot override if one is pending, otherwise Automatic's default.
            let enabledModes = config.modes.filter(\.enabled)
            let automatic = enabledModes.first { $0.id == Mode.directId } ?? enabledModes.first
            let nextMode = controller.nextModeOverrideName ?? automatic?.name
            let model = speechModels.cloudModels?.statusModelName ?? speechModels.activeName
            menu.setStatus(nextMode.map { "\($0) · \(model)" } ?? model)
        }
    }

    // The modes/speech-model submenus are only visible while the menu is open, so they are rebuilt on
    // menuWillOpen rather than on every refreshStatus — the latter fires after each dictation, which
    // otherwise reallocated every submenu item while the menu was closed.
    private func rebuildMenuItems() {
        let modes = config.modes.filter { $0.enabled && !$0.runsVoiceCommands }
        let automatic = modes.first { $0.id == Mode.directId } ?? modes.first
        var inertReasons: [String: String] = [:]
        for mode in modes where connectionUnavailable(for: mode) {
            inertReasons[mode.id] = "needs an AI service"
        }
        menu.setModes(
            modes, automaticName: automatic?.name, overrideName: controller.nextModeOverrideID,
            inertReasons: inertReasons)
        menu.setSpeechModels(speechModels.rows, cloud: speechModels.cloudModels)
        let spoken = settings.agents.spokenResult
        menu.setSpokenUpdates(available: agentRuntime != nil, on: spoken.enabled)
    }

    // settings.toml decode failures (owned by AppDelegate) plus any malformed vocabulary/connection/mode
    // file surfaced by the config cache — they light the Advanced pane's malformed-config problem and
    // the menu status line so a broken config file is never silently swallowed.
    private var configProblems: [ConfigFileIssue] { configErrors + config.fileWarnings }

    private var configErrors: [ConfigFileIssue] {
        [settingsIssue].compactMap { $0 } + config.fileFailures
    }

    private func currentProblems() -> [SettingsProblem] {
        let modes = config.modes.filter(\.enabled)
        let failedConnectionIds = settingsController?.failedConnectionIds ?? []
        return SettingsProblem.detect(
            hasConfigError: !configErrors.isEmpty,
            microphoneGranted: Permissions.microphoneStatus() == .granted,
            accessibilityGranted: Permissions.accessibilityStatus() == .granted,
            accessibilityTapActive: hotkey?.isTapActive ?? true,
            activeEngineUsable: speechModels?.activeEngineUsable ?? true,
            modelSelfTestFailed: speechModels?.hasFailedModel ?? false,
            aiConnectionTestFailed: failedConnectionIds.isEmpty == false,
            aiConnectionMisconfigured: config.connections.connections.contains { connection in
                connection.configIssue(permits: AIServiceCatalog.permits,
                                       hasSpeechModel: settings.stt.cloudModels.contains { $0.connection == connection.id }) != nil
            },
            modeNeedsAIService: modes.contains { connectionUnavailable(for: $0) },
            modeUsesFailedConnection: modes.contains { usesFailedConnection($0, failed: failedConnectionIds) },
            // Every enabled mode, NOT the currently-claimable set: this badge describes the CONFIG, so it
            // must not blink on and off as the user switches apps.
            hotkeyConflict: Self.hotkeyConflictDetected(
                shadowed: shadowedHotkeyIds(in: config.modes.filter(\.enabled))),
            modeTriggerUnreachable: TriggerKeyConflicts.hasUnreachableTrigger(in: config.modes) || config.voiceCommandsShutOut,
            agentConnectionFailed: settings.features.isEnabled(.agents) && (settingsController?.agents.hasError ?? false))
    }

    private func connectionUnavailable(for mode: Mode) -> Bool {
        mode.lacksConnection(in: config.connections)
    }

    // The mode is wired to an AI connection whose last Test Connection failed — the mode itself won't
    // rewrite, so the Modes pane is flagged in addition to AI Services.
    private func usesFailedConnection(_ mode: Mode, failed: Set<String>) -> Bool {
        guard let rewrite = mode.aiRewrite else { return false }
        return failed.contains(rewrite.connection)
    }
}
