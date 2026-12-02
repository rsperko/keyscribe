import AppKit
import CoreAudio
import Foundation
import IOKit.pwr_mgt
import KeyScribeKit

@MainActor
final class DuringDictationEffects {
    enum EndCue {
        case success
        case cancel
        case error

        var soundName: String {
            switch self {
            case .success: return "Pop"
            case .cancel: return "Bottle"
            case .error: return "Basso"
            }
        }
    }

    private var displayAssertion: IOPMAssertionID = 0
    private var hadDisplayAssertion = false
    // Every device lowered or lifted while a holder held the duck, with the level last written to it. A Bluetooth
    // headset shifts the audible output between its A2DP and HFP instances as the mic opens, so each one seen as
    // default is tracked, then all are restored together. No prior value is captured: restore always ramps to full
    // volume, so a crash before restore can't strand a device.
    private var duckedDevices: [AudioDeviceID: Float32] = [:]
    private var duckFollowTask: Task<Void, Never>?
    private var generation = 0
    // Bumped on each duck start; the follow loop and restore re-apply guard on it so a later dictation's
    // duck is never clobbered by a stale task.
    private var duckEpoch = 0
    // Set when a dictation arms ducking; applied only once capture is live (activateDuck) so on a Bluetooth
    // output it lands after the A2DP->HFP route switch settles. Cleared on apply or cancel.
    private var pendingDuck: Int?
    private var duckLevel: Float32?
    private var outputsLeftUnchanged: Set<String> = []
    // Dictation, spoken output, and a press over spoken output each hold the duck; the output comes back up only
    // once none does, so one ending never lifts another's. A dictation's hold spares outputs the user left
    // unchanged; the others do not, since a voice read aloud competes with other audio in headphones too.
    private var dictationHoldsDuck = false
    private var speechHoldsDuck = false
    // A press over speech stops the voice well before the dictation's own duck lands; this carries the speech's
    // duck across that gap so the other audio does not rise and fall again.
    private var pressHoldsDuck = false
    private let defaultOutputDeviceID: () -> AudioDeviceID?
    private let setDuck: (Float32, AudioDeviceID) -> Bool
    private let routeKey: (AudioDeviceID) -> String?
    private let reapplyDelays: [Double]
    private let duckFollowInterval: Double
    // Test seam: forces `begin`'s reported cue length without the bundled asset, so the cue-overlap hold
    // path is exercisable under `swift test`. nil in production → real cue duration.
    private let startCueDurationOverride: TimeInterval?
    // Test seam: supplies the cue instance. `swift test` runs against the xctest bundle, which carries no
    // start-cue.wav, so without this the start cue never reaches `play` and its volume goes unverified.
    private let loadStartCueSound: () -> NSSound?
    private let playSound: (NSSound, Float) -> Void

    init(
        defaultOutputDeviceID: @escaping () -> AudioDeviceID? = SystemOutputAudio.defaultOutputDeviceID,
        setDuck: @escaping (Float32, AudioDeviceID) -> Bool = SystemOutputAudio.duck,
        routeKey: @escaping (AudioDeviceID) -> String? = SystemOutputAudio.routeKey,
        // Span a Bluetooth route-switch settle: an early re-assert may land mid-switch, so keep re-asserting
        // out to ~2.5s when a later one can land cleanly on the settled (A2DP) device.
        reapplyDelays: [Double] = [0.4, 1.0, 2.5],
        // While recording, re-check the default output this often and duck it if the route moved to a
        // not-yet-ducked device (the Bluetooth A2DP<->HFP shift).
        duckFollowInterval: Double = 0.3,
        startCueDurationOverride: TimeInterval? = nil,
        loadStartCueSound: @escaping () -> NSSound? = {
            guard let url = Bundle.main.url(forResource: "start-cue", withExtension: "wav") else { return nil }
            return NSSound(contentsOf: url, byReference: false)
        },
        playSound: @escaping (NSSound, Float) -> Void = { sound, volume in
            sound.volume = volume
            sound.play()
        }
    ) {
        self.defaultOutputDeviceID = defaultOutputDeviceID
        self.setDuck = setDuck
        self.routeKey = routeKey
        self.reapplyDelays = reapplyDelays
        self.duckFollowInterval = duckFollowInterval
        self.startCueDurationOverride = startCueDurationOverride
        self.loadStartCueSound = loadStartCueSound
        self.playSound = playSound
    }
    // NSSound(named:) re-resolves on each call; cache one instance per cue so begin/end don't re-resolve
    // every dictation.
    private var soundCache: [String: NSSound] = [:]

    private func sound(named name: String) -> NSSound? {
        if let cached = soundCache[name] { return cached }
        let sound = NSSound(named: name)
        soundCache[name] = sound
        return sound
    }

    // First-party ~62ms cue in Resources/ (NOT a system sound): short so the wait before the recording HUD costs
    // little, and original so the GPLv3 bundle ships no redistributed Apple audio. Its length IS the
    // hold `begin` returns, so trimming inaudible tail off the asset is a latency fix — see
    // make-start-cue.py. Loaded eagerly (byReference: false) and cached so play() never touches disk.
    // Absent (unbundled dev run) → no cue.
    private func startCueSound() -> NSSound? {
        if let cached = soundCache[Self.startCueKey] { return cached }
        guard let sound = loadStartCueSound() else { return nil }
        soundCache[Self.startCueKey] = sound
        return sound
    }

    private static let startCueKey = "__start-cue"

    private func play(_ sound: NSSound?, volumePercent: Int) {
        guard let sound else { return }
        let position = Float(min(max(volumePercent, 0), 100)) / 100
        playSound(sound, position * position)
    }

    // Loads every cue at launch so the first press's cue does not wait on the asset load.
    func prewarm() {
        _ = startCueSound()
        for cue in [EndCue.success, .cancel, .error] { _ = sound(named: cue.soundName) }
    }

    func previewStartCue(volumePercent: Int) {
        play(startCueSound(), volumePercent: volumePercent)
    }

    // Returns how long the cue plays, so the caller shows the recording HUD and ducks other audio only once it
    // ends: the cue's duration when one plays, else 0 (sounds off / cue absent).
    @discardableResult
    func begin(_ config: Settings.DuringDictation) -> TimeInterval {
        generation &+= 1
        if config.keepDisplayAwake { acquireDisplayAssertion() }
        // Arm ducking now, apply only once capture is live (activateDuck). It must wait because the start
        // cue routes through the same output (ducking first swallows it) and a Bluetooth output is mid
        // A2DP->HFP switch until capture comes up. Cancelled-before-capture bumps generation → duck dropped.
        adopt(config)
        pendingDuck = generation
        guard config.sounds else { return 0 }
        // A cue at zero volume is silent, so skip it and show the recording HUD at once rather than waiting
        // out inaudible audio. Exact zero only — a threshold would need a magic "inaudible enough" constant,
        // and the slider already reaches 0 for anyone who wants silence.
        guard config.soundVolumePercent > 0 else { return 0 }
        if let startCueDurationOverride { return startCueDurationOverride }
        let startCue = startCueSound()
        play(startCue, volumePercent: config.soundVolumePercent)
        return startCue?.duration ?? 0
    }

    // Apply the armed duck. Called when capture goes live (route settled) — never from begin.
    func activateDuck() {
        guard pendingDuck == generation else { return }
        pendingDuck = nil
        dictationHoldsDuck = true
        pressHoldsDuck = false
        reconcileDuck()
    }

    func pressBegan() {
        if speechHoldsDuck, duckLevel != nil { pressHoldsDuck = true }
    }

    func pressEnded() {
        guard pressHoldsDuck else { return }
        pressHoldsDuck = false
        reconcileDuck()
    }

    // AudioDeviceDuck spares the calling process, so the voice stays at full level while everything else drops.
    func speechStarted(_ otherAudio: OtherAudio) {
        speechHoldsDuck = true
        duckLevel = Self.duckLevel(for: otherAudio)
        reconcileDuck()
    }

    func speechEnded() {
        speechHoldsDuck = false
        reconcileDuck()
    }

    func duringDictationChanged(_ config: Settings.DuringDictation) {
        adopt(config)
        reconcileDuck()
    }

    private func adopt(_ config: Settings.DuringDictation) {
        duckLevel = Self.duckLevel(for: config.otherAudio)
        outputsLeftUnchanged = Set(config.outputsLeftUnchanged)
    }

    private static func duckLevel(for behavior: OtherAudio) -> Float32? {
        switch behavior {
        case .unchanged: return nil
        case .quiet: return 0.25
        case .mute: return 0
        }
    }

    private func targetLevel(for device: AudioDeviceID) -> Float32? {
        guard let duckLevel else { return nil }
        if speechHoldsDuck || pressHoldsDuck { return duckLevel }
        guard dictationHoldsDuck else { return nil }
        if !outputsLeftUnchanged.isEmpty, let route = routeKey(device), outputsLeftUnchanged.contains(route) { return nil }
        return duckLevel
    }

    private var duckHeld: Bool {
        duckLevel != nil && (dictationHoldsDuck || speechHoldsDuck || pressHoldsDuck)
    }

    private func reconcileDuck() {
        guard duckHeld else { return restoreOutput() }
        for (device, applied) in duckedDevices {
            let target = targetLevel(for: device) ?? 1
            if target != applied, setDuck(target, device) { duckedDevices[device] = target }
        }
        if let current = defaultOutputDeviceID(), duckedDevices[current] == nil { followDefault(current) }
        startFollowing()
    }

    // Restore the ducked output as soon as capture is done, not waiting for transcription + LLM rewrite.
    // The generation bump drops any still-pending deferred duck (begin's cue-gated Task) so a
    // sub-cue-length press can't re-duck after this. Idempotent, so a later end(...) is a no-op.
    func restoreAudio() {
        generation &+= 1
        releaseDictationDuck()
    }

    private func releaseDictationDuck() {
        dictationHoldsDuck = false
        pressHoldsDuck = false
        reconcileDuck()
    }

    // Sound only, for a trigger rejected while a dictation is still running: end(_:cue:) would release that
    // dictation's display assertion, unduck its output, and bump the generation out from under it.
    func alert(_ config: Settings.DuringDictation, cue: EndCue) {
        guard config.sounds else { return }
        play(sound(named: cue.soundName), volumePercent: config.soundVolumePercent)
    }

    func end(_ config: Settings.DuringDictation, cue: EndCue? = .success) {
        generation &+= 1
        pendingDuck = nil
        releaseDisplayAssertion()
        releaseDictationDuck()
        if config.sounds, let cue { play(sound(named: cue.soundName), volumePercent: config.soundVolumePercent) }
    }

    private func acquireDisplayAssertion() {
        guard !hadDisplayAssertion else { return }
        let ok = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "\(Branding.appName) dictating" as CFString,
            &displayAssertion)
        hadDisplayAssertion = (ok == kIOReturnSuccess)
    }

    private func releaseDisplayAssertion() {
        guard hadDisplayAssertion else { return }
        IOPMAssertionRelease(displayAssertion)
        hadDisplayAssertion = false
    }

    private func startFollowing() {
        guard duckFollowTask == nil else { return }
        duckEpoch &+= 1
        // Follow the active output: the Bluetooth A2DP<->HFP shift moves the audible device a beat after
        // the mic opens, and the user can switch outputs mid-take, so poll the default and give whatever it
        // becomes its level for as long as any holder holds the duck.
        let epoch = duckEpoch
        duckFollowTask = Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(self?.duckFollowInterval ?? 0.3))
                guard let self, self.duckFollowTask != nil, self.duckEpoch == epoch else { return }
                if let current = self.defaultOutputDeviceID() { self.followDefault(current) }
            }
        }
    }

    // Give the current default its level, re-asserting on an already-tracked device in case the route switch
    // cleared it. Track only when the write took — if the private API is absent (future macOS) every call fails,
    // so nothing is tracked and restore is a clean no-op instead of unducking a duck that never was.
    private func followDefault(_ device: AudioDeviceID) {
        if let target = targetLevel(for: device) {
            if setDuck(target, device) { duckedDevices[device] = target }
        } else if let applied = duckedDevices[device], applied != 1, setDuck(1, device) {
            duckedDevices[device] = 1
        }
    }

    private func restoreOutput() {
        duckFollowTask?.cancel()
        duckFollowTask = nil
        guard !duckedDevices.isEmpty else { return }
        let devices = Set(duckedDevices.keys)
        duckedDevices = [:]
        for device in devices {
            _ = setDuck(1, device)
        }
        scheduleRestoreReapply(devices: devices)
    }

    // A Bluetooth output switching HFP->A2DP as the mic closes is mid-route-change exactly when we restore,
    // so the unduck write can be dropped and the headset left quiet. Re-assert full volume on each ducked
    // device plus the current default (the route may have moved). Guarded on duckEpoch and no running follow so a fresh
    // dictation's duck is never clobbered. A missed re-assert isn't a strand — the duck releases on exit.
    private func scheduleRestoreReapply(devices: Set<AudioDeviceID>) {
        let epoch = duckEpoch
        Task { @MainActor [weak self] in
            for delay in self?.reapplyDelays ?? [] {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, self.duckEpoch == epoch, self.duckFollowTask == nil else { return }
                for device in devices {
                    _ = self.setDuck(1, device)
                }
                if let current = self.defaultOutputDeviceID() {
                    _ = self.setDuck(1, current)
                }
            }
        }
    }
}
