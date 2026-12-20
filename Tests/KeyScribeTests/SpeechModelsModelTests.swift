import Testing
import XCTest
@testable import KeyScribeApp
import KeyScribeKit

@MainActor
final class SpeechModelsModelTests: XCTestCase {
    private final class Recorder {
        struct Failure: Error {}

        var deferred: [() -> Void] = []
        var evicted: [String] = []
        var removed: [String] = []
        var markedInstalled: [String] = []
        var markedRemoved: [String] = []
        var markedFailed: [String] = []
        var clearedFailed: [String] = []
        var activeChanges: [String] = []
        var removeShouldFail = false
        var markInstalledShouldFail = false
        var markRemovedShouldFail = false
    }

    private func makeModel(
        recorder: Recorder,
        onActiveChange: ((String) -> Void)? = nil,
        verifyResult: ModelVerificationResult = .skipped,
        verify: ((String) async -> ModelVerificationResult)? = nil,
        activeId: String = "parakeet-tdt-ctc-110m",
        installedIds: Set<String> = ["parakeet-tdt-ctc-110m", "parakeet"],
        initialFailedIds: Set<String>? = nil,
        replacedActiveId: String? = nil,
        deferWhileBusy: ((@escaping () -> Void) -> Void)? = nil,
        evict: ((String) async -> Void)? = nil,
        failedEvictionDeadlineSeconds: Double = 30,
        modelStatus: @escaping (String) async -> String? = { _ in nil },
        download: @escaping (String, @escaping @Sendable (ModelLoadProgress) -> Void) async throws -> Void = { _, _ in },
        installIncomplete: @escaping (String) -> Bool = { _ in false }
    ) -> SpeechModelsModel {
        SpeechModelsModel(
            activeId: activeId,
            stt: Settings.defaults.stt,
            download: download,
            verify: verify ?? { _ in verifyResult },
            evictEngine: { id in
                recorder.evicted.append(id)
                await evict?(id)
            },
            onActiveChange: onActiveChange ?? { recorder.activeChanges.append($0) },
            onDictionaryMatchingChange: { _ in },
            deferWhileBusy: deferWhileBusy ?? { $0() },
            initialInstalledIds: installedIds,
            initialFailedIds: initialFailedIds,
            replacedActiveId: replacedActiveId,
            removeFiles: {
                recorder.removed.append($0)
                if recorder.removeShouldFail { throw Recorder.Failure() }
            },
            markInstalled: {
                recorder.markedInstalled.append($0)
                if recorder.markInstalledShouldFail { throw Recorder.Failure() }
            },
            markRemoved: {
                recorder.markedRemoved.append($0)
                if recorder.markRemovedShouldFail { throw Recorder.Failure() }
            },
            markFailed: { recorder.markedFailed.append($0) },
            clearFailed: { recorder.clearedFailed.append($0) },
            installIncomplete: installIncomplete,
            modelStatus: modelStatus,
            failedEvictionDeadlineSeconds: failedEvictionDeadlineSeconds)
    }

    func testLaunchRetestsChangedRoutesInOrderAfterAnInFlightTest() async {
        let recorder = Recorder()
        let cohere = "cohere-transcribe-2"
        let parakeet = "parakeet"
        let blocker = "parakeet-tdt-ctc-110m"
        let finishBlocker = Signal("finish blocker") { message, _ in XCTFail(message) }
        let finishFirstRetest = Signal("finish first retest") { message, _ in XCTFail(message) }
        var calls: [String] = []
        let model = makeModel(
            recorder: recorder,
            verify: { id in
                calls.append(id)
                switch id {
                case blocker:
                    await finishBlocker.wait()
                    return .skipped
                case parakeet:
                    await finishFirstRetest.wait()
                    return .passed
                default:
                    return .failed
                }
            },
            installedIds: [blocker, parakeet, cohere], initialFailedIds: [parakeet, cohere])
        model.test(blocker)
        let blockerStarted = await waitFor { calls == [blocker] }
        XCTAssertTrue(blockerStarted)
        let launchStarted = Signal("launch re-tests started") { message, _ in XCTFail(message) }
        let retests = Task {
            await model.retestChangedRoutes(recordedRoutes: {
                launchStarted.fire()
                return [parakeet: 2]
            })
        }
        await launchStarted.wait()
        XCTAssertEqual(model.modelOperationOwner, blocker)
        finishBlocker.fire()
        let firstStarted = await waitFor { calls.count >= 2 }
        XCTAssertTrue(firstStarted)
        XCTAssertEqual(calls, [blocker, parakeet])
        XCTAssertEqual(model.modelOperationOwner, parakeet)
        finishFirstRetest.fire()
        await retests.value
        XCTAssertEqual(calls, [blocker, parakeet, cohere])
        XCTAssertEqual(recorder.clearedFailed, [parakeet])
        XCTAssertEqual(recorder.markedFailed, [cohere])
        XCTAssertTrue(model.isEngineUsable(parakeet))
        XCTAssertFalse(model.isEngineUsable(cohere))
        XCTAssertTrue(recorder.activeChanges.isEmpty)
    }

    func testSkippedLaunchRetestWaitsForIdleWithoutShowingAnError() async {
        let recorder = Recorder()
        let id = "cohere-transcribe-2"
        var attempts = 0
        let model = makeModel(
            recorder: recorder,
            verify: { _ in
                attempts += 1
                return attempts == 1 ? .skipped : .passed
            },
            installedIds: [id], initialFailedIds: [id],
            deferWhileBusy: { recorder.deferred.append($0) })
        let quarantineMessage = model.rows.first { $0.id == id }?.errorText
        let retests = Task { await model.retestChangedRoutes(recordedRoutes: { [:] }) }
        let deferred = await waitFor { !recorder.deferred.isEmpty }
        XCTAssertTrue(deferred)
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(model.rows.first { $0.id == id }?.errorText, quarantineMessage)
        XCTAssertNil(model.modelOperationOwner)
        if deferred { recorder.deferred.removeFirst()() }
        await retests.value
        XCTAssertEqual(attempts, 2)
        XCTAssertTrue(model.isEngineUsable(id))
        XCTAssertNil(model.rows.first { $0.id == id }?.errorText)
    }

    func testModelStatusIsPublishedForTheEngineThatReportsOne() async {
        let model = makeModel(recorder: Recorder(), modelStatus: { $0 == "parakeet" ? "Using Parakeet" : nil })
        await model.refreshModelStatuses()
        XCTAssertEqual(model.modelStatuses, ["parakeet": "Using Parakeet"])
    }

    func testNoModelStatusWhenNoEngineReportsOne() async {
        let model = makeModel(recorder: Recorder())
        await model.refreshModelStatuses()
        XCTAssertEqual(model.modelStatuses, [:])
    }

    func testRetiredActiveModelNoticeNamesTheReplacementUntilAModelIsSelected() {
        let model = makeModel(recorder: Recorder(), activeId: "parakeet", replacedActiveId: "moonshine-base-en")
        XCTAssertEqual(
            model.activeNotice,
            "Moonshine Base (English) is no longer included in \(Branding.appName). Now using Parakeet TDT v3.")
        model.select("parakeet-tdt-ctc-110m")
        XCTAssertNil(model.activeNotice)
    }

    func testRetiredActiveModelWithNothingUsableAsksForADownload() {
        let model = makeModel(
            recorder: Recorder(), activeId: "parakeet", installedIds: [], replacedActiveId: "moonshine-base-en")
        XCTAssertEqual(
            model.activeNotice,
            "Moonshine Base (English) is no longer included in \(Branding.appName). Download a model to keep dictating.")
    }

    func testRetiredActiveModelNoticeFollowsASuccessfulReplacementDownload() async {
        let model = makeModel(
            recorder: Recorder(), verifyResult: .passed, activeId: "parakeet", installedIds: [],
            replacedActiveId: "moonshine-base-en")

        model.startDownload("parakeet")
        await waitUntil({ model.rows.first { $0.id == "parakeet" }?.isUsable == true }, "replacement installed")

        XCTAssertEqual(
            model.activeNotice,
            "Moonshine Base (English) is no longer included in \(Branding.appName). Now using Parakeet TDT v3.")
    }

    func testRetiredActiveModelNoticeNamesTheFallbackWhenTheReplacementFails() async {
        let recorder = Recorder()
        let model = makeModel(
            recorder: recorder, verifyResult: .failed, activeId: "parakeet", replacedActiveId: "moonshine-base-en")

        model.test("parakeet")
        await settleTasks(model)

        XCTAssertEqual(recorder.activeChanges.last, "parakeet-tdt-ctc-110m")
        XCTAssertEqual(
            model.activeNotice,
            "Moonshine Base (English) is no longer included in \(Branding.appName). Now using Parakeet TDT-CTC 110M.")
    }

    func testNoNoticeOnceTheReplacementIsSaved() {
        XCTAssertNil(makeModel(recorder: Recorder(), activeId: "parakeet").activeNotice)
    }

    func testAppleSpeechOutsideTheMacsLanguageHandsTheActiveSlotToADownloadedModel() {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, activeId: "apple", installedIds: ["parakeet-tdt-ctc-110m"])

        model.refreshCatalog(EngineRegistry.availableCatalog.filter { $0.id != "apple" })

        XCTAssertFalse(model.rows.contains { $0.id == "apple" })
        XCTAssertFalse(model.isEngineUsable("apple"))
        XCTAssertEqual(recorder.activeChanges, ["parakeet-tdt-ctc-110m"])
        XCTAssertTrue(model.activeEngineUsable)
        XCTAssertEqual(model.activeNotice, "Apple Speech isn’t available on this Mac. Now using Parakeet TDT-CTC 110M.")
    }

    func testAppleSpeechOutsideTheMacsLanguageWithNothingDownloadedAsksForADownload() {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, activeId: "apple", installedIds: [])

        model.refreshCatalog(EngineRegistry.availableCatalog.filter { $0.id != "apple" })

        XCTAssertFalse(model.isEngineUsable("apple"))
        XCTAssertEqual(recorder.activeChanges, [SpeechModelCatalog.defaultEnglishId])
        XCTAssertFalse(model.activeEngineUsable)
        XCTAssertEqual(model.activeNotice, "Apple Speech isn’t available on this Mac. Download a model to keep dictating.")
    }

    func testSavedModelThisMacCannotRunIsNamedAsUnavailable() {
        XCTAssertEqual(
            SpeechModelChoiceCopy.replacedActiveNotice(
                replacedId: "apple", replacementName: "Parakeet TDT v3", replacementUsable: true),
            "Apple Speech isn’t available on this Mac. Now using Parakeet TDT v3.")
    }

    // Holds a download open without a wall-clock sleep, and fails it on release. A 60 s sleep outlived the
    // test, kept the model alive, and on completion would reach VADModel.ensureInBackground — a real
    // download firing during unrelated tests. Releasing with an error takes the failure path instead, which
    // never touches VAD.
    private final class DownloadGate: @unchecked Sendable {
        struct Released: Error {}
        private let held = DispatchSemaphore(value: 0)
        func hold() async throws {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                Thread.detachNewThread { [held] in
                    // Bounded for the same reason waitUntil below is: a release that never arrives must
                    // fail THIS test, not park a thread and wedge the whole run with no result for any test.
                    if held.wait(timeout: .now() + 10) == .timedOut {
                        XCTFail("DownloadGate was never released")
                    }
                    c.resume()
                }
            }
            throw Released()
        }
        func release() { held.signal() }
    }

    private func settleTasks(_ model: SpeechModelsModel) async {
        await waitFor { model.modelOperationOwner == nil && !model.rows.contains { $0.operationInFlight } }
    }

    // Yielding a fixed number of times does not guarantee a native waiter resumed and its task unwound.
    // Bounded so a regression FAILS here instead of hanging the suite.
    private func waitUntil(
        _ condition: () -> Bool, _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) async {
        if await waitFor({ condition() }) { return }
        XCTFail("timed out waiting for \(message)", file: file, line: line)
    }

    private func row(_ id: String, in model: SpeechModelsModel) throws -> SpeechModelsModel.Row {
        try XCTUnwrap(model.rows.first { $0.id == id })
    }

    func testPickingLocalClearsCloudButChangingBackupKeepsIt() async throws {
        var stt = Settings.defaults.stt
        stt.engine = "parakeet"
        let cloud = CloudSpeechChoice(connection: "speech", model: "gpt-transcribe")
        stt.cloud = cloud
        let model = makeModel(recorder: Recorder(), activeId: "parakeet")
        AppDelegate.wireSpeechSelection(model, select: AppDelegate.speechEngineSelection(read: { stt }, apply: { stt = $0 }))
        model.requestDelete("parakeet")
        model.confirmDelete()
        await waitUntil({ stt.engine != "parakeet" }, "backup moved")
        XCTAssertEqual(stt.engine, try XCTUnwrap(model.rows.first { $0.isActive }).id)
        XCTAssertEqual(stt.cloud, cloud)
        model.select(stt.engine)
        XCTAssertNil(stt.cloud)
        XCTAssertEqual(stt.cloudModels, [cloud])
    }

    func testDeleteDefersFileRemovalUntilIdleHookRuns() async throws {
        let recorder = Recorder()
        let model = makeModel(
            recorder: recorder,
            deferWhileBusy: { recorder.deferred.append($0) })

        model.requestDelete("parakeet")
        XCTAssertEqual(model.pendingDeleteId, "parakeet")
        model.confirmDelete()
        await waitUntil({ recorder.deferred.count == 1 }, "removal deferred")

        XCTAssertEqual(recorder.evicted, ["parakeet"])
        XCTAssertEqual(recorder.markedRemoved, [])
        XCTAssertEqual(recorder.removed, [])
        XCTAssertEqual(recorder.deferred.count, 1)
        XCTAssertTrue(try row("parakeet", in: model).isUsable)
        XCTAssertEqual(try row("parakeet", in: model).downloadPhase, "Removing…")

        recorder.deferred[0]()
        await waitUntil({ recorder.markedRemoved == ["parakeet"] && (try? self.row("parakeet", in: model).isUsable) == false }, "files removed")

        XCTAssertEqual(recorder.removed, ["parakeet"])
        XCTAssertEqual(recorder.markedRemoved, ["parakeet"])
        XCTAssertFalse(try row("parakeet", in: model).isUsable)
    }

    // Partial weights must be wiped so a retry starts clean and the model never becomes an "on disk but
    // not installed" phantom with no delete affordance.
    func testFailedDownloadWipesPartialFiles() async throws {
        struct Boom: Error {}
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, download: { _, _ in throw Boom() })

        model.startDownload("whisper")   // a real, not-yet-installed catalog id
        await settleTasks(model)

        XCTAssertEqual(recorder.removed, ["whisper"])
        XCTAssertNotNil(try row("whisper", in: model).errorText)
        XCTAssertEqual(recorder.markedInstalled, [])   // never marked installed
    }

    func testFailedDownloadKeepsAlreadyInstalledModel() async throws {
        struct Boom: Error {}
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, download: { _, _ in throw Boom() })

        model.startDownload("parakeet")   // already in initialInstalledIds
        await settleTasks(model)

        XCTAssertEqual(recorder.removed, [])   // guarded: installed models are preserved
    }

    func testCancellingInactiveDeletionPreservesTheModel() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder)
        model.requestDelete("parakeet")
        model.cancelDelete()
        await settleTasks(model)
        XCTAssertTrue(try row("parakeet", in: model).isUsable)
        XCTAssertTrue(recorder.removed.isEmpty)
        XCTAssertTrue(recorder.evicted.isEmpty)
    }

    func testPassingSelfTestEvictsAnInactiveEngine() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, verifyResult: .passed)

        model.test("parakeet")
        await settleTasks(model)

        XCTAssertEqual(recorder.evicted, ["parakeet"])
        XCTAssertTrue(try row("parakeet", in: model).testPassed)
        XCTAssertFalse(try row("parakeet", in: model).verificationFailed)
    }

    func testPassingSelfTestKeepsTheActiveEngineResident() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, verifyResult: .passed)

        model.test("parakeet-tdt-ctc-110m")   // the active engine
        await settleTasks(model)

        XCTAssertEqual(recorder.evicted, [])
    }

    func testTestingAnIncompleteInstallDownloadsItInsteadOfQuarantiningIt() async throws {
        let recorder = Recorder()
        var downloads: [String] = []
        let model = makeModel(
            recorder: recorder, verifyResult: .passed, activeId: "parakeet",
            download: { id, _ in downloads.append(id) }, installIncomplete: { $0 == "parakeet" })

        model.test("parakeet")
        await settleTasks(model)

        XCTAssertEqual(downloads, ["parakeet"])
        XCTAssertEqual(recorder.markedFailed, [])
        XCTAssertEqual(recorder.removed, [])
        XCTAssertEqual(recorder.activeChanges, [])
    }

    func testFailedSelfTestQuarantinesButKeepsFiles() async throws {
        let recorder = Recorder()
        let finishEviction = Signal("finish eviction") { message, _ in XCTFail(message) }
        defer { finishEviction.fire() }
        let model = makeModel(
            recorder: recorder,
            verifyResult: .failed,
            deferWhileBusy: { recorder.deferred.append($0) },
            evict: { _ in await finishEviction.wait() },
            failedEvictionDeadlineSeconds: 120)

        model.test("parakeet")
        await waitUntil({ !recorder.evicted.isEmpty }, "failed engine eviction to start")
        XCTAssertEqual(model.modelOperationOwner, "parakeet")
        finishEviction.fire()
        await settleTasks(model)
        XCTAssertNil(model.modelOperationOwner)

        XCTAssertEqual(recorder.markedFailed, ["parakeet"])
        XCTAssertEqual(recorder.evicted, ["parakeet"])
        XCTAssertEqual(recorder.removed, [])
        XCTAssertEqual(recorder.markedRemoved, [])
        XCTAssertFalse(try row("parakeet", in: model).isUsable)
        XCTAssertTrue(try row("parakeet", in: model).verificationFailed)
        XCTAssertNotNil(try row("parakeet", in: model).errorText)
    }

    func testFailedVerificationReleasesTheGuardWhenEvictionRunsPastItsDeadline() async {
        let recorder = Recorder()
        let finishEviction = Signal("finish eviction") { message, _ in XCTFail(message) }
        defer { finishEviction.fire() }
        var settled = false
        let model = makeModel(
            recorder: recorder,
            verifyResult: .failed,
            evict: { _ in
                await finishEviction.wait()
                settled = true
            },
            failedEvictionDeadlineSeconds: 0.02)

        model.test("parakeet")
        await waitUntil({ !recorder.evicted.isEmpty }, "failed engine eviction to start")
        await settleTasks(model)
        XCTAssertNil(model.modelOperationOwner)
        XCTAssertFalse(settled)

        finishEviction.fire()
        await waitUntil({ settled }, "background eviction to settle")
    }

    func testFailingTheActiveModelHandsOffToAUsableEngine() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, verifyResult: .failed, activeId: "parakeet")

        model.test("parakeet")   // the active engine
        await settleTasks(model)

        XCTAssertEqual(recorder.markedFailed, ["parakeet"])
        XCTAssertFalse(recorder.activeChanges.isEmpty)
        XCTAssertNotEqual(recorder.activeChanges.last, "parakeet")
        XCTAssertFalse(try row("parakeet", in: model).isUsable)
    }

    func testPersistedFailureHydratesIntoRow() throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, initialFailedIds: ["parakeet"])

        XCTAssertTrue(try row("parakeet", in: model).verificationFailed)
        XCTAssertFalse(try row("parakeet", in: model).isUsable)
        XCTAssertNotNil(try row("parakeet", in: model).errorText)
    }

    func testHasFailedModelHydratesFromPersistedFailure() {
        let recorder = Recorder()
        XCTAssertFalse(makeModel(recorder: recorder).hasFailedModel)
        XCTAssertTrue(makeModel(recorder: recorder, initialFailedIds: ["parakeet"]).hasFailedModel)
    }

    func testHasFailedModelFlipsLiveOnAFailingTest() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, verifyResult: .failed)
        XCTAssertFalse(model.hasFailedModel)

        model.test("parakeet")
        await settleTasks(model)

        XCTAssertTrue(model.hasFailedModel)
    }

    func testHasFailedModelClearsWhenTheOnlyFailurePasses() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, verifyResult: .passed, initialFailedIds: ["parakeet"])
        XCTAssertTrue(model.hasFailedModel)

        model.test("parakeet")
        await settleTasks(model)

        XCTAssertFalse(model.hasFailedModel)
    }

    func testPassingReTestClearsPersistedFailure() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, verifyResult: .passed, initialFailedIds: ["parakeet"])

        model.test("parakeet")
        await settleTasks(model)

        XCTAssertEqual(recorder.clearedFailed, ["parakeet"])
        XCTAssertTrue(try row("parakeet", in: model).isUsable)
        XCTAssertFalse(try row("parakeet", in: model).verificationFailed)
    }

    func testSkippedSelfTestKeepsAQuarantinedModelQuarantined() async throws {
        let recorder = Recorder()
        let model = makeModel(
            recorder: recorder, verifyResult: .skipped, initialFailedIds: ["parakeet"])

        model.test("parakeet")
        await settleTasks(model)

        XCTAssertTrue(try row("parakeet", in: model).verificationFailed)
        XCTAssertFalse(try row("parakeet", in: model).isUsable)
        XCTAssertEqual(recorder.clearedFailed, [])
        XCTAssertEqual(recorder.markedInstalled, [])
        XCTAssertNotNil(try row("parakeet", in: model).errorText)
    }

    // A skipped self-test means "the gate was busy", not "this model is broken". Quarantining it here
    // blamed a working model for losing a race with a dictation, and the row then stayed failed across
    // relaunch. It must stay retryable, and the engine the download just loaded must not stay resident.
    func testSkippedPostDownloadVerificationLeavesTheModelRetryableAndEvictsIt() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, verifyResult: .skipped)

        model.startDownload("whisper")
        await settleTasks(model)

        XCTAssertEqual(recorder.markedInstalled, [])
        XCTAssertEqual(recorder.markedFailed, [])
        XCTAssertFalse(try row("whisper", in: model).verificationFailed)
        XCTAssertEqual(recorder.evicted, ["whisper"])
        XCTAssertNotNil(try row("whisper", in: model).errorText)
    }

    // Eviction keys off usable STATE, not identity: activeId can still point at a quarantined model when
    // no replacement exists, and retaining that engine strands multiple GB.
    func testSkippedSelfTestKeepsTheActiveUsableEngineResident() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, verifyResult: .skipped, activeId: "parakeet")

        model.test("parakeet")
        await settleTasks(model)

        XCTAssertEqual(recorder.evicted, [])
    }

    func testSkippedSelfTestEvictsAnActiveButQuarantinedEngine() async throws {
        let recorder = Recorder()
        let model = makeModel(
            recorder: recorder, verifyResult: .skipped,
            activeId: "parakeet", initialFailedIds: ["parakeet"])

        model.test("parakeet")
        await settleTasks(model)

        XCTAssertEqual(recorder.evicted, ["parakeet"])
    }

    // Two large engines loading at once is several GB of avoidable concurrent residency, so only one
    // memory-heavy model operation runs at a time. Enforced in the model, not just by disabling buttons.
    func testASecondInstallIsRefusedWhileOneIsStillLoading() async throws {
        let recorder = Recorder()
        let gate = DownloadGate()
        defer { gate.release() }
        let model = makeModel(recorder: recorder, download: { _, _ in try await gate.hold() })

        model.startDownload("whisper")
        await waitFor { (try? self.row("whisper", in: model))?.downloadFraction != nil }
        model.startDownload("qwen3-asr-1.7b")
        await waitFor { (try? self.row("qwen3-asr-1.7b", in: model))?.errorText != nil }

        XCTAssertNotNil(try row("whisper", in: model).downloadFraction)
        XCTAssertNil(try row("qwen3-asr-1.7b", in: model).downloadFraction)
        XCTAssertNotNil(try row("qwen3-asr-1.7b", in: model).errorText)

        gate.release()
        await waitUntil({ (try? self.row("whisper", in: model).downloadFraction) == nil },
                        "the held download to unwind")
    }

    func testTheInstallGuardIsReleasedAfterAFailedDownload() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, download: { _, _ in throw Recorder.Failure() })

        model.startDownload("whisper")
        await settleTasks(model)
        model.startDownload("qwen3-asr-1.7b")
        await settleTasks(model)

        XCTAssertEqual(recorder.removed, ["whisper", "qwen3-asr-1.7b"])
    }

    func testTheInstallGuardIsReleasedAfterVerification() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, verifyResult: .passed)

        model.startDownload("whisper")
        await settleTasks(model)
        model.startDownload("qwen3-asr-1.7b")
        await settleTasks(model)

        XCTAssertEqual(recorder.markedInstalled, ["whisper", "qwen3-asr-1.7b"])
    }

    // The marker write can fail after a PASS. That path returns early, so it has to hand the guard back or
    // every other model's install stays blocked until relaunch.
    func testTheInstallGuardIsReleasedWhenTheMarkerWriteFailsAfterAPass() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, verifyResult: .passed)
        recorder.markInstalledShouldFail = true

        model.startDownload("whisper")
        await settleTasks(model)
        recorder.markInstalledShouldFail = false
        model.startDownload("qwen3-asr-1.7b")
        await settleTasks(model)

        XCTAssertTrue(recorder.markedInstalled.contains("qwen3-asr-1.7b"))
    }

    // Delete evicts the engine and removes its weights, so it must not run against a model that is still
    // being verified — nor while another model holds the operation guard.
    func testDeleteIsRefusedWhileAnotherModelOperationHoldsTheGuard() async throws {
        let recorder = Recorder()
        let gate = DownloadGate()
        defer { gate.release() }
        let model = makeModel(recorder: recorder, download: { _, _ in try await gate.hold() })

        model.startDownload("whisper")
        await waitFor { (try? self.row("whisper", in: model))?.downloadFraction != nil }
        model.requestDelete("parakeet")
        model.confirmDelete()
        await waitFor { (try? self.row("parakeet", in: model))?.errorText != nil }

        XCTAssertEqual(recorder.removed, [])
        XCTAssertNotNil(try row("whisper", in: model).downloadFraction)

        gate.release()
        // Not `recorder.removed`: removeFiles completes BEFORE the task clears `downloading` and releases
        // the operation guard, so that condition can be true while the task is still unwinding.
        await waitUntil({ (try? self.row("whisper", in: model).downloadFraction) == nil },
                        "the held download to unwind")
    }

    // reinstall() deletes and then hands off to startDownload. It must carry the guard across that
    // internal transition, or it blocks its own follow-up download.
    func testReinstallRetainsTheGuardAcrossItsOwnDownloadHandoff() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, verifyResult: .passed)

        model.reinstall("parakeet")
        await settleTasks(model)

        XCTAssertEqual(recorder.removed, ["parakeet"])
        XCTAssertEqual(recorder.markedInstalled, ["parakeet"])
        XCTAssertNil(try row("parakeet", in: model).errorText)
    }

    func testFailedPostDownloadVerificationKeepsQuarantinedInstallRecoverable() async throws {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, verifyResult: .failed)

        model.startDownload("whisper")
        await settleTasks(model)

        XCTAssertEqual(recorder.markedInstalled, ["whisper"])
        XCTAssertTrue(try row("whisper", in: model).verificationFailed)
        XCTAssertFalse(try row("whisper", in: model).isUsable)
    }

    func testFailedDownloadReportsPartialFileCleanupFailure() async throws {
        struct Boom: Error {}
        let recorder = Recorder()
        recorder.removeShouldFail = true
        let model = makeModel(recorder: recorder, download: { _, _ in throw Boom() })

        model.startDownload("whisper")
        await settleTasks(model)

        XCTAssertEqual(
            try row("whisper", in: model).errorText,
            "Download failed, and partial model files couldn’t be removed. Try again.")
    }

    func testLateProgressAfterDownloadCompletionIsIgnored() async throws {
        final class ProgressBox: @unchecked Sendable {
            var callback: (@Sendable (ModelLoadProgress) -> Void)?
        }
        let recorder = Recorder()
        let progress = ProgressBox()
        let model = makeModel(
            recorder: recorder,
            verifyResult: .passed,
            download: { _, callback in progress.callback = callback })

        model.startDownload("whisper")
        await settleTasks(model)
        progress.callback?(ModelLoadProgress(phase: "Downloading…", fraction: 0.5))
        await waitFor(within: .milliseconds(200)) { false }

        XCTAssertNil(try row("whisper", in: model).downloadFraction)
        XCTAssertTrue(try row("whisper", in: model).isUsable)
    }

    func testPartialDeleteFailureQuarantinesModelAndKeepsItRetryable() async throws {
        let recorder = Recorder()
        recorder.removeShouldFail = true
        let model = makeModel(recorder: recorder)

        model.requestDelete("parakeet")
        model.confirmDelete()
        await settleTasks(model)

        XCTAssertFalse(try row("parakeet", in: model).isUsable)
        XCTAssertTrue(try row("parakeet", in: model).verificationFailed)
        XCTAssertNotNil(try row("parakeet", in: model).errorText)
        XCTAssertEqual(recorder.markedRemoved, ["parakeet"])
        XCTAssertEqual(recorder.markedInstalled, ["parakeet"])
        XCTAssertEqual(recorder.markedFailed, ["parakeet"])
        model.reinstall("parakeet")
        await settleTasks(model)
        XCTAssertEqual(recorder.removed, ["parakeet", "parakeet"])
    }

    func testMarkerFailureDoesNotReportDeletionAsSuccessful() async throws {
        let recorder = Recorder()
        recorder.markRemovedShouldFail = true
        let model = makeModel(recorder: recorder)

        model.requestDelete("parakeet")
        model.confirmDelete()
        await settleTasks(model)

        XCTAssertTrue(try row("parakeet", in: model).isUsable)
        XCTAssertNotNil(try row("parakeet", in: model).errorText)
        XCTAssertEqual(recorder.removed, [])
    }

    func testDeletingActiveModelBlocksNewDictationAdmission() async {
        let recorder = Recorder()
        let model = makeModel(
            recorder: recorder,
            activeId: "parakeet",
            deferWhileBusy: { recorder.deferred.append($0) })

        model.requestDelete("parakeet")
        model.confirmDelete()

        XCTAssertFalse(model.activeEngineUsable)
    }

    func testDeletingModelCannotBeSelectedBeforeIdleDeletionRuns() async throws {
        let recorder = Recorder()
        let model = makeModel(
            recorder: recorder,
            deferWhileBusy: { recorder.deferred.append($0) })

        model.requestDelete("parakeet")
        model.confirmDelete()
        model.select("parakeet")
        model.syncActive("parakeet")

        XCTAssertEqual(recorder.activeChanges, [])
        XCTAssertFalse(try row("parakeet", in: model).isActive)
    }

    func testQuarantinedAdoptedInstallCannotRunAfterRelaunch() {
        XCTAssertFalse(
            InstalledEngineFilter.shouldRun(
                engineId: "whisper", installedIds: ["whisper"], failedIds: ["whisper"]))
    }

    // The two list sections partition by residency:
    // every usable model, including the always-usable system-managed Apple engine, is On This Mac;
    // everything else is Available to Download. Exhaustive and disjoint.
    func testRowsPartitionByResidency() {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder)

        let onMac = Set(model.onThisMacRows.map(\.id))
        XCTAssertTrue(onMac.contains("parakeet-tdt-ctc-110m"))
        XCTAssertTrue(onMac.contains("parakeet"))
        XCTAssertTrue(onMac.contains("apple"), "system-managed Apple engine is always On This Mac")
        XCTAssertTrue(model.onThisMacRows.allSatisfy(\.isUsable))
        XCTAssertTrue(model.availableRows.allSatisfy { !$0.isUsable })
        XCTAssertEqual(model.onThisMacRows.count + model.availableRows.count, model.rows.count)
        XCTAssertTrue(model.availableRows.contains { $0.id == "whisper" })
    }

    func testFailedModelStaysAvailableWithRecovery() {
        let recorder = Recorder()
        let model = makeModel(recorder: recorder, initialFailedIds: ["parakeet"])

        XCTAssertTrue(model.availableRows.contains { $0.id == "parakeet" })
        XCTAssertFalse(model.onThisMacRows.contains { $0.id == "parakeet" })
    }

    func testDictionaryNoteAppearsOnlyOnModelsThatUseTheDictionaryWhileRecognizing() {
        for info in SpeechModelCatalog.all {
            XCTAssertEqual(
                SpeechModelChoiceCopy.dictionaryNote(info),
                info.supportsRecognitionBias ? "Better with names and jargon you add to your dictionary" : nil,
                info.id)
        }
    }

    func testAccuracyCopyNamesEachBucket() {
        XCTAssertEqual(SpeechModelChoiceCopy.accuracy(.top), "Top accuracy")
        XCTAssertEqual(SpeechModelChoiceCopy.accuracy(.high), "High accuracy")
        XCTAssertEqual(SpeechModelChoiceCopy.accuracy(.good), "Good accuracy")
        XCTAssertEqual(SpeechModelChoiceCopy.accuracy(.lower), "Lower accuracy")
    }

    func testAccuracyLineCarriesTheDictionaryBenefitWhereItApplies() {
        XCTAssertEqual(
            SpeechModelChoiceCopy.accuracyLine(SpeechModelCatalog.entry(for: "whisper")!),
            "High accuracy · Better with names and jargon you add to your dictionary")
        XCTAssertEqual(SpeechModelChoiceCopy.accuracyLine(SpeechModelCatalog.entry(for: "parakeet-ultra")!), "High accuracy")
    }

    func testSpeedCopyNamesProcessingSpeed() {
        XCTAssertEqual(SpeechModelChoiceCopy.speed(.fastest), "Fastest processing")
        XCTAssertEqual(SpeechModelChoiceCopy.speed(.fast), "Fast processing")
        XCTAssertEqual(SpeechModelChoiceCopy.speed(.slower), "Slower processing")
    }

    func testSetupChoicesLeadWithAccuracy() {
        let ultra = SpeechModelCatalog.entry(for: "parakeet-ultra")!
        let v3 = SpeechModelCatalog.entry(for: "parakeet")!
        XCTAssertEqual(
            SpeechModelChoiceCopy.setupChoiceLabel(ultra),
            "Recommended: Parakeet Ultra — High accuracy · 25 languages · 630 MB")
        XCTAssertEqual(
            SpeechModelChoiceCopy.setupChoiceLabel(v3),
            "Parakeet TDT v3 — Good accuracy · 25 languages · 480 MB")
    }

    func testBuiltInSpeechIsAnOrdinarySetupChoiceThatStatesItsAccuracy() {
        let apple = SpeechModelCatalog.entry(for: "apple")!
        XCTAssertEqual(
            SpeechModelChoiceCopy.setupChoiceLabel(apple),
            "Apple Speech — Lower accuracy · Languages vary by Mac · built into macOS")
    }

    func testSetupPrimaryActionFollowsTheChosenModel() {
        XCTAssertEqual(
            SpeechModelChoiceCopy.setupPrimaryAction(SpeechModelCatalog.entry(for: "parakeet-ultra")!),
            "Download Recommended Model")
        XCTAssertEqual(
            SpeechModelChoiceCopy.setupPrimaryAction(SpeechModelCatalog.entry(for: "parakeet")!),
            "Download Parakeet TDT v3")
        XCTAssertEqual(
            SpeechModelChoiceCopy.setupPrimaryAction(SpeechModelCatalog.entry(for: "apple")!),
            "Use Apple Speech")
    }

    func testLegacyNoticePointsAtTheRecommendedModel() {
        let legacy = SpeechModelCatalog.all.first(where: \.isLegacy)!
        let recommended = SpeechModelCatalog.entry(for: SpeechModelCatalog.defaultEnglishId)!
        XCTAssertEqual(
            SpeechModelChoiceCopy.legacyNotice(for: legacy),
            "Being phased out. Switch to \(recommended.displayName), the recommended model.")
        XCTAssertNil(SpeechModelChoiceCopy.legacyNotice(for: recommended))
    }

    func testChoiceCopyExplainsTheRecommendedAndBuiltInOptions() {
        let recommended = SpeechModelCatalog.entry(for: SpeechModelCatalog.defaultEnglishId)!
        let formerDefault = SpeechModelCatalog.entry(for: "parakeet")!
        let builtIn = SpeechModelCatalog.entry(for: "apple")!

        XCTAssertEqual(
            SpeechModelChoiceCopy.bestFor(recommended),
            "Fast, accurate dictation for most people.")
        XCTAssertEqual(SpeechModelChoiceCopy.bestFor(formerDefault), formerDefault.summary)
        XCTAssertEqual(
            SpeechModelChoiceCopy.bestFor(builtIn),
            "No download and the fastest setup.")
        XCTAssertEqual(SpeechModelChoiceCopy.memoryUse(for: formerDefault), "Light memory use")
        XCTAssertEqual(
            SpeechModelChoiceCopy.memoryUse(for: SpeechModelCatalog.entry(for: "whisper")!),
            "Light memory use")
        XCTAssertEqual(
            SpeechModelChoiceCopy.memoryUse(for: SpeechModelCatalog.entry(for: "cohere-transcribe-2")!),
            "High memory use")
    }

    func testChoiceActionUsesOneDirectActionPerModel() {
        XCTAssertEqual(
            SpeechModelChoiceCopy.primaryAction(
                isActive: true, isUsable: true, isDownloading: false,
                isVerifying: false, verificationFailed: false),
            .current)
        XCTAssertEqual(
            SpeechModelChoiceCopy.primaryAction(
                isActive: false, isUsable: true, isDownloading: false,
                isVerifying: false, verificationFailed: false),
            .use)
        XCTAssertEqual(
            SpeechModelChoiceCopy.primaryAction(
                isActive: false, isUsable: false, isDownloading: false,
                isVerifying: false, verificationFailed: false),
            .download)
    }
}
