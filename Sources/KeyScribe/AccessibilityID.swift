import Foundation

enum AccessibilityID {
    enum Settings {
        static let paneNotice = "settings.paneNotice"
        static let paneNoticeReveal = "settings.paneNotice.reveal"
        static let helpDone = "settings.help.done"
        enum Sidebar {
            static let general = "settings.sidebar.general"
            static let speechModels = "settings.sidebar.speechModels"
            static let vocabulary = "settings.sidebar.vocabulary"
            static let aiServices = "settings.sidebar.aiServices"
            static let modes = "settings.sidebar.modes"
            static let history = "settings.sidebar.history"
            static let permissions = "settings.sidebar.permissions"
            static let advanced = "settings.sidebar.advanced"

            static func id(for destination: SettingsDestination) -> String {
                switch destination {
                case .general: return general
                case .speechModels: return speechModels
                case .vocabulary: return vocabulary
                case .aiServices: return aiServices
                case .modes: return modes
                case .history: return history
                case .permissions: return permissions
                case .advanced: return advanced
                }
            }
        }

        enum General {
            static let sounds = "settings.general.sounds"
            static let soundVolume = "settings.general.soundVolume"
            static let keepDisplayAwake = "settings.general.keepDisplayAwake"
            static let otherAudio = "settings.general.otherAudio"
            static let currentOutputAudio = "settings.general.currentOutputAudio"
            static let hudAppearance = "settings.general.hudAppearance"
            static let inputDevice = "settings.general.inputDevice"
            static let loadOnLogin = "settings.general.loadOnLogin"
            static let addVocabularyShortcut = "settings.general.addVocabularyShortcut"
            static let pasteLastShortcut = "settings.general.pasteLastShortcut"
            static let historyEnabled = "settings.general.historyEnabled"
            static let retentionDays = "settings.general.retentionDays"
            static let editPlainDictation = "settings.general.editPlainDictation"
        }

        enum Speech {
            static let list = "settings.speech.list"
            static func catalogLabel(_ engineID: String) -> String { "settings.speech.row.\(engineID).catalogLabel" }
            static let eviction = "settings.speech.eviction"
            static let advancedModelBehavior = "settings.speech.advancedModelBehavior"
            static let deleteConfirmConfirm = "settings.speech.deleteConfirm.confirm"
            static let deleteConfirmCancel = "settings.speech.deleteConfirm.cancel"
            static func row(_ engineID: String) -> String { "settings.speech.row.\(engineID)" }
            static func modelStatus(_ engineID: String) -> String { "settings.speech.row.\(engineID).modelStatus" }
            static func advanced(_ engineID: String) -> String { "settings.speech.row.\(engineID).advanced" }
            static func primaryAction(_ engineID: String) -> String { "settings.speech.row.\(engineID).primaryAction" }
            static func test(_ engineID: String) -> String { "settings.speech.row.\(engineID).test" }
            static func testAgain(_ engineID: String) -> String { "settings.speech.row.\(engineID).testAgain" }
            static func reinstall(_ engineID: String) -> String { "settings.speech.row.\(engineID).reinstall" }
            static func delete(_ engineID: String) -> String { "settings.speech.row.\(engineID).delete" }
            static func recognitionBias(_ engineID: String) -> String { "settings.speech.row.\(engineID).recognitionBias" }
            static func deleteBlocked(_ engineID: String) -> String { "settings.speech.row.\(engineID).deleteBlocked" }

            enum Cloud {
                static let card = "settings.speech.cloud.card"
                static let cardCurrent = "settings.speech.cloud.card.current"
                static let cardBackup = "settings.speech.cloud.card.backup"
                static let useOnThisMac = "settings.speech.cloud.card.useOnThisMac"
                static let empty = "settings.speech.cloud.empty"
                static let add = "settings.speech.cloud.add"
                static let chooserList = "settings.speech.cloud.chooser.list"
                static let chooserCancel = "settings.speech.cloud.chooser.cancel"
                static let signInChoice = "settings.speech.cloud.preview.signIn"
                static let deleteConfirmConfirm = "settings.speech.cloud.deleteConfirm.confirm"
                static let deleteConfirmCancel = "settings.speech.cloud.deleteConfirm.cancel"
                static func row(_ connectionID: String) -> String { "settings.speech.cloud.row.\(connectionID)" }
                static func addPreset(_ presetID: String) -> String { "settings.speech.cloud.preview.add.\(presetID)" }
                static func addExisting(_ connectionID: String) -> String { "settings.speech.cloud.preview.addExisting.\(connectionID)" }

                enum Editor {
                    static let model = "settings.speech.cloud.editor.model"
                    static let use = "settings.speech.cloud.editor.use"
                    static let useOnThisMac = "settings.speech.cloud.editor.useOnThisMac"
                    static let backup = "settings.speech.cloud.editor.backup"
                    static let pricing = "settings.speech.cloud.editor.pricing"
                    static let delete = "settings.speech.cloud.editor.delete"
                }
            }
        }

        enum Vocabulary {
            static let scopeList = "settings.vocabulary.scopeList"
            static let global = "settings.vocabulary.scope.global"
            static func mode(_ modeID: String) -> String { "settings.vocabulary.scope.mode.\(modeID)" }
            static func shared(_ id: String) -> String { "settings.vocabulary.scope.shared.\(id)" }
            static let addShared = "settings.vocabulary.shared.add"
            static let sharedName = "settings.vocabulary.shared.name"
            static let sharedUsedBy = "settings.vocabulary.shared.usedBy"
            static let sharedChooseModes = "settings.vocabulary.shared.chooseModes"
            static func sharedModeChoice(_ modeID: String) -> String { "settings.vocabulary.shared.modeChoice.\(modeID)" }
            static let sharedModesApply = "settings.vocabulary.shared.modesApply"
            static let modeEditMode = "settings.vocabulary.mode.editMode"
            static let sharedDelete = "settings.vocabulary.shared.delete"
            static let modeUses = "settings.vocabulary.mode.uses"
            static let modeChooseShared = "settings.vocabulary.mode.chooseShared"
            static func modeEditShared(_ id: String) -> String { "settings.vocabulary.mode.editShared.\(id)" }
            static func modeSharedChoice(_ id: String) -> String { "settings.vocabulary.mode.sharedChoice.\(id)" }
            static let modeSharedApply = "settings.vocabulary.mode.sharedApply"
            static let modeIncluded = "settings.vocabulary.mode.included"
            static let moveSharedChoice = "settings.vocabulary.moveShared.choice"
            static let replacementEditorMoveToShared = "settings.vocabulary.replacementEditor.moveToShared"
            static func includedSource(_ id: String) -> String { "settings.vocabulary.included.source.\(id)" }
            static func showOverride(_ modeId: String) -> String { "settings.vocabulary.showOverride.\(modeId)" }
            static let moveSharedName = "settings.vocabulary.moveShared.name"
            static let moveSharedApply = "settings.vocabulary.moveShared.apply"
            static let composerTerm = "settings.vocabulary.composer.term"
            static let composerUseInstead = "settings.vocabulary.composer.useInstead"
            static let composerUseInsteadExpand = "settings.vocabulary.composer.useInstead.expand"
            static let composerUseInsteadEditor = "settings.vocabulary.composer.useInstead.editor"
            static let composerUseInsteadEditorDone = "settings.vocabulary.composer.useInstead.editorDone"
            static let composerAddPlural = "settings.vocabulary.composer.addPlural"
            static let composerRegexToggle = "settings.vocabulary.composer.regexToggle"
            static let composerAdvanced = "settings.vocabulary.composer.advanced"
            static let composerAdd = "settings.vocabulary.composer.add"
            static let composerStatus = "settings.vocabulary.composer.status"
            static let recognitionHelp = "settings.vocabulary.recognitionHelp"
            static let dictionaryList = "settings.vocabulary.dictionary.list"
            static func dictionaryRemove(_ word: String) -> String { "settings.vocabulary.dictionary.remove.\(word)" }
            static let dictionaryDeleteConfirmConfirm = "settings.vocabulary.dictionary.deleteConfirm.confirm"
            static let dictionaryDeleteConfirmCancel = "settings.vocabulary.dictionary.deleteConfirm.cancel"
            static let replacementsList = "settings.vocabulary.replacements.list"
            static let replacementEditorHeard = "settings.vocabulary.replacements.editor.heard"
            static let replacementEditorUseInstead = "settings.vocabulary.replacements.editor.useInstead"
            static let replacementEditorRegex = "settings.vocabulary.replacements.editor.regex"
            static let replacementEditorAdvanced = "settings.vocabulary.replacements.editor.advanced"
            static let replacementEditorStatus = "settings.vocabulary.replacements.editor.status"
            static let replacementEditorUpdate = "settings.vocabulary.replacements.editor.update"
            static let replacementEditorCancel = "settings.vocabulary.replacements.editor.cancel"
            static let replacementEditorExpand = "settings.vocabulary.replacements.editor.expand"
            static let replacementEditorLarge = "settings.vocabulary.replacements.editor.large"
            static let replacementEditorLargeDone = "settings.vocabulary.replacements.editor.largeDone"
            static func replacementEdit(_ index: Int) -> String { "settings.vocabulary.replacements.edit.\(index)" }
            static func replacementRemove(_ index: Int) -> String { "settings.vocabulary.replacements.remove.\(index)" }
            static let replacementDeleteConfirmConfirm = "settings.vocabulary.replacements.deleteConfirm.confirm"
            static let replacementDeleteConfirmCancel = "settings.vocabulary.replacements.deleteConfirm.cancel"
            static func findReplacementsForWord(_ word: String) -> String { "settings.vocabulary.dictionary.findReplacements.\(word)" }
            static let replacementsAdded = "settings.vocabulary.replacements.added"
            static let checkRules = "settings.vocabulary.replacements.checkRules"
            static let checkRulesResults = "settings.vocabulary.replacements.checkRules.results"
            static let checkRulesEdit = "settings.vocabulary.replacements.checkRules.edit"
            static let composerRule = RulePreviewIDs(owner: "settings.vocabulary.composer")
            static let replacementEditorRule = RulePreviewIDs(owner: "settings.vocabulary.replacements.editor")
        }

        struct RulePreviewIDs {
            let scope: String
            let sample: String
            let history: String
            let wholeWords: String
            let usePattern: String
            let showAll: String
            let matchAlone: String

            init(owner: String) {
                scope = "\(owner).scope"
                sample = "\(owner).sample"
                history = "\(owner).history"
                wholeWords = "\(owner).wholeWords"
                usePattern = "\(owner).usePattern"
                showAll = "\(owner).showAll"
                matchAlone = "\(owner).matchAlone"
            }

            var all: [String] { [scope, sample, history, wholeWords, usePattern, showAll, matchAlone] }
        }

        enum HistoryReplacements {
            static let sheet = "settings.historyReplacements.sheet"
            static let useInstead = "settings.historyReplacements.useInstead"
            static let addPhrase = "settings.historyReplacements.addPhrase"
            static let refresh = "settings.historyReplacements.refresh"
            static let retryLoad = "settings.historyReplacements.retryLoad"
            static let notice = "settings.historyReplacements.notice"
            static let refreshSearch = "settings.historyReplacements.refreshSearch"
            static let combinedPreview = "settings.historyReplacements.combinedPreview"
            static func heard(_ key: String) -> String { "settings.historyReplacements.heard.\(key)" }
            static func editPhrase(_ key: String) -> String { "settings.historyReplacements.edit.\(key)" }
            static func examples(_ key: String) -> String { "settings.historyReplacements.examples.\(key)" }
            static let scopeDisclosure = "settings.historyReplacements.scope"
            static let period = "settings.historyReplacements.scope.period"
            static let speechModel = "settings.historyReplacements.scope.speechModel"
            static let issue = "settings.historyReplacements.issue"
            static let cancel = "settings.historyReplacements.cancel"
            static let add = "settings.historyReplacements.add"
            static func phrase(_ key: String) -> String { "settings.historyReplacements.phrase.\(key)" }
        }

        enum AI {
            static let list = "settings.ai.list"
            static let add = "settings.ai.list.add"
            static let chooserCancel = "settings.ai.chooser.cancel"
            static func row(_ connectionID: String) -> String { "settings.ai.list.row.\(connectionID)" }
            static func starterRow(_ presetID: String) -> String { "settings.ai.list.starter.\(presetID)" }
            static let deleteConfirmConfirm = "settings.ai.deleteConfirm.confirm"
            static let deleteConfirmCancel = "settings.ai.deleteConfirm.cancel"
            static let connectOfferConnect = "settings.ai.connectOffer.connect"
            static let connectOfferDismiss = "settings.ai.connectOffer.notNow"

            enum Editor {
                static let name = "settings.ai.editor.name"
                static let provider = "settings.ai.editor.provider"
                static let baseURL = "settings.ai.editor.baseURL"
                static let auth = "settings.ai.editor.auth"
                static let apiKey = "settings.ai.editor.apiKey"
                static let saveKey = "settings.ai.editor.saveKey"
                static let replaceKey = "settings.ai.editor.replaceKey"
                static let tokenCommand = "settings.ai.editor.tokenCommand"
                static let model = "settings.ai.editor.model"
                static let speechModel = "settings.ai.editor.speechModel"
                static let fetchModels = "settings.ai.editor.fetchModels"
                static let foundModel = "settings.ai.editor.foundModel"
                static let getKeyLink = "settings.ai.editor.getKeyLink"
                static let connectionOptions = "settings.ai.editor.connectionOptions"
                static let rewriteSettings = "settings.ai.editor.rewriteSettings"
                static let reasoning = "settings.ai.editor.reasoning"
                static let outputRoom = "settings.ai.editor.outputRoom"
                static let reasoningSummary = "settings.ai.editor.reasoningSummary"
                static let testConnection = "settings.ai.editor.testConnection"
                static let delete = "settings.ai.editor.delete"
            }

            enum Preview {
                static func add(_ presetID: String) -> String { "settings.ai.preview.add.\(presetID)" }
            }
        }

        enum Permissions {
            static func row(_ permID: String) -> String { "settings.permissions.row.\(permID)" }
            static func allow(_ permID: String) -> String { "settings.permissions.row.\(permID).allow" }
            static func openSettings(_ permID: String) -> String { "settings.permissions.row.\(permID).openSettings" }
            static func relaunch(_ permID: String) -> String { "settings.permissions.row.\(permID).relaunch" }
        }

        enum Advanced {
            static let revealConfig = "settings.advanced.revealConfig"
            static let reloadConfig = "settings.advanced.reloadConfig"
            static func configIssue(_ path: String) -> String { "settings.advanced.configIssue.\(path)" }
            static let resetHUDPosition = "settings.advanced.resetHUDPosition"
            static let copyDiagnostics = "settings.advanced.copyDiagnostics"
            static let betaUpdates = "settings.advanced.betaUpdates"
            static let eraseAllData = "settings.advanced.eraseAllData"
            static let eraseConfirmConfirm = "settings.advanced.eraseConfirm.confirm"
            static let eraseConfirmCancel = "settings.advanced.eraseConfirm.cancel"
            static func feature(_ featureID: String) -> String { "settings.advanced.feature.\(featureID)" }
        }
    }

    enum Mode {
        enum List {
            static let list = "mode.list"
            static let add = "mode.list.add"
            static let addBlank = "mode.list.add.blank"
            static let chooserCancel = "mode.chooser.cancel"
            static let deleteConfirmConfirm = "mode.list.deleteConfirm.confirm"
            static let deleteConfirmCancel = "mode.list.deleteConfirm.cancel"
            static let moveShortcutConfirm = "mode.list.moveShortcut.confirm"
            static let moveShortcutCancel = "mode.list.moveShortcut.cancel"
            static let moveShortcutUndo = "mode.list.moveShortcut.undo"
            static let cloudSpeech = "mode.list.cloudSpeech"
            static let cloudSpeechOpen = "mode.list.cloudSpeech.open"
            static func row(_ modeID: String) -> String { "mode.list.row.\(modeID)" }
            static func starterRow(_ seedID: String) -> String { "mode.list.starter.\(seedID)" }
        }

        enum Preview {
            static func add(_ seedID: String) -> String { "mode.preview.add.\(seedID)" }
        }

        enum VoiceCommands {
            static let appNotice = "mode.voiceCommands.appNotice"
            static let appNoticeConfirm = "mode.voiceCommands.appNotice.confirm"
            static let appNoticeCancel = "mode.voiceCommands.appNotice.cancel"
            static let moveShortcut = "mode.voiceCommands.moveShortcut"
            static let placeNotice = "mode.voiceCommands.place.notice"
            static let scriptNotice = "mode.voiceCommands.scriptNotice"
            static let actionPermissions = "mode.voiceCommands.actionPermissions"
            static let addCommand = "mode.voiceCommands.addCommand"
            static let addTabSearch = "mode.voiceCommands.addTabSearch"
            static let addCurrentApp = "mode.voiceCommands.addCurrentApp"
            static let addCurrentTab = "mode.voiceCommands.addCurrentTab"
            static let addApp = "mode.voiceCommands.addApp"
            static let addLink = "mode.voiceCommands.addLink"
            static let tryIt = "mode.voiceCommands.tryIt"
            static let previewDetails = "mode.voiceCommands.previewDetails"
            static let previewResultDetails = "mode.voiceCommands.previewResultDetails"
            static let excludeFromHistory = "mode.voiceCommands.excludeFromHistory"
            static let whatCanISay = "mode.voiceCommands.whatCanISay"
            static let findInApps = "mode.voiceCommands.findInApps"
            static let editVocabulary = "mode.voiceCommands.editVocabulary"
            static let placeName = "mode.voiceCommands.place.name"
            static let placeSay = "mode.voiceCommands.place.say"
            static let placeOtherNames = "mode.voiceCommands.place.otherNames"
            static let placeApp = "mode.voiceCommands.place.app"
            static func placeAppChoice(_ bundleId: String) -> String { "mode.voiceCommands.place.app.\(bundleId)" }
            static let placeChooseFromApplications = "mode.voiceCommands.place.chooseFromApplications"
            static let placeEnterBundleID = "mode.voiceCommands.place.enterBundleId"
            static let placeBundleID = "mode.voiceCommands.place.bundleId"
            static let placeExample = "mode.voiceCommands.place.example"
            static let placeURL = "mode.voiceCommands.place.url"
            static let placeBrowser = "mode.voiceCommands.place.browser"
            static let placeBrowserDetails = "mode.voiceCommands.place.browserDetails"
            static let placeSave = "mode.voiceCommands.place.save"
            static let placeCancel = "mode.voiceCommands.place.cancel"
            static let placeDelete = "mode.voiceCommands.place.delete"
            static let placeDeleteConfirm = "mode.voiceCommands.place.deleteConfirm.confirm"
            static func placeEdit(_ placeKey: String) -> String { "mode.voiceCommands.place.edit.\(placeKey)" }
            static let addScript = "mode.voiceCommands.addScript"
            static let addShortcut = "mode.voiceCommands.addShortcut"
            static let shortcutNotice = "mode.voiceCommands.shortcut.notice"
            static let shortcutChoice = "mode.voiceCommands.shortcut.choice"
            static func shortcutOption(_ target: String) -> String { "mode.voiceCommands.shortcut.option.\(target)" }
            static let shortcutRefresh = "mode.voiceCommands.shortcut.refresh"
            static let shortcutOpenApp = "mode.voiceCommands.shortcut.openApp"
            static let shortcutName = "mode.voiceCommands.shortcut.name"
            static let shortcutSay = "mode.voiceCommands.shortcut.say"
            static let shortcutOtherNames = "mode.voiceCommands.shortcut.otherNames"
            static let shortcutInput = "mode.voiceCommands.shortcut.input"
            static let shortcutExample = "mode.voiceCommands.shortcut.example"
            static let shortcutSave = "mode.voiceCommands.shortcut.save"
            static let shortcutCancel = "mode.voiceCommands.shortcut.cancel"
            static let shortcutDelete = "mode.voiceCommands.shortcut.delete"
            static let shortcutDeleteConfirm = "mode.voiceCommands.shortcut.deleteConfirm.confirm"
            static let scriptName = "mode.voiceCommands.script.name"
            static let scriptSay = "mode.voiceCommands.script.say"
            static let scriptOtherNames = "mode.voiceCommands.script.otherNames"
            static let scriptProgram = "mode.voiceCommands.script.program"
            static let scriptChooseProgram = "mode.voiceCommands.script.chooseProgram"
            static let scriptArguments = "mode.voiceCommands.script.arguments"
            static let scriptArgumentDetails = "mode.voiceCommands.script.argumentDetails"
            static let scriptExample = "mode.voiceCommands.script.example"
            static let scriptTrialSample = "mode.voiceCommands.script.trial.sample"
            static let scriptTrialRun = "mode.voiceCommands.script.trial.run"
            static let scriptTrialResult = "mode.voiceCommands.script.trial.result"
            static let scriptTrialDetails = "mode.voiceCommands.script.trial.details"
            static func scriptTrialChoice(_ number: Int) -> String { "mode.voiceCommands.script.trial.choice.\(number)" }
            static let scriptSave = "mode.voiceCommands.script.save"
            static let scriptCancel = "mode.voiceCommands.script.cancel"
            static let scriptDelete = "mode.voiceCommands.script.delete"
            static let scriptDeleteConfirm = "mode.voiceCommands.script.deleteConfirm.confirm"
            static func scriptEdit(_ scriptKey: String) -> String { "mode.voiceCommands.script.edit.\(scriptKey)" }
        }

        enum Agents {
            static func host(_ id: String) -> String { "mode.agents.host.\(id)" }
            static let folderRow = "mode.agents.folderRow"
            static let folderActions = "mode.agents.folderActions"
            static let addFolder = "mode.agents.addFolder"
            static let forgetFolder = "mode.agents.forgetFolder"
            static let chooseTool = "mode.agents.chooseTool"
            static let findToolAutomatically = "mode.agents.findToolAutomatically"
            static let copyDetails = "mode.agents.copyDetails"
            static let lookedIn = "mode.agents.lookedIn"
            static let viewAwaitingReload = "mode.agents.viewAwaitingReload"
            static let listFilter = "mode.agents.listFilter"
            static let showAllConversations = "mode.agents.showAllConversations"
            static func howItConnects(_ id: String) -> String { "mode.agents.howItConnects.\(id)" }
            static let phrases = "mode.agents.phrases"
            static let cancelReadAloud = "mode.agents.cancelReadAloud"
            static let install = "mode.agents.install"
            static let update = "mode.agents.update"
            static let remove = "mode.agents.remove"
            static let finishUninstalling = "mode.agents.finishUninstalling"
            static let manualUninstall = "mode.agents.manualUninstall"
            static let tryAgain = "mode.agents.tryAgain"
            static let connect = "mode.agents.connect"
            static let disconnect = "mode.agents.disconnect"
            static let reconnect = "mode.agents.reconnect"
            static let disconnected = "mode.agents.disconnected"
            static let exclusionsProblem = "mode.agents.exclusionsProblem"
            static let integrationsProblem = "mode.agents.integrationsProblem"
            static let recovery = "mode.agents.recovery"
            static let reloadCommand = "mode.agents.reloadCommand"
            static let showConversation = "mode.agents.showConversation"
            static let checkAgain = "mode.agents.checkAgain"
            static let missing = "mode.agents.missing"
            static let consentInstall = "mode.agents.consentInstall"
            static let consentCancel = "mode.agents.consentCancel"
            static let consentFolder = "mode.agents.consentFolder"
            static let consentConversations = "mode.agents.consentConversations"
            static let conversation = "mode.agents.conversation"
            static let copyDirectory = "mode.agents.copyDirectory"
            static let rename = "mode.agents.rename"
            static let renameProblem = "mode.agents.renameProblem"
            static let namesProblem = "mode.agents.namesProblem"
            static let namesNotSaved = "mode.agents.namesNotSaved"
            static let reloadNames = "mode.agents.reloadNames"
            static let showNamesFile = "mode.agents.showNamesFile"
            static let setupsProblem = "mode.agents.setupsProblem"
            static let reloadSetups = "mode.agents.reloadSetups"
            static let showSetupsFile = "mode.agents.showSetupsFile"
            static let renameName = "mode.agents.renameName"
            static let renameSave = "mode.agents.renameSave"
            static let renameCancel = "mode.agents.renameCancel"
            static let defaultName = "mode.agents.defaultName"
            static let useDefaultName = "mode.agents.useDefaultName"
            static let spokenResultEnabled = "mode.agents.spokenResultEnabled"
            static let spokenResultStillWorking = "mode.agents.spokenResultStillWorking"
            static let spokenResultService = "mode.agents.spokenResultService"
            static let spokenResultOpenAIServices = "mode.agents.spokenResultOpenAIServices"
            static let spokenResultCustomization = "mode.agents.spokenResultCustomization"
            static let spokenResultPrompt = "mode.agents.spokenResultPrompt"
            static let spokenResultPromptExpand = "mode.agents.spokenResultPromptExpand"
            static let spokenResultPromptExpandDone = "mode.agents.spokenResultPromptExpandDone"
            static let spokenResultReset = "mode.agents.spokenResultReset"
            static let spokenResultVoice = "mode.agents.spokenResultVoice"
            static let spokenResultVoiceShared = "mode.agents.spokenResultVoiceShared"
            static let spokenResultPreview = "mode.agents.spokenResultPreview"
            static let spokenVoiceDownload = "mode.agents.spokenVoiceDownload"
            static let spokenVoiceReinstall = "mode.agents.spokenVoiceReinstall"
            static let spokenVoiceShowInHistory = "mode.agents.spokenVoiceShowInHistory"
            static let spokenVoiceDelete = "mode.agents.spokenVoiceDelete"
            static let spokenVoiceDeleteConfirm = "mode.agents.spokenVoiceDeleteConfirm"
            static let spokenVoiceDeleteCancel = "mode.agents.spokenVoiceDeleteCancel"
            static let manageConversations = "mode.agents.manageConversations"
            static let conversationList = "mode.agents.conversationList"
            static let conversationsDone = "mode.agents.conversationsDone"
            static let unavailableGroup = "mode.agents.unavailableGroup"
            static let detailsDone = "mode.agents.detailsDone"
            static let advanced = "mode.agents.advanced"
            static let whatCanISay = "mode.agents.whatCanISay"
            static let whatAgentsReceive = "mode.agents.whatAgentsReceive"
            static let aboutReadingReplies = "mode.agents.aboutReadingReplies"
            static let search = "mode.agents.search"
            static let conversationDetail = "mode.agents.conversationDetail"
            static let example = "mode.agents.example"
            static let renameNameDetails = "mode.agents.renameNameDetails"
            static let conversationDetails = "mode.agents.conversationDetails"
            static func row(_ id: String) -> String { "mode.agents.row.\(id)" }
            static func rowActions(_ id: String) -> String { "mode.agents.rowActions.\(id)" }
            static func integration(_ id: String) -> String { "mode.agents.integration.\(id)" }
            static func integrationConnect(_ id: String) -> String { "mode.agents.integration.\(id).connect" }
        }

        enum Editor {
            static let fileNotice = "mode.editor.fileNotice"
            static let revealFile = "mode.editor.revealFile"
            static let name = "mode.editor.name"
            static let enabled = "mode.editor.enabled"
            static let shortcutWell = "mode.editor.shortcutWell"
            static let pressStyle = "mode.editor.pressStyle"
            static let usePressStyleDefault = "mode.editor.usePressStyleDefault"
            static let extraTriggersNote = "mode.editor.extraTriggersNote"
            static let liveEdits = "mode.editor.liveEdits"
            static let editingPhrases = "mode.editor.editingPhrases"
            static let aboutReusableInstructions = "mode.editor.aboutReusableInstructions"
            static let aiService = "mode.editor.aiService"
            static let instruction = "mode.editor.instruction"
            static let instructionExpand = "mode.editor.instructionExpand"
            static let instructionExpandDone = "mode.editor.instructionExpandDone"
            static let addInstruction = "mode.editor.addInstruction"
            static let newInstruction = "mode.editor.newInstruction"
            static let newInstructionName = "mode.editor.newInstruction.name"
            static let newInstructionCreate = "mode.editor.newInstruction.create"
            static let newInstructionCancel = "mode.editor.newInstruction.cancel"
            static func addFragment(_ fragmentID: String) -> String { "mode.editor.addInstruction.\(fragmentID)" }
            static func fragmentEdit(_ fragmentID: String) -> String { "mode.editor.fragment.\(fragmentID).edit" }
            static func fragmentRemove(_ fragmentID: String) -> String { "mode.editor.fragment.\(fragmentID).remove" }
            static let fragmentBody = "mode.editor.fragmentBody"
            static let fragmentExpand = "mode.editor.fragmentExpand"
            static let fragmentExpandDone = "mode.editor.fragmentExpandDone"
            static let fragmentReveal = "mode.editor.fragmentReveal"
            static let fragmentDone = "mode.editor.fragmentDone"
            static let privacy = "mode.editor.privacy"
            static let speechFact = "mode.editor.speechFact"
            static let excludeFromHistory = "mode.editor.excludeFromHistory"
            static let trimTrailingPunctuation = "mode.editor.trimTrailingPunctuation"
            static let numbersAsDigits = "mode.editor.numbersAsDigits"
            static let trailing = "mode.editor.trailing"
            static let duplicate = "mode.editor.duplicate"
            static let delete = "mode.editor.delete"

            enum Context {
                static let app = "mode.editor.context.app"
                static let precedingText = "mode.editor.context.precedingText"
            }

            enum Routing {
                static let disclosure = "mode.editor.routing.disclosure"
                static let addAppRule = "mode.editor.routing.addAppRule"
                static func addApp(_ bundleID: String) -> String { "mode.editor.routing.addApp.\(bundleID)" }
                static let chooseFromApplications = "mode.editor.routing.chooseFromApplications"
                static let enterBundleID = "mode.editor.routing.enterBundleId"
                static let addWebsite = "mode.editor.routing.addWebsite"
                static let bundleID = "mode.editor.routing.bundleId"
                static let bundleIDAdd = "mode.editor.routing.bundleId.add"
                static let urlPattern = "mode.editor.routing.urlPattern"
                static let urlPatternAdd = "mode.editor.routing.urlPattern.add"
                static let windowTitle = "mode.editor.routing.windowTitle"
                static let windowTitleAdd = "mode.editor.routing.windowTitle.add"
                static let phraseStart = "mode.editor.routing.phrase.start"
                static let phrase = "mode.editor.routing.phrase"
                static let phraseAdd = "mode.editor.routing.phrase.add"
                static func phraseRemove(_ index: Int) -> String { "mode.editor.routing.phrase.remove.\(index)" }
                static func constraintRemove(_ index: Int) -> String { "mode.editor.routing.constraint.remove.\(index)" }
                static let websitePattern = "mode.editor.routing.websitePattern"
                static let websitePatternAdd = "mode.editor.routing.websitePattern.add"
            }

            enum Recognition {
                static let editVocabulary = "mode.editor.recognition.editVocabulary"
            }
        }
    }

    enum FirstRun {
        enum Intro {
            static let getStarted = "firstrun.intro.getStarted"
        }

        enum Model {
            static let advancedDisclosure = "firstrun.model.advancedDisclosure"
            static let enginePicker = "firstrun.model.enginePicker"
            static let progress = "firstrun.model.progress"
            static let download = "firstrun.model.download"
            static let cloudLater = "firstrun.model.cloudLater"
        }

        enum Permissions {
            static let skip = "firstrun.permissions.skip"
            static let done = "firstrun.permissions.done"
            static let relaunch = "firstrun.permissions.relaunch"
            static let relaunchFailed = "firstrun.permissions.relaunchFailed"
            static let `continue` = "firstrun.permissions.continue"
            static func row(_ permID: String) -> String { "firstrun.permissions.row.\(permID)" }
            static func grant(_ permID: String) -> String { "firstrun.permissions.row.\(permID).grant" }
            static func openSettings(_ permID: String) -> String { "firstrun.permissions.row.\(permID).openSettings" }
        }

        enum TryIt {
            static let field = "firstrun.tryit.field"
            static let skip = "firstrun.tryit.skip"
            static let done = "firstrun.tryit.done"
            static let changeTrigger = "firstrun.tryit.changeTrigger"
            static let shortcutWell = "firstrun.tryit.shortcutWell"
        }

        enum AI {
            static let connectionEditor = "firstrun.ai.connectionEditor"
            static let connect = "firstrun.ai.connect"
            static let skip = "firstrun.ai.skip"
            static let offerConnect = "firstrun.ai.offerConnect"
        }

        enum Playground {
            static let field = "firstrun.playground.field"
            static let next = "firstrun.playground.next"
            static let done = "firstrun.playground.done"
            static func lesson(_ modeID: String) -> String { "firstrun.playground.lesson.\(modeID)" }
        }
    }

    enum HUD {
        static let panel = "hud.panel"
        static let speaking = "hud.speaking"
        static let speakingSummary = "hud.speakingSummary"
        static let drawer = "hud.drawer"
        static let cancelTake = "hud.cancelTake"
        static let speakingSummaryToggle = "hud.action.speakingSummaryToggle"
        static let stopSpeaking = "hud.action.stopSpeaking"
        static let closeSpeaking = "hud.action.closeSpeaking"
        static let copySpeaking = "hud.action.copySpeaking"
        static let speakingSource = "hud.action.speakingSource"
        static let transcribeOnThisMac = "hud.action.transcribeOnThisMac"
        static let insertWithoutRewriting = "hud.action.insertWithoutRewriting"
        static let pasteLast = "hud.action.pasteLast"
        static let repairAction = "hud.action.repair"
        static let discardDictation = "hud.action.discardDictation"
        static let choiceRow = "hud.choice.row"
        static let choiceCancel = "hud.choice.cancel"
        static let agentRow = "hud.agent.row"
        static let helpRow = "hud.help.row"
        static let helpHeading = "hud.help.heading"
        static let helpClose = "hud.help.close"
        static func positionTarget(_ anchor: String) -> String { "hud.position.target.\(anchor)" }
    }

    enum History {
        static let list = "history.list"
        static func row(_ id: String) -> String { "history.list.row.\(id)" }
        static let search = "history.search"
        static let whatHistoryKeeps = "history.whatHistoryKeeps"
        static let clearSearch = "history.action.clearSearch"
        static let export = "history.action.export"
        static let rewriteAgain = "history.action.rewriteAgain"
        static let copyUnsavedRewrite = "history.action.copyUnsavedRewrite"
        static let mishearingHint = "history.detail.mishearingHint"
        static let stagePicker = "history.detail.stagePicker"
        static let whatHappened = "history.detail.whatHappened"
        static let spokenReply = "history.detail.spokenReply"
        static let fullSummary = "history.detail.fullSummary"
        static let actionOutcome = "history.detail.actionOutcome"
        static let rewriteComparison = "history.detail.rewriteComparison"
        static let comparisonPicker = "history.detail.comparisonPicker"
        static func comparisonPane(_ role: String) -> String { "history.detail.comparison.\(role)" }
        static let promptDisclosure = "history.detail.promptDisclosure"
        static let receivedDisclosure = "history.detail.receivedDisclosure"
        static let copyMenu = "history.action.copyMenu"
        static let copyResult = "history.action.copyResult"
        static let copyReply = "history.action.copyReply"
        static let playReply = "history.action.playReply"
        static let playbackDetails = "history.detail.playbackDetails"
        static let readWithMacOSVoice = "history.action.readWithMacOSVoice"
        static let saveSpokenAudio = "history.action.saveSpokenAudio"
        static let playSpokenAudio = "history.action.playSpokenAudio"
        static let soundedWrong = "history.action.soundedWrong"
        static let showKeptReply = "history.action.showKeptReply"
        static let renderAgain = "history.action.renderAgain"
        static let checkAudio = "history.action.checkAudio"
        static func playRender(_ number: Int) -> String { "history.action.playRender.\(number)" }
        static func checkRender(_ number: Int) -> String { "history.action.checkRender.\(number)" }
        static let replyCheck = "history.detail.replyCheck"
        static let copyHeard = "history.action.copyHeard"
        static let copyReport = "history.action.copyReport"
        static let delete = "history.action.delete"
        static let manageVocabulary = "history.action.manageVocabulary"
        static let createReplacement = "history.action.createReplacement"
        static let addToDictionary = "history.action.addToDictionary"
        static let retentionConfirm = "history.retention.confirm"
        static let retentionCancel = "history.retention.cancel"

        enum ReplacementSheet {
            static let source = "history.replacementSheet.source"
            static let replace = "history.replacementSheet.replace"
            static let save = "history.replacementSheet.save"
        }

        enum DictionarySheet {
            static let term = "history.dictionarySheet.term"
            static let status = "history.dictionarySheet.status"
            static let save = "history.dictionarySheet.save"
            static let correct = "history.dictionarySheet.correct"
        }
    }

    enum Correction {
        static let term = "correction.term"
        static let useInstead = "correction.useInstead"
        static let regexToggle = "correction.regexToggle"
        static let destination = "correction.destination"
        static let status = "correction.status"
        static let openVocabulary = "correction.openVocabulary"
        static let add = "correction.add"
        static let addAndReplace = "correction.addAndReplace"
        static let cancel = "correction.cancel"
        static let advanced = "correction.advanced"
        static let scope = "correction.scope"
        static let teach = "correction.teach"
        static let review = "correction.review"
        static let done = "correction.done"
    }

    // The status menu (NSMenu/NSMenuItem/NSStatusBarButton) has no entries here: AppKit derives a menu
    // item's AXIdentifier from its action selector, not a custom accessibilityIdentifier, and the status
    // button's AXMenuBarItem exposes no identifier at all — those items are addressed by title instead.

    static let all: [String] = [
        Mode.VoiceCommands.appNotice, Mode.VoiceCommands.appNoticeConfirm, Mode.VoiceCommands.appNoticeCancel,
        Mode.VoiceCommands.moveShortcut, Mode.VoiceCommands.findInApps,
        Mode.VoiceCommands.scriptNotice, Mode.VoiceCommands.placeNotice, Mode.VoiceCommands.actionPermissions,
        Mode.VoiceCommands.addCommand, Mode.VoiceCommands.addTabSearch, Mode.VoiceCommands.addCurrentApp, Mode.VoiceCommands.addCurrentTab,
        Mode.VoiceCommands.addApp, Mode.VoiceCommands.addLink, Mode.VoiceCommands.tryIt, Mode.VoiceCommands.previewDetails, Mode.VoiceCommands.previewResultDetails, Mode.VoiceCommands.editVocabulary,
        Mode.VoiceCommands.placeName, Mode.VoiceCommands.placeSay, Mode.VoiceCommands.placeOtherNames,
        Mode.VoiceCommands.placeApp, Mode.VoiceCommands.placeURL, Mode.VoiceCommands.placeBrowser, Mode.VoiceCommands.placeBrowserDetails,
        Mode.VoiceCommands.placeChooseFromApplications, Mode.VoiceCommands.placeEnterBundleID,
        Mode.VoiceCommands.placeBundleID, Mode.VoiceCommands.placeExample, Mode.VoiceCommands.scriptArgumentDetails,
        Mode.VoiceCommands.placeSave, Mode.VoiceCommands.placeCancel, Mode.VoiceCommands.placeDelete,
        Mode.VoiceCommands.placeDeleteConfirm,
        Mode.VoiceCommands.addScript, Mode.VoiceCommands.scriptName, Mode.VoiceCommands.scriptSay, Mode.VoiceCommands.scriptOtherNames,
        Mode.VoiceCommands.scriptProgram, Mode.VoiceCommands.scriptChooseProgram, Mode.VoiceCommands.scriptArguments, Mode.VoiceCommands.scriptExample,
        Mode.VoiceCommands.scriptTrialSample, Mode.VoiceCommands.scriptTrialRun, Mode.VoiceCommands.scriptTrialResult,
        Mode.VoiceCommands.scriptTrialDetails,
        Mode.VoiceCommands.scriptSave, Mode.VoiceCommands.scriptCancel, Mode.VoiceCommands.scriptDelete,
        Mode.VoiceCommands.scriptDeleteConfirm,
        Mode.VoiceCommands.addShortcut, Mode.VoiceCommands.excludeFromHistory,
        Mode.VoiceCommands.shortcutNotice, Mode.VoiceCommands.shortcutChoice,
        Mode.VoiceCommands.shortcutRefresh, Mode.VoiceCommands.shortcutOpenApp,
        Mode.VoiceCommands.shortcutName, Mode.VoiceCommands.shortcutSay, Mode.VoiceCommands.shortcutOtherNames, Mode.VoiceCommands.shortcutInput,
        Mode.VoiceCommands.shortcutExample,
        Mode.VoiceCommands.shortcutSave, Mode.VoiceCommands.shortcutCancel,
        Mode.VoiceCommands.shortcutDelete, Mode.VoiceCommands.shortcutDeleteConfirm,
        Settings.Sidebar.general, Settings.Sidebar.speechModels, Settings.Sidebar.vocabulary,
        Settings.Sidebar.aiServices, Settings.Sidebar.modes, Settings.Sidebar.history, Settings.Sidebar.permissions,
        Settings.Sidebar.advanced,
        Settings.General.sounds, Settings.General.soundVolume,
        Settings.General.keepDisplayAwake, Settings.General.otherAudio, Settings.General.currentOutputAudio,
        Settings.General.hudAppearance,
        Settings.General.inputDevice, Settings.General.loadOnLogin, Settings.General.addVocabularyShortcut,
        Settings.General.pasteLastShortcut, Settings.General.historyEnabled, Settings.General.retentionDays,
        Settings.General.editPlainDictation,
        Settings.Speech.list, Settings.Speech.deleteConfirmConfirm, Settings.Speech.deleteConfirmCancel,
        Settings.Speech.eviction, Settings.Speech.advancedModelBehavior,
        Settings.Speech.Cloud.card, Settings.Speech.Cloud.cardCurrent, Settings.Speech.Cloud.cardBackup,
        Settings.Speech.Cloud.useOnThisMac, Settings.Speech.Cloud.empty, Settings.Speech.Cloud.add,
        Settings.Speech.Cloud.chooserList, Settings.Speech.Cloud.chooserCancel, Settings.Speech.Cloud.signInChoice,
        Settings.Speech.Cloud.deleteConfirmConfirm, Settings.Speech.Cloud.deleteConfirmCancel,
        Settings.Speech.Cloud.Editor.model, Settings.Speech.Cloud.Editor.use,
        Settings.Speech.Cloud.Editor.useOnThisMac, Settings.Speech.Cloud.Editor.backup,
        Settings.Speech.Cloud.Editor.pricing, Settings.Speech.Cloud.Editor.delete,
        Settings.Vocabulary.scopeList, Settings.Vocabulary.global,
        Settings.Vocabulary.replacementsAdded,
        Settings.HistoryReplacements.sheet, Settings.HistoryReplacements.scopeDisclosure,
        Settings.HistoryReplacements.useInstead, Settings.HistoryReplacements.addPhrase,
        Settings.HistoryReplacements.refresh, Settings.HistoryReplacements.retryLoad,
        Settings.HistoryReplacements.notice, Settings.HistoryReplacements.refreshSearch,
        Settings.HistoryReplacements.combinedPreview,
        Settings.HistoryReplacements.period,
        Settings.HistoryReplacements.speechModel, Settings.HistoryReplacements.issue,
        Settings.HistoryReplacements.cancel, Settings.HistoryReplacements.add,
        Settings.Vocabulary.composerTerm, Settings.Vocabulary.composerUseInstead,
        Settings.Vocabulary.composerUseInsteadExpand, Settings.Vocabulary.composerUseInsteadEditor,
        Settings.Vocabulary.composerUseInsteadEditorDone, Settings.Vocabulary.composerAddPlural,
        Settings.Vocabulary.addShared, Settings.Vocabulary.sharedName,
        Settings.Vocabulary.sharedUsedBy, Settings.Vocabulary.sharedChooseModes, Settings.Vocabulary.sharedModesApply,
        Settings.Vocabulary.modeEditMode, Settings.Vocabulary.sharedDelete, Settings.Vocabulary.modeUses,
        Settings.Vocabulary.modeChooseShared, Settings.Vocabulary.modeSharedApply, Settings.Vocabulary.modeIncluded,
        Settings.Vocabulary.moveSharedChoice, Settings.Vocabulary.replacementEditorMoveToShared, Settings.Vocabulary.moveSharedName, Settings.Vocabulary.moveSharedApply,
        Settings.Vocabulary.composerRegexToggle, Settings.Vocabulary.composerAdvanced, Settings.Vocabulary.composerAdd,
        Settings.Vocabulary.composerStatus, Settings.Vocabulary.recognitionHelp,
        Settings.Vocabulary.dictionaryList, Settings.Vocabulary.dictionaryDeleteConfirmConfirm,
        Settings.Vocabulary.dictionaryDeleteConfirmCancel, Settings.Vocabulary.replacementsList,
        Settings.Vocabulary.replacementEditorHeard, Settings.Vocabulary.replacementEditorUseInstead,
        Settings.Vocabulary.replacementEditorRegex, Settings.Vocabulary.replacementEditorAdvanced,
        Settings.Vocabulary.replacementEditorStatus, Settings.Vocabulary.replacementEditorUpdate,
        Settings.Vocabulary.replacementEditorCancel, Settings.Vocabulary.replacementEditorExpand,
        Settings.Vocabulary.replacementEditorLarge, Settings.Vocabulary.replacementEditorLargeDone,
        Settings.Vocabulary.replacementDeleteConfirmConfirm, Settings.Vocabulary.replacementDeleteConfirmCancel,
        Settings.Vocabulary.checkRules, Settings.Vocabulary.checkRulesResults, Settings.Vocabulary.checkRulesEdit,
    ] + Settings.Vocabulary.composerRule.all + Settings.Vocabulary.replacementEditorRule.all + [
        Settings.AI.list, Settings.AI.add, Settings.AI.chooserCancel, Settings.AI.deleteConfirmConfirm,
        Settings.AI.deleteConfirmCancel, Settings.AI.connectOfferConnect, Settings.AI.connectOfferDismiss,
        Settings.AI.Editor.name, Settings.AI.Editor.provider, Settings.AI.Editor.baseURL,
        Settings.AI.Editor.auth, Settings.AI.Editor.apiKey, Settings.AI.Editor.saveKey, Settings.AI.Editor.replaceKey,
        Settings.AI.Editor.tokenCommand, Settings.AI.Editor.model, Settings.AI.Editor.speechModel, Settings.AI.Editor.fetchModels,
        Settings.AI.Editor.foundModel, Settings.AI.Editor.getKeyLink, Settings.AI.Editor.connectionOptions,
        Settings.AI.Editor.rewriteSettings,
        Settings.AI.Editor.reasoning, Settings.AI.Editor.outputRoom,
        Settings.AI.Editor.reasoningSummary,
        Settings.AI.Editor.testConnection,
        Settings.AI.Editor.delete,
        Settings.Advanced.revealConfig, Settings.Advanced.reloadConfig, Settings.Advanced.resetHUDPosition,
        Settings.Advanced.betaUpdates, Settings.Advanced.eraseAllData, Settings.Advanced.eraseConfirmConfirm, Settings.Advanced.eraseConfirmCancel,
        Mode.Agents.folderRow, Mode.Agents.folderActions, Mode.Agents.addFolder, Mode.Agents.forgetFolder, Mode.Agents.chooseTool,
        Mode.Agents.findToolAutomatically, Mode.Agents.copyDetails, Mode.Agents.lookedIn, Mode.Agents.viewAwaitingReload, Mode.Agents.listFilter, Mode.Agents.showAllConversations,
        Mode.Agents.install, Mode.Agents.update, Mode.Agents.remove, Mode.Agents.finishUninstalling, Mode.Agents.manualUninstall,
        Mode.Agents.tryAgain, Mode.Agents.connect, Mode.Agents.disconnect,
        Mode.Agents.reconnect, Mode.Agents.disconnected, Mode.Agents.exclusionsProblem, Mode.Agents.recovery,
        Mode.Agents.reloadCommand, Mode.Agents.showConversation, Mode.Agents.checkAgain, Mode.Agents.missing,
        Mode.Agents.consentInstall, Mode.Agents.consentCancel, Mode.Agents.consentFolder, Mode.Agents.consentConversations,
        Mode.Agents.conversation, Mode.Agents.rename, Mode.Agents.copyDirectory,
        Mode.Agents.renameProblem, Mode.Agents.namesProblem, Mode.Agents.namesNotSaved, Mode.Agents.reloadNames,
        Mode.Agents.showNamesFile, Mode.Agents.setupsProblem, Mode.Agents.reloadSetups, Mode.Agents.showSetupsFile,
        Mode.Agents.renameName, Mode.Agents.renameSave,
        Mode.Agents.renameCancel, Mode.Agents.renameNameDetails,
        Mode.Agents.manageConversations, Mode.Agents.conversationList, Mode.Agents.conversationsDone,
        Mode.Agents.unavailableGroup, Mode.Agents.detailsDone,
        Settings.helpDone,
        Mode.Agents.advanced, Mode.Agents.whatCanISay, Mode.Agents.whatAgentsReceive,
        Mode.Agents.aboutReadingReplies, Mode.Agents.spokenResultCustomization, Mode.Agents.search,
        Mode.Agents.conversationDetail, Mode.Agents.example, Mode.Agents.conversationDetails,
        Mode.List.list, Mode.List.add, Mode.List.addBlank, Mode.List.chooserCancel,
        Mode.List.cloudSpeech, Mode.List.cloudSpeechOpen, Mode.Editor.speechFact,
        Mode.List.deleteConfirmConfirm, Mode.List.deleteConfirmCancel,
        Mode.List.moveShortcutConfirm, Mode.List.moveShortcutCancel, Mode.List.moveShortcutUndo,
        Mode.Editor.name, Mode.Editor.enabled, Mode.Editor.shortcutWell, Mode.Editor.pressStyle, Mode.Editor.usePressStyleDefault,
        Mode.Editor.extraTriggersNote,
        Mode.Editor.liveEdits, Mode.Editor.editingPhrases, Mode.Editor.aboutReusableInstructions, Mode.VoiceCommands.whatCanISay, Mode.Editor.aiService, Mode.Editor.instruction,
        Mode.Editor.instructionExpand, Mode.Editor.instructionExpandDone,
        Mode.Editor.addInstruction, Mode.Editor.newInstruction, Mode.Editor.newInstructionName,
        Mode.Editor.newInstructionCreate, Mode.Editor.newInstructionCancel,
        Mode.Editor.fragmentBody, Mode.Editor.fragmentExpand, Mode.Editor.fragmentExpandDone,
        Mode.Editor.fragmentReveal, Mode.Editor.fragmentDone,
        Mode.Editor.privacy, Mode.Editor.excludeFromHistory,
        Mode.Editor.trimTrailingPunctuation, Mode.Editor.numbersAsDigits, Mode.Editor.trailing,
        Mode.Editor.duplicate, Mode.Editor.delete,
        Mode.Editor.Context.app, Mode.Editor.Context.precedingText,
        Mode.Editor.Routing.disclosure, Mode.Editor.Routing.addAppRule,
        Mode.Editor.Routing.chooseFromApplications, Mode.Editor.Routing.enterBundleID,
        Mode.Editor.Routing.addWebsite, Mode.Editor.Routing.bundleID,
        Mode.Editor.Routing.bundleIDAdd, Mode.Editor.Routing.urlPattern, Mode.Editor.Routing.urlPatternAdd,
        Mode.Editor.Routing.windowTitle, Mode.Editor.Routing.windowTitleAdd, Mode.Editor.Routing.phraseStart,
        Mode.Editor.Routing.phrase,
        Mode.Editor.Routing.phraseAdd, Mode.Editor.Routing.websitePattern, Mode.Editor.Routing.websitePatternAdd,
        Mode.Editor.Recognition.editVocabulary,
        FirstRun.Intro.getStarted,
        FirstRun.Model.advancedDisclosure, FirstRun.Model.enginePicker, FirstRun.Model.progress,
        FirstRun.Model.download, FirstRun.Model.cloudLater,
        FirstRun.Permissions.skip, FirstRun.Permissions.done, FirstRun.Permissions.relaunch,
        FirstRun.Permissions.relaunchFailed, FirstRun.Permissions.continue,
        FirstRun.TryIt.field, FirstRun.TryIt.skip, FirstRun.TryIt.done,
        FirstRun.TryIt.changeTrigger, FirstRun.TryIt.shortcutWell,
        FirstRun.AI.connectionEditor, FirstRun.AI.connect, FirstRun.AI.skip, FirstRun.AI.offerConnect,
        FirstRun.Playground.field, FirstRun.Playground.next, FirstRun.Playground.done,
        HUD.panel, HUD.insertWithoutRewriting, HUD.transcribeOnThisMac, HUD.pasteLast, HUD.repairAction, HUD.discardDictation, HUD.helpClose,
        History.list, History.search, History.clearSearch, History.export, History.stagePicker, History.comparisonPicker, History.whatHappened, History.actionOutcome, History.rewriteComparison,
        History.promptDisclosure, History.receivedDisclosure, History.copyMenu, History.copyResult, History.copyReply, History.copyHeard, History.delete,
        History.rewriteAgain, History.copyUnsavedRewrite, History.mishearingHint,
        History.spokenReply, History.fullSummary, History.playReply, History.playbackDetails,
        History.readWithMacOSVoice, History.playSpokenAudio, History.saveSpokenAudio,
        History.soundedWrong, History.showKeptReply, History.renderAgain, History.checkAudio, History.replyCheck,
        History.manageVocabulary, History.createReplacement, History.addToDictionary,
        History.retentionConfirm, History.retentionCancel, History.whatHistoryKeeps,
        History.ReplacementSheet.source, History.ReplacementSheet.replace, History.ReplacementSheet.save,
        History.DictionarySheet.term, History.DictionarySheet.status, History.DictionarySheet.save,
        History.DictionarySheet.correct,
        Correction.term, Correction.useInstead, Correction.regexToggle, Correction.destination, Correction.status,
        Correction.add, Correction.addAndReplace, Correction.cancel, Correction.openVocabulary, Correction.advanced, Correction.scope,
        Correction.teach, Correction.review, Correction.done,
    ]
}
