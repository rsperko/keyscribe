import CoreAudio
import Foundation
import KeyScribeKit

// Ducking uses CoreAudio's process-scoped `AudioDeviceDuck` (OS releases it on exit); the symbol is
// weak-linked via dlsym, so duck() reports failure when absent.
enum SystemOutputAudio {
    static func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        return status == noErr && deviceID != 0 ? deviceID : nil
    }

    static func defaultOutputDescription() -> String? {
        guard let device = defaultOutputDeviceID() else { return nil }
        var nameAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var nameSize = UInt32(MemoryLayout<CFString?>.size)
        var name: Unmanaged<CFString>?
        let named = withUnsafeMutablePointer(to: &name) {
            AudioObjectGetPropertyData(device, &nameAddress, 0, nil, &nameSize, $0)
        } == noErr
        var rateAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var rate = Float64(0)
        var rateSize = UInt32(MemoryLayout<Float64>.size)
        let rated = AudioObjectGetPropertyData(device, &rateAddress, 0, nil, &rateSize, &rate) == noErr
        let label = named ? (name?.takeRetainedValue() as String?) ?? "Unknown device" : "Unknown device"
        return rated ? "\(label), \(Int(rate)) Hz" : label
    }

    @MainActor static func watchCurrentRoute(_ handler: @escaping @MainActor () -> Void) {
        CurrentRouteWatcher.shared.start(handler)
    }

    static func routeKey(_ device: AudioDeviceID) -> String? {
        guard let uid = AudioInputDevices.uid(of: device) else { return nil }
        return OutputRoute.markableKey(
            uid: uid, transport: AudioInputDevices.transportType(of: device), dataSource: selectedSource(device))
    }

    static func selectedSourceName(_ device: AudioDeviceID) -> String? {
        var sourcesAddress = outputAddress(kAudioDevicePropertyDataSources)
        var sourcesSize = UInt32(0)
        guard AudioObjectGetPropertyDataSize(device, &sourcesAddress, 0, nil, &sourcesSize) == noErr,
              sourcesSize > UInt32(MemoryLayout<UInt32>.size), let source = selectedSource(device) else { return nil }
        var sourceID = source
        var name: Unmanaged<CFString>?
        var nameAddress = outputAddress(kAudioDevicePropertyDataSourceNameForIDCFString)
        var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
        let status = withUnsafeMutablePointer(to: &sourceID) { input in
            withUnsafeMutablePointer(to: &name) { output in
                var translation = AudioValueTranslation(
                    mInputData: input, mInputDataSize: UInt32(MemoryLayout<UInt32>.size),
                    mOutputData: output, mOutputDataSize: UInt32(MemoryLayout<CFString?>.size))
                return AudioObjectGetPropertyData(device, &nameAddress, 0, nil, &size, &translation)
            }
        }
        guard status == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }

    fileprivate static func selectedSource(_ device: AudioDeviceID) -> UInt32? {
        var address = outputAddress(kAudioDevicePropertyDataSource)
        var source = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(device, &address),
              AudioObjectGetPropertyData(device, &address, 0, nil, &size, &source) == noErr else { return nil }
        return source
    }

    fileprivate static func outputAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    // level: 0 = silence, 1 = full volume. Returns false when AudioDeviceDuck is unavailable.
    @discardableResult
    static func duck(_ level: Float32, on device: AudioDeviceID) -> Bool {
        guard let duck = audioDeviceDuck else { return false }
        return duck(device, level, nil, rampSeconds) == noErr
    }

    private static let rampSeconds: Float32 = 0.3

    // Legacy-only recovery for mute markers written by earlier builds.
    @discardableResult
    static func setMute(_ value: UInt32, on device: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var v = value
        let size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectSetPropertyData(device, &addr, 0, nil, size, &v) == noErr
    }

    private typealias AudioDeviceDuckFn =
        @convention(c) (AudioObjectID, Float32, UnsafePointer<AudioTimeStamp>?, Float32) -> OSStatus

    private static let audioDeviceDuck: AudioDeviceDuckFn? = {
        guard let sym = dlsym(dlopen(nil, RTLD_NOW), "AudioDeviceDuck") else { return nil }
        return unsafeBitCast(sym, to: AudioDeviceDuckFn.self)
    }()
}

@MainActor
private final class CurrentRouteWatcher {
    static let shared = CurrentRouteWatcher()
    private var handler: (@MainActor () -> Void)?
    private var sourceDevice: AudioDeviceID?
    private var sourceListener: AudioObjectPropertyListenerBlock?

    func start(_ handler: @escaping @MainActor () -> Void) {
        guard self.handler == nil else { return }
        self.handler = handler
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.defaultChanged() }
        }
        followSource()
    }

    private func defaultChanged() {
        followSource()
        handler?()
    }

    private func followSource() {
        var address = SystemOutputAudio.outputAddress(kAudioDevicePropertyDataSource)
        if let sourceDevice, let sourceListener {
            AudioObjectRemovePropertyListenerBlock(sourceDevice, &address, .main, sourceListener)
        }
        sourceDevice = nil
        sourceListener = nil
        guard let device = SystemOutputAudio.defaultOutputDeviceID(), AudioObjectHasProperty(device, &address) else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.handler?() }
        }
        guard AudioObjectAddPropertyListenerBlock(device, &address, .main, listener) == noErr else { return }
        sourceDevice = device
        sourceListener = listener
    }
}
