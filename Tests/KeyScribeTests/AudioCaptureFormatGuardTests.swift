import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

// A degenerate input format (0 ch / 0 Hz, an output-only device) must be rejected before installTap,
// which would otherwise raise an uncatchable NSException → SIGABRT.
struct AudioCaptureFormatGuardTests {
    @Test func zeroRateOrZeroChannelFormatIsRejected() {
        #expect(!AudioCapture.isUsableInputFormat(sampleRate: 0, channelCount: 0))
        #expect(!AudioCapture.isUsableInputFormat(sampleRate: 0, channelCount: 2))
        #expect(!AudioCapture.isUsableInputFormat(sampleRate: 16_000, channelCount: 0))
    }

    @Test func realInputFormatIsAccepted() {
        #expect(AudioCapture.isUsableInputFormat(sampleRate: 16_000, channelCount: 1))
        #expect(AudioCapture.isUsableInputFormat(sampleRate: 48_000, channelCount: 2))
    }
}

// The tail-drain backstop must not resume a drain that has already been superseded by a newer dictation —
// otherwise dictation N's stale 300 ms timer resumes dictation N+1's drain early and clips its final word.
struct TailDrainResumeArbitrationTests {
    @Test func currentBackstopResumes() {
        #expect(AudioCapture.shouldResumeDrain(backstopID: 7, currentDrainID: 7))
    }

    @Test func staleBackstopDoesNotResume() {
        #expect(!AudioCapture.shouldResumeDrain(backstopID: 7, currentDrainID: 8))
    }

    @Test func wildcardAlwaysResumes() {
        #expect(AudioCapture.shouldResumeDrain(backstopID: nil, currentDrainID: 8))
    }
}

struct CaptureReplacementUnitStartTests {
    @Test func currentActiveCaptureCanStartReplacementUnit() {
        #expect(AudioCapture.shouldStartReplacementUnit(
            generation: 4, currentGeneration: 4, captureActive: true))
    }

    @Test func staleGenerationCannotStartReplacementUnit() {
        #expect(!AudioCapture.shouldStartReplacementUnit(
            generation: 4, currentGeneration: 5, captureActive: true))
    }

    @Test func endedCaptureCannotStartReplacementUnit() {
        #expect(!AudioCapture.shouldStartReplacementUnit(
            generation: 4, currentGeneration: 4, captureActive: false))
    }

    @Test func aMomentarilyAbsentDeviceRetriesRatherThanLosingTheTake() {
        #expect(AudioCapture.midRecordingRestartDecision(
            attempts: 1, maxAttempts: 5, hasDevice: false) == .retryLater)
        #expect(AudioCapture.midRecordingRestartDecision(
            attempts: 5, maxAttempts: 5, hasDevice: false) == .retryLater)
    }

    @Test func anAvailableDeviceRestartsImmediately() {
        #expect(AudioCapture.midRecordingRestartDecision(
            attempts: 1, maxAttempts: 5, hasDevice: true) == .restart)
    }

    @Test func exhaustedRestartsReportTheCaptureLost() {
        #expect(AudioCapture.midRecordingRestartDecision(
            attempts: 6, maxAttempts: 5, hasDevice: true) == .captureLost)
        #expect(AudioCapture.midRecordingRestartDecision(
            attempts: 6, maxAttempts: 5, hasDevice: false) == .captureLost)
    }

    @Test func theMeterGoesStaleOnceBuffersStopArriving() {
        let timebase = mach_timebase_info(numer: 1, denom: 1)   // 1 tick == 1 ns
        let start: UInt64 = 1_000_000_000
        #expect(AudioCapture.meterIsFresh(
            nowTicks: start + 100_000_000, lastBufferTicks: start, timebase: timebase))
        #expect(!AudioCapture.meterIsFresh(
            nowTicks: start + 900_000_000, lastBufferTicks: start, timebase: timebase))
    }

    @Test func aClockThatDoesNotAdvanceIsTreatedAsFresh() {
        let timebase = mach_timebase_info(numer: 1, denom: 1)
        #expect(AudioCapture.meterIsFresh(nowTicks: 500, lastBufferTicks: 1_000, timebase: timebase))
    }

    @Test func staleRestartRetryDoesNotEnterNextCapture() {
        #expect(!AudioCapture.shouldRetryRestart(
            generation: 4, currentGeneration: 5, sameSession: false))
    }

    @Test func currentRestartRetryCanContinueSameCapture() {
        #expect(AudioCapture.shouldRetryRestart(
            generation: 4, currentGeneration: 4, sameSession: true))
    }

    @Test func oldUnitCannotWriteIntoNewCapture() {
        #expect(!AudioCapture.shouldAcceptRealtimeBuffer(
            capturing: true, producerGeneration: 5, unitGeneration: 4))
    }

    @Test func currentUnitCanWriteDuringCapture() {
        #expect(AudioCapture.shouldAcceptRealtimeBuffer(
            capturing: true, producerGeneration: 5, unitGeneration: 5))
    }
}

// A bring-up abandoned by its awaiter must supersede the in-flight arm (swap generation + discard) for BOTH
// ways it can happen: the watchdog timeout AND a cancel/release before capture went live. A cancel that only
// superseded on DeadlineExceeded strands a live hot mic + growing WAV until the next dictation.
struct BringUpAbortSupersedeTests {
    @Test func watchdogTimeoutSupersedes() {
        #expect(AudioCapture.bringUpAbortSupersedes(DeadlineExceeded()))
    }

    @Test func cancellationSupersedes() {
        #expect(AudioCapture.bringUpAbortSupersedes(CancellationError()))
    }

    @Test func aRealDeviceErrorDoesNotSupersede() {
        #expect(!AudioCapture.bringUpAbortSupersedes(AudioCaptureError.preferredInputFailed))
        #expect(!AudioCapture.bringUpAbortSupersedes(AudioCaptureError.formatUnavailable))
    }
}

struct CaptureUnitTeardownGuardTests {
    @Test func currentGenerationTearsDownUnit() {
        #expect(AudioCapture.shouldTeardownUnit(generation: 3, currentGeneration: 3, captureActive: false))
    }

    @Test func supersededGenerationSkipsTeardown() {
        #expect(!AudioCapture.shouldTeardownUnit(generation: 3, currentGeneration: 4, captureActive: false))
    }

    @Test func liveCaptureOnTheReusedUnitSkipsTeardown() {
        #expect(!AudioCapture.shouldTeardownUnit(generation: 3, currentGeneration: 3, captureActive: true))
    }

    @Test func teardownIsEnqueuedSynchronouslyAndLatchReleasesOnRun() async {
        final class Box: @unchecked Sendable { var enqueued = false; var ran = false }
        let box = Box()
        var captured: (@Sendable () -> Void)?
        let latch = AudioCapture.enqueueTeardown(
            { block in box.enqueued = true; captured = block }, teardown: { box.ran = true })
        #expect(box.enqueued)
        #expect(!box.ran)
        captured?()
        #expect(box.ran)
        await latch.wait()
    }

    @Test func bluetoothBoundUnitIsDisposedEvenIfTheCurrentDefaultChanged() {
        #expect(AudioCapture.teardownAction(boundDeviceIsBluetooth: true) == .dispose)
    }

    @Test func wiredBoundUnitIsStoppedForReuse() {
        #expect(AudioCapture.teardownAction(boundDeviceIsBluetooth: false) == .stop)
    }

    @Test func unknownBoundDeviceDisposesRatherThanHoldingAStaleUnit() {
        #expect(AudioCapture.teardownAction(boundDeviceIsBluetooth: nil) == .dispose)
    }
}

// Capture-device resolution: a present preferred device wins; else the system default; else nothing is
// available. `isPreferredPresent` drives the error policy — a failed PRESENT preferred device is surfaced
// (don't silently record from a different mic), while a default-follow failure is retried. The AUHAL binds
// whichever device this resolves to on its OWN CurrentDevice, so there is no system-default flip.
struct CaptureDeviceResolutionTests {
    private func resolve(_ map: [String: AudioDeviceID]) -> (String) -> AudioDeviceID? { { map[$0] } }

    @Test func noPreferredFollowsSystemDefault() {
        let target = AudioCapture.captureTarget(
            preferredUID: nil, resolvePreferred: resolve([:]), systemDefault: 5)
        #expect(target == .systemDefault(5))
        #expect(!target.isPreferredPresent)
        #expect(target.deviceID == 5)
    }

    @Test func emptyPreferredFollowsSystemDefault() {
        let target = AudioCapture.captureTarget(
            preferredUID: "", resolvePreferred: resolve(["": 9]), systemDefault: 5)
        #expect(target == .systemDefault(5))
    }

    @Test func presentPreferredWins() {
        let target = AudioCapture.captureTarget(
            preferredUID: "DeskMic", resolvePreferred: resolve(["DeskMic": 7]), systemDefault: 5)
        #expect(target == .preferred(7))
        #expect(target.isPreferredPresent)
        #expect(target.deviceID == 7)
    }

    @Test func disconnectedPreferredFallsBackToDefaultAndIsRetryable() {
        // Preferred configured but not connected: follow the default, and a failure there is retried
        // (isPreferredPresent == false) rather than surfaced as "Could not start <mic>".
        let target = AudioCapture.captureTarget(
            preferredUID: "DeskMic", resolvePreferred: resolve([:]), systemDefault: 5)
        #expect(target == .systemDefault(5))
        #expect(!target.isPreferredPresent)
    }

    @Test func noDeviceAtAllIsUnavailable() {
        let target = AudioCapture.captureTarget(
            preferredUID: "DeskMic", resolvePreferred: resolve([:]), systemDefault: nil)
        #expect(target == .unavailable)
        #expect(target.deviceID == nil)
    }
}

// The client format we set on the AUHAL after binding the device must match the device's OWN native rate
// and channel count — matching (never forcing an unsupported rate/channels) is exactly how -10868 is
// avoided. A degenerate native format yields nil so the caller fails the bring-up cleanly.
struct ClientStreamFormatTests {
    @Test func matchesNativeRateAndChannels() throws {
        let format = try #require(AudioCapture.clientStreamFormat(nativeSampleRate: 48_000, nativeChannels: 2))
        #expect(format.sampleRate == 48_000)
        #expect(format.channelCount == 2)
        #expect(format.commonFormat == .pcmFormatFloat32)
        #expect(!format.isInterleaved)
    }

    @Test func bluetoothHFPMonoIsAccepted() throws {
        let format = try #require(AudioCapture.clientStreamFormat(nativeSampleRate: 16_000, nativeChannels: 1))
        #expect(format.sampleRate == 16_000)
        #expect(format.channelCount == 1)
    }

    @Test(arguments: [3, 4, 8, 10, 18])
    func interfacesWithMoreThanTwoInputsGetAFormat(channels: Int) throws {
        let format = try #require(
            AudioCapture.clientStreamFormat(nativeSampleRate: 48_000, nativeChannels: UInt32(channels)))
        #expect(format.sampleRate == 48_000)
        #expect(Int(format.channelCount) == channels)
        #expect(format.commonFormat == .pcmFormatFloat32)
        #expect(!format.isInterleaved)
        #expect(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512) != nil)
    }

    @Test func aFailedConfigureNamesTheHALStageAndStatus() {
        #expect(AudioCapture.configureFailureEvent(HALInputUnit.UnitError(status: -10868, stage: "setClientFormat"))
            == "configure-failed:setClientFormat:-10868")
    }

    @Test func aFailedConfigureReportsItsStageBeforeItReturns() {
        var reported: [HALInputUnit.UnitError] = []
        let unit = HALInputUnit(ringSlot: CaptureRingSlot()) { _, _ in }
        let thrown = #expect(throws: HALInputUnit.UnitError.self) {
            try unit.configure(deviceID: AudioObjectID(kAudioObjectSystemObject)) { reported.append($0) }
        }
        #expect(thrown?.stage == "setCurrentDevice")
        #expect(reported.map(\.stage) == [thrown?.stage])
        #expect(reported.map(\.status) == [thrown?.status])
        #expect(!unit.isConfigured)
    }

    @Test func degenerateNativeFormatIsRejected() {
        #expect(AudioCapture.clientStreamFormat(nativeSampleRate: 0, nativeChannels: 0) == nil)
        #expect(AudioCapture.clientStreamFormat(nativeSampleRate: 48_000, nativeChannels: 0) == nil)
        #expect(AudioCapture.clientStreamFormat(nativeSampleRate: 0, nativeChannels: 2) == nil)
    }
}

// The ring's per-slot frame ceiling must track scratch: a device IO period above the 8192 baseline is honored
// so its buffers are not rejected by AudioSampleRing.write (which would drop 100% of the capture, silently).
struct RingSlotFrameCeilingTests {
    @Test func inSpecPeriodFloorsAtTheBaseline() {
        #expect(AudioCapture.ringSlotFrameCeiling(deviceBufferFrames: 128) == 8192)
        #expect(AudioCapture.ringSlotFrameCeiling(deviceBufferFrames: 8192) == 8192)
    }

    @Test func largePeriodIsHonoredSoNoBufferIsDropped() {
        #expect(AudioCapture.ringSlotFrameCeiling(deviceBufferFrames: 16384) == 16384)
    }
}

struct HALInputUnitScratchPreallocationTests {
    @Test func scratchCapacityFloorsAtTheCeilingForInSpecDevices() {
        #expect(HALInputUnit.scratchFrameCapacity(deviceBufferFrameSize: 128) == HALInputUnit.scratchFrameCeiling)
        #expect(HALInputUnit.scratchFrameCapacity(deviceBufferFrameSize: 512) == HALInputUnit.scratchFrameCeiling)
    }

    @Test func scratchCapacityHonorsAReportedPeriodAboveTheCeiling() {
        #expect(HALInputUnit.scratchFrameCapacity(deviceBufferFrameSize: 16384) == 16384)
    }

    @Test func scratchCapacityHasSafeFallbackForInvalidFrameSize() {
        #expect(HALInputUnit.scratchFrameCapacity(deviceBufferFrameSize: 0) == HALInputUnit.scratchFrameCeiling)
    }
}

struct ObjCExceptionShimTests {
    @Test func raisedNSExceptionBecomesASwiftError() {
        #expect(throws: (any Error).self) {
            try ObjCException.catching {
                NSException(name: .invalidArgumentException, reason: "required condition is false", userInfo: nil).raise()
            }
        }
    }

    @Test func cleanBlockReturnsWithoutThrowing() throws {
        var ran = false
        try ObjCException.catching { ran = true }
        #expect(ran)
    }
}

// An idle-only rebuild swaps the control generation, which invalidates any in-flight bring-up. A start is in
// flight from beginArming — BEFORE its session is published — so `session != nil` alone reads a CONFIGURING
// start as idle. On a Bluetooth route that configure is exactly what blocks (A2DP->HFP), which is when a
// topology change is most likely to fire, so this is the window where an idle rebuild would kill the trigger
// and surface the spurious "Could not start the microphone" this phase exists to remove.
struct CaptureIdleRebuildTests {
    @Test func anIdleFlaggedCaptureRebuilds() {
        #expect(AudioCapture.shouldRebuildWhileIdle(mustRebuild: true, hasSession: false, isArming: false))
    }

    @Test func anUnflaggedIdleCaptureDoesNotRebuild() {
        #expect(!AudioCapture.shouldRebuildWhileIdle(mustRebuild: false, hasSession: false, isArming: false))
    }

    @Test func aRecordingCaptureIsNeverRebuiltUnderneath() {
        #expect(!AudioCapture.shouldRebuildWhileIdle(mustRebuild: true, hasSession: true, isArming: false))
    }

    @Test func aStartStillConfiguringIsNotIdle() {
        #expect(!AudioCapture.shouldRebuildWhileIdle(mustRebuild: true, hasSession: false, isArming: true))
    }
}

struct MeterChannelTests {
    @Test func theMeterReadsTheSelectedChannel() {
        #expect(AudioCapture.meterChannel(selected: 1, channelCount: 2) == 1)
    }

    @Test func aSelectionPastTheBufferIsClampedToTheLastChannel() {
        #expect(AudioCapture.meterChannel(selected: 3, channelCount: 2) == 1)
    }

    @Test func monoAlwaysMetersTheOnlyChannel() {
        #expect(AudioCapture.meterChannel(selected: 5, channelCount: 1) == 0)
        #expect(AudioCapture.meterChannel(selected: -1, channelCount: 1) == 0)
    }
}
