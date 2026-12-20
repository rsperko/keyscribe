import Combine
import Foundation
import KeyScribeKit

enum ModelVerificationResult: Sendable {
    case passed
    case failed
    case skipped
}

@MainActor
final class SpeechModelsModel: ObservableObject {
    struct Row: Identifiable {
        let info: SpeechModelInfo
        var id: String { info.id }
        let isActive: Bool
        let isUsable: Bool
        let downloadFraction: Double?
        let downloadPhase: String?
        let verifying: Bool
        let verificationFailed: Bool
        let testPassed: Bool
        let errorText: String?
        let installedBytes: Int64?
        let recognitionBiasOn: Bool
        // A memory-heavy model operation is in flight somewhere — this row's own or another's. Only one
        // runs at a time, and the model refuses the rest; this lets the row show that up front instead of
        // accepting a click and answering with an error. Covers the owner too: its Test/Reinstall/Delete
        // must not stay clickable while its own verification is running.
        let operationInFlight: Bool
    }

    @Published private(set) var rows: [Row] = []
    @Published var pendingDeleteId: String?
    @Published var pendingDeleteLeavesNoEngine = false
    @Published private var replacedActiveId: String?

    // Derived on read: the active model can change after launch (a download completes, or a failing
    // replacement hands off to another), and the notice must describe the model that is active now.
    var activeNotice: String? {
        guard let replacedActiveId else { return nil }
        return SpeechModelChoiceCopy.replacedActiveNotice(
            replacedId: replacedActiveId,
            replacementName: activeName,
            replacementUsable: isEngineUsable(set.activeId))
    }

    var activeName: String { SpeechModelCatalog.entry(for: set.activeId)?.displayName ?? set.activeId }

    // False means the active model was deleted out from under us and dictation is silently on a fallback —
    // flagged per ui_design.md §6.
    var activeEngineUsable: Bool { isEngineUsable(set.activeId) }
    var hasFailedModel: Bool { rows.contains { $0.verificationFailed } }

    func isEngineUsable(_ id: String) -> Bool {
        set.isUsable(id) && !deleting.contains(id)
    }

    // On This Mac holds every usable model — the system-managed Apple engine is always usable, so it
    // lives here too. Available to Download holds the rest: pristine catalog entries, a row
    // mid-download/verify, and a quarantined failure, until it verifies usable and promotes.
    var onThisMacRows: [Row] { rows.filter(\.isUsable) }
    var availableRows: [Row] { rows.filter { !$0.isUsable } }

    private var set: SpeechModelSet
    private var downloading: [String: ModelLoadProgress] = [:]
    private var verifying: Set<String> = []
    private var verifiedOk: Set<String> = []
    private var errors: [String: String] = [:]
    private var installedSizes: [String: Int64] = [:]
    private var sizeRefreshGeneration = 0
    // Download-and-verify loads a whole engine into RAM (up to 3.7 GB in the catalog), so only one such
    // operation runs at a time. Holds the model id rather than a flag so `reinstall` can keep ownership
    // across its internal handoff into `startDownload` instead of blocking its own follow-up.
    private(set) var modelOperationOwner: String?
    private var modelOperationWaiters: [CheckedContinuation<Void, Never>] = []

    // Strictly non-reentrant. Admitting a second claim for the SAME id would let a reinstall or delete run
    // against a model whose verification is still in flight, evicting or removing files underneath it —
    // `reinstall`'s handoff into `startDownload` passes ownership explicitly instead.
    private func claimModelOperation(_ id: String) -> Bool {
        guard modelOperationOwner == nil else { return false }
        modelOperationOwner = id
        return true
    }

    private func releaseModelOperation(_ id: String) {
        guard modelOperationOwner == id else { return }
        modelOperationOwner = nil
        let waiters = modelOperationWaiters
        modelOperationWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private(set) var cloudModels: CloudSpeechModelsModel?
    private var cloudChanges: AnyCancellable?

    func attachCloudModels(_ model: CloudSpeechModelsModel) {
        cloudModels = model
        cloudChanges = model.objectWillChange.merge(with: model.aiServices.objectWillChange)
            .sink { [weak self] in self?.objectWillChange.send() }
    }

    var cloudModelIsCurrent: Bool { cloudModels?.current != nil }

    func deleteBlockReason(for id: String) -> String? {
        guard cloudModelIsCurrent, set.deletionConsequence(id) == .confirmLeavesNoUsableEngine else { return nil }
        return "Cloud speech needs a downloaded model on this Mac as its backup."
    }

    var pendingDeleteBlockReason: String? { pendingDeleteId.flatMap(deleteBlockReason(for:)) }

    var pendingReplacementBackupName: String? {
        guard cloudModelIsCurrent, let id = pendingDeleteId,
              set.deletionConsequence(id) == .confirmActive else { return nil }
        var after = set
        after.delete(id)
        return SpeechModelCatalog.entry(for: after.activeId)?.displayName ?? after.activeId
    }

    private var stt: Settings.STT

    private let download: (String, @escaping @Sendable (ModelLoadProgress) -> Void) async throws -> Void
    private let verify: (String) async -> ModelVerificationResult
    private let evictEngine: (String) async -> Void
    private let failedEvictionDeadlineSeconds: Double
    var onLocalSelection: ((String) -> Void)?
    var onActiveChange: (String) -> Void
    private let onDictionaryMatchingChange: (Settings.STT) -> Void
    private let removeFiles: (String) async throws -> Void
    private let markInstalled: (String) throws -> Void
    private let markRemoved: (String) throws -> Void
    private let markFailed: (String) -> Void
    private let clearFailed: (String) -> Void
    private let installIncomplete: (String) -> Bool
    // Parks `work` until the current dictation finishes if one is in flight, so a model delete never
    // removes files an in-flight dictation still needs.
    private let deferWhileBusy: (@escaping () -> Void) -> Void
    private var deleting: Set<String> = []
    private let resolveModelStatus: (String) async -> String?
    @Published private(set) var modelStatuses: [String: String] = [:]

    init(
        activeId: String,
        stt: Settings.STT,
        download: @escaping (String, @escaping @Sendable (ModelLoadProgress) -> Void) async throws -> Void,
        verify: @escaping (String) async -> ModelVerificationResult,
        evictEngine: @escaping (String) async -> Void,
        onActiveChange: @escaping (String) -> Void = { _ in },
        onDictionaryMatchingChange: @escaping (Settings.STT) -> Void,
        deferWhileBusy: @escaping (@escaping () -> Void) -> Void = { $0() },
        initialInstalledIds: Set<String>? = nil,
        initialFailedIds: Set<String>? = nil,
        replacedActiveId: String? = nil,
        removeFiles: @escaping (String) async throws -> Void = { id in
            try await Task.detached(priority: .utility) {
                try ModelInstallStore.removeFiles(for: id)
            }.value
        },
        markInstalled: @escaping (String) throws -> Void = { try ModelInstallStore.markInstalled($0) },
        markRemoved: @escaping (String) throws -> Void = { try ModelInstallStore.markRemoved($0) },
        markFailed: @escaping (String) -> Void = { ModelHealthStore.markFailed($0) },
        clearFailed: @escaping (String) -> Void = { ModelHealthStore.clearFailed($0) },
        installIncomplete: @escaping (String) -> Bool = { id in
            EngineRegistry.engine(id, modelsDir: KeyScribePaths.modelsDir)?.verifyInstalled(in: KeyScribePaths.modelsDir) == false
        },
        modelStatus: @escaping (String) async -> String? = EngineRegistry.modelStatus,
        failedEvictionDeadlineSeconds: Double = 30
    ) {
        self.stt = stt
        self.download = download
        self.verify = verify
        self.evictEngine = evictEngine
        self.failedEvictionDeadlineSeconds = failedEvictionDeadlineSeconds
        self.onActiveChange = onActiveChange
        self.onDictionaryMatchingChange = onDictionaryMatchingChange
        self.deferWhileBusy = deferWhileBusy
        self.removeFiles = removeFiles
        self.markInstalled = markInstalled
        self.markRemoved = markRemoved
        self.markFailed = markFailed
        self.clearFailed = clearFailed
        self.installIncomplete = installIncomplete
        self.resolveModelStatus = modelStatus
        set = SpeechModelSet(
            catalog: EngineRegistry.availableCatalog,
            installed: initialInstalledIds ?? ModelInstallStore.installedIds(),
            activeId: activeId,
            failed: initialFailedIds ?? ModelHealthStore.failedIds())
        self.replacedActiveId = replacedActiveId
        refreshSizes()
        rebuild()
        Task { await refreshModelStatuses() }
    }

    func refreshCatalog(_ catalog: [SpeechModelInfo] = EngineRegistry.availableCatalog) {
        let previousActiveId = set.activeId
        set = SpeechModelSet(catalog: catalog, installed: set.installed, activeId: previousActiveId, failed: set.failed)
        if set.replaceUnknownActive() {
            replacedActiveId = previousActiveId
            if isEngineUsable(set.activeId) { onActiveChange(set.activeId) }
        }
        rebuild()
        Task { await refreshModelStatuses() }
    }

    func refreshModelStatuses() async {
        var statuses: [String: String] = [:]
        for info in set.catalog {
            statuses[info.id] = await resolveModelStatus(info.id)
        }
        modelStatuses = statuses
    }

    // Sizing recursively enumerates each bundle's files; doing it synchronously would block the main
    // actor, including at launch, so it runs on a detached utility task and publishes back.
    private func refreshSizes() {
        sizeRefreshGeneration &+= 1
        let generation = sizeRefreshGeneration
        let ids = set.catalog
            .filter { !$0.systemManaged && (set.isUsable($0.id) || set.isFailed($0.id)) }
            .map(\.id)
        Task.detached(priority: .utility) { [weak self] in
            var sizes: [String: Int64] = [:]
            for id in ids { sizes[id] = ModelInstallStore.installedBytes(for: id) }
            await self?.applySizes(sizes, generation: generation)
        }
    }

    private func applySizes(_ sizes: [String: Int64], generation: Int) {
        guard generation == sizeRefreshGeneration else { return }
        installedSizes = sizes
        rebuild()
    }

    // First-run downloads through the engine directly (not startDownload), so the install store never
    // learned the model is present. Mark it installed so the onboarding download sticks.
    func noteInstalled(_ id: String) throws {
        try markInstalled(id)
        set.markInstalled(id)
        VADModel.ensureInBackground(in: KeyScribePaths.modelsDir)
        refreshSizes()
        rebuild()
    }

    func syncActive(_ id: String) {
        guard isEngineUsable(id), set.activeId != id else { return }
        replacedActiveId = nil
        try? set.select(id)
        rebuild()
    }

    func syncSTT(_ stt: Settings.STT) {
        guard stt != self.stt else { return }
        self.stt = stt
        rebuild()
    }

    func setRecognitionBias(_ on: Bool, for id: String) {
        guard let info = SpeechModelCatalog.entry(for: id) else { return }
        var updated = stt
        updated.setRecognitionBias(on, for: info)
        applySTTUpdate(updated)
    }

    private func applySTTUpdate(_ updated: Settings.STT) {
        guard updated != stt else { return }
        stt = updated
        onDictionaryMatchingChange(updated)
        rebuild()
    }

    func select(_ id: String) {
        guard isEngineUsable(id) else { return }
        replacedActiveId = nil
        try? set.select(id)
        onLocalSelection?(set.activeId) ?? onActiveChange(set.activeId)
        rebuild()
    }

    func startDownload(_ id: String) { startDownload(id, alreadyOwnsOperation: false) }

    // `alreadyOwnsOperation` is the reinstall handoff: that flow claimed the guard before deleting and keeps
    // it through the redownload, so it must not try to claim it a second time against itself.
    private func startDownload(_ id: String, alreadyOwnsOperation: Bool) {
        guard downloading[id] == nil, !verifying.contains(id), !deleting.contains(id),
            SpeechModelCatalog.entry(for: id)?.systemManaged == false else { return }
        guard alreadyOwnsOperation || claimModelOperation(id) else {
            errors[id] = "Another model is still installing. Try again when it finishes."
            rebuild()
            return
        }
        downloading[id] = ModelLoadProgress(phase: "Starting…", fraction: 0)
        errors[id] = nil
        rebuild()
        Log.models.notice("download started: \(id, privacy: .public)")
        Task {
            do {
                try await download(id) { progress in
                    // Skip the row rebuild unless phase or whole-percent changed, so a chatty SDK progress
                    // stream doesn't thrash the install UI.
                    Task { @MainActor in
                        guard self.downloading[id] != nil else { return }
                        if let last = self.downloading[id], last.phase == progress.phase,
                           Int(last.fraction * 100) == Int(progress.fraction * 100) { return }
                        self.downloading[id] = progress
                        self.updateRow(id)
                    }
                }
            } catch {
                Log.models.error("download failed: \(id, privacy: .public): \(error, privacy: .public)")
                // Wipe partial weights so a retry starts clean instead of leaving an undeletable "on disk
                // but not installed" phantom. Guarded on not-installed so a re-download failure never
                // removes a still-good prior install.
                if !set.installed.contains(id) {
                    do {
                        try await removeFiles(id)
                    } catch {
                        errors[id] = "Download failed, and partial model files couldn’t be removed. Try again."
                        downloading[id] = nil
                        releaseModelOperation(id)
                        rebuild()
                        return
                    }
                }
                errors[id] = "\(error)"
                downloading[id] = nil
                releaseModelOperation(id)
                rebuild()
                return
            }
            Log.models.notice("download complete: \(id, privacy: .public)")
            downloading[id] = nil
            VADModel.ensureInBackground(in: KeyScribePaths.modelsDir)
            await runVerification(id, markInstalledOnPass: true)
        }
    }

    func test(_ id: String) {
        guard downloading[id] == nil, !verifying.contains(id), !deleting.contains(id) else { return }
        guard !installIncomplete(id) else { return startDownload(id) }
        guard claimModelOperation(id) else {
            errors[id] = "Another model is still installing. Try again when it finishes."
            rebuild()
            return
        }
        Task { await runVerification(id, markInstalledOnPass: false) }
    }

    func retestChangedRoutes(recordedRoutes: () -> [String: Int] = ModelHealthStore.recordedRoutes) async {
        guard !set.failed.isEmpty else { return }
        let ids = ModelHealth.idsToRetest(failed: set.failed, recordedRoutes: recordedRoutes(), catalog: set.catalog)
        for id in ids {
            for attempt in 0...1 {
                while modelOperationOwner != nil {
                    await withCheckedContinuation { modelOperationWaiters.append($0) }
                }
                let eligible = ModelHealth.idsToRetest(failed: [id], recordedRoutes: recordedRoutes(), catalog: set.catalog)
                guard set.isFailed(id), !eligible.isEmpty, claimModelOperation(id) else { break }
                let result = await runVerification(id, markInstalledOnPass: false, isLaunchRetest: true)
                guard result == .skipped, attempt == 0 else { break }
                await waitUntilIdle()
            }
        }
    }

    // Wipes the bad install; the redownload re-verifies.
    func reinstall(_ id: String) {
        guard SpeechModelCatalog.entry(for: id)?.systemManaged == false,
              !deleting.contains(id), !verifying.contains(id), downloading[id] == nil else { return }
        guard claimModelOperation(id) else {
            errors[id] = "Another model is still installing. Try again when it finishes."
            rebuild()
            return
        }
        deleting.insert(id)
        errors[id] = nil
        rebuild()
        Task {
            await evictEngine(id)
            await waitUntilIdle()
            let wasActive = set.activeId == id
            var markerRemoved = false
            do {
                try markRemoved(id)
                markerRemoved = true
                try await removeFiles(id)
            } catch {
                if markerRemoved {
                    try? markInstalled(id)
                    markFailed(id)
                    set.markFailed(id)
                }
                deleting.remove(id)
                errors[id] = "Couldn’t remove this model. Try again."
                releaseModelOperation(id)
                if wasActive && set.activeId != id { onActiveChange(set.activeId) }
                rebuild()
                return
            }
            clearFailed(id)
            set.clearFailed(id)
            set.delete(id)
            deleting.remove(id)
            if wasActive { onActiveChange(set.activeId) }
            rebuild()
            startDownload(id, alreadyOwnsOperation: true)
        }
    }

    @discardableResult
    private func runVerification(
        _ id: String, markInstalledOnPass: Bool, isLaunchRetest: Bool = false
    ) async -> ModelVerificationResult {
        verifying.insert(id)
        verifiedOk.remove(id)
        errors[id] = nil
        rebuild()
        let result = await verify(id)
        verifying.remove(id)

        switch result {
        case .failed:
            if markInstalledOnPass {
                do {
                    try markInstalled(id)
                    set.markInstalled(id)
                } catch {
                    errors[id] = "The model test failed, and its install state couldn’t be saved. Try again."
                    await evictAfterFailedVerification(id)
                    releaseModelOperation(id)
                    refreshSizes()
                    rebuild()
                    return .failed
                }
            }
            // Quarantine, don't delete: a model that can't transcribe the known clip must not stay
            // selectable, but it keeps its (possibly multi-GB) files so the user can re-test cheaply or
            // reinstall. markFailed persists the verdict across relaunch and hands the active slot off to a
            // usable engine if this one was active.
            let wasActive = set.activeId == id
            markFailed(id)
            set.markFailed(id)
            await evictAfterFailedVerification(id)
            if wasActive && set.activeId != id { onActiveChange(set.activeId) }
        case .passed:
            do {
                try markInstalled(id)
            } catch {
                errors[id] = "The model passed its test, but its install state couldn’t be saved. Try again."
                await evictEngine(id)
                releaseModelOperation(id)
                refreshSizes()
                rebuild()
                return .failed
            }
            clearFailed(id)
            set.clearFailed(id)
            set.markInstalled(id)
            // A non-active model verified here would otherwise stay resident until relaunch (~2 GB for
            // Qwen 1.7B); release it now and let activating later reload on demand.
            if id != set.activeId { await evictEngine(id) }
            if !markInstalledOnPass {
                verifiedOk.insert(id)
                scheduleClearVerified(id)
            }
        case .skipped:
            // The gate was busy — that is not a verdict on the model, so it must NOT be quarantined:
            // marking it failed blamed a working model for losing a race and persisted that across
            // relaunch. Release the engine the load just brought in unless it is the one actually in
            // use; `activeId` alone is not proof of that, since it can still name a quarantined model
            // when no usable replacement exists.
            if !(id == set.activeId && set.isUsable(id)) { await evictEngine(id) }
            if !isLaunchRetest {
                errors[id] = "The model test couldn’t run. Try again when dictation is idle."
            }
        }
        releaseModelOperation(id)
        refreshSizes()
        rebuild()
        return result
    }

    private func evictAfterFailedVerification(_ id: String) async {
        await Task { [evictEngine, failedEvictionDeadlineSeconds] in
            let eviction = Task { await evictEngine(id) }
            _ = try? await runWithDeadline(seconds: failedEvictionDeadlineSeconds) { await eviction.value }
        }.value
    }

    private func scheduleClearVerified(_ id: String) {
        Task {
            try? await Task.sleep(for: .seconds(4))
            verifiedOk.remove(id)
            rebuild()
        }
    }

    func requestDelete(_ id: String) {
        guard !deleting.contains(id) else { return }
        switch set.deletionConsequence(id) {
        case .notDeletable, .notInstalled:
            return
        case .routine:
            pendingDeleteLeavesNoEngine = false
            pendingDeleteId = id
        case .confirmActive:
            pendingDeleteLeavesNoEngine = false
            pendingDeleteId = id
        case .confirmLeavesNoUsableEngine:
            pendingDeleteLeavesNoEngine = true
            pendingDeleteId = id
        }
    }

    func confirmDelete() {
        guard let id = pendingDeleteId, deleteBlockReason(for: id) == nil else { return }
        pendingDeleteId = nil
        performDelete(id)
    }

    func cancelDelete() {
        pendingDeleteId = nil
        pendingDeleteLeavesNoEngine = false
    }

    private func performDelete(_ id: String) {
        // Claims the same guard as install/test: deleting evicts the engine and removes its files, so
        // running it against a model whose verification is still in flight pulls the weights out from
        // under that verification.
        guard deleteBlockReason(for: id) == nil else { return }
        guard !verifying.contains(id), downloading[id] == nil, claimModelOperation(id) else {
            errors[id] = "This model is busy. Try again when its current operation finishes."
            rebuild()
            return
        }
        deleting.insert(id)
        errors[id] = nil
        rebuild()
        Task {
            await evictEngine(id)
            await waitUntilIdle()
            guard deleteBlockReason(for: id) == nil else {
                deleting.remove(id)
                releaseModelOperation(id)
                rebuild()
                return
            }
            let wasActive = set.activeId == id
            var markerRemoved = false
            do {
                try markRemoved(id)
                markerRemoved = true
                try await removeFiles(id)
            } catch {
                if markerRemoved {
                    try? markInstalled(id)
                    markFailed(id)
                    set.markFailed(id)
                }
                deleting.remove(id)
                errors[id] = "Couldn’t remove this model. Try again."
                releaseModelOperation(id)
                if wasActive && set.activeId != id { onActiveChange(set.activeId) }
                rebuild()
                return
            }
            clearFailed(id)
            set.delete(id)
            deleting.remove(id)
            releaseModelOperation(id)
            if wasActive { onActiveChange(set.activeId) }
            refreshSizes()
            rebuild()
        }
    }

    private func waitUntilIdle() async {
        await withCheckedContinuation { continuation in
            deferWhileBusy { continuation.resume() }
        }
    }

    private func rebuild() {
        rows = set.catalog.map(makeRow)
    }

    // Rebuild only the changed row: a download-progress tick fires many times/sec, and reconstructing
    // every row + re-statting model dirs each time was needless churn.
    private func updateRow(_ id: String) {
        guard let info = SpeechModelCatalog.all.first(where: { $0.id == id }),
              let index = rows.firstIndex(where: { $0.id == id }) else { rebuild(); return }
        rows[index] = makeRow(info)
    }

    private static func failedMessage(systemManaged: Bool) -> String {
        systemManaged
            ? "This model can’t be used until it passes its self-test. Try testing it again."
            : "This model can’t be used until it passes its self-test. Test it again, or reinstall it if it stays broken."
    }

    private func makeRow(_ info: SpeechModelInfo) -> Row {
        let failed = set.isFailed(info.id)
        // Failed models are quarantined (not usable) but stay on disk — size them too so the row can show
        // what deleting would reclaim.
        let onDisk = !info.systemManaged && (set.isUsable(info.id) || failed) && downloading[info.id] == nil
        return Row(
            info: info,
            isActive: set.activeId == info.id,
            isUsable: set.isUsable(info.id),
            downloadFraction: deleting.contains(info.id) ? 0 : downloading[info.id]?.fraction,
            downloadPhase: deleting.contains(info.id) ? "Removing…" : downloading[info.id]?.phase,
            verifying: verifying.contains(info.id),
            verificationFailed: failed,
            testPassed: verifiedOk.contains(info.id),
            errorText: errors[info.id] ?? (failed ? Self.failedMessage(systemManaged: info.systemManaged) : nil),
            installedBytes: onDisk ? installedSizes[info.id] : nil,
            recognitionBiasOn: stt.recognitionBiasEnabled(for: info),
            operationInFlight: modelOperationOwner != nil)
    }
}
