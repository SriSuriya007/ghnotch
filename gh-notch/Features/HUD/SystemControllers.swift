import AudioToolbox
import CoreAudio
import CoreGraphics
import CoreMediaIO
import Darwin
import Foundation

/// Public CoreAudio reader/writer for the default output device's volume,
/// mute state, and display name. Zero private APIs.
final class SystemAudioController {

    private var listenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var observedDeviceID: AudioDeviceID = kAudioObjectUnknown
    var onVolumeChange: ((Float, Bool, String?) -> Void)?

    deinit {
        stopListening()
    }

    func defaultOutputDeviceID() -> AudioDeviceID {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    func outputDeviceName(_ deviceID: AudioDeviceID) -> String? {
        guard deviceID != kAudioObjectUnknown else { return nil }
        var unmanagedName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &unmanagedName)
        guard status == noErr, let cfName = unmanagedName?.takeRetainedValue() else { return nil }
        return cfName as String
    }

    func currentVolume() -> Float? {
        let deviceID = defaultOutputDeviceID()
        guard deviceID != kAudioObjectUnknown else { return nil }
        return readFloatProperty(
            deviceID: deviceID,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume
        ) ?? readFloatProperty(
            deviceID: deviceID,
            selector: kAudioDevicePropertyVolumeScalar,
            element: 1
        )
    }

    func setVolume(_ value: Float) -> Bool {
        let deviceID = defaultOutputDeviceID()
        guard deviceID != kAudioObjectUnknown else { return false }
        let clamped = min(1, max(0, value))
        if writeFloatProperty(
            deviceID: deviceID,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            value: clamped
        ) {
            return true
        }
        let left = writeFloatProperty(
            deviceID: deviceID,
            selector: kAudioDevicePropertyVolumeScalar,
            value: clamped,
            element: 1
        )
        let right = writeFloatProperty(
            deviceID: deviceID,
            selector: kAudioDevicePropertyVolumeScalar,
            value: clamped,
            element: 2
        )
        return left || right
    }

    func isMuted() -> Bool {
        let deviceID = defaultOutputDeviceID()
        guard deviceID != kAudioObjectUnknown else { return false }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted)
        return status == noErr && muted != 0
    }

    func setMuted(_ muted: Bool) -> Bool {
        let deviceID = defaultOutputDeviceID()
        guard deviceID != kAudioObjectUnknown else { return false }
        var flag: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &flag) == noErr
    }

    func startListening() {
        stopListening()
        let queue = DispatchQueue.main
        let defaultBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.reattachDeviceListener()
            self.emitCurrentVolume()
        }
        defaultDeviceListenerBlock = defaultBlock
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddr,
            queue,
            defaultBlock
        )
        reattachDeviceListener()
    }

    func stopListening() {
        detachDeviceListener()
        if let defaultBlock = defaultDeviceListenerBlock {
            var defaultAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &defaultAddr,
                DispatchQueue.main,
                defaultBlock
            )
            defaultDeviceListenerBlock = nil
        }
    }

    private func reattachDeviceListener() {
        detachDeviceListener()
        let deviceID = defaultOutputDeviceID()
        guard deviceID != kAudioObjectUnknown else { return }
        observedDeviceID = deviceID
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.emitCurrentVolume()
        }
        listenerBlock = block
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
            var addr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectHasProperty(deviceID, &addr) {
                AudioObjectAddPropertyListenerBlock(deviceID, &addr, DispatchQueue.main, block)
            }
        }
    }

    private func detachDeviceListener() {
        guard observedDeviceID != kAudioObjectUnknown, let block = listenerBlock else { return }
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
            var addr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectHasProperty(observedDeviceID, &addr) {
                AudioObjectRemovePropertyListenerBlock(observedDeviceID, &addr, DispatchQueue.main, block)
            }
        }
        listenerBlock = nil
        observedDeviceID = AudioDeviceID(kAudioObjectUnknown)
    }

    private func emitCurrentVolume() {
        guard let vol = currentVolume() else { return }
        let name = outputDeviceName(defaultOutputDeviceID())
        onVolumeChange?(vol, isMuted(), name)
    }

    private func readFloatProperty(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> Float? {
        var value: Float = 0
        var size = UInt32(MemoryLayout<Float>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        return status == noErr ? min(1, max(0, value)) : nil
    }

    private func writeFloatProperty(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        value: Float,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> Bool {
        var mutableValue = value
        let size = UInt32(MemoryLayout<Float>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var isSettable: DarwinBoolean = false
        let check = AudioObjectIsPropertySettable(deviceID, &address, &isSettable)
        guard check == noErr, isSettable.boolValue else { return false }
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &mutableValue) == noErr
    }
}

/// Safe `dlopen`/`dlsym` bridge to `DisplayServices.framework` for built-in
/// display brightness. Every lookup is nil-checked so OS changes degrade
/// gracefully with zero crashes (see `docs/LICENSING-POLICY.md` §4).
final class BrightnessController {

    private typealias GetBrightnessFunc = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFunc = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private let handle: UnsafeMutableRawPointer?
    private let getFunc: GetBrightnessFunc?
    private let setFunc: SetBrightnessFunc?

    init() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        let opened = dlopen(path, RTLD_LAZY)
        self.handle = opened
        if let opened {
            let getSym = dlsym(opened, "DisplayServicesGetBrightness")
            let setSym = dlsym(opened, "DisplayServicesSetBrightness")
            self.getFunc = getSym.map { unsafeBitCast($0, to: GetBrightnessFunc.self) }
            self.setFunc = setSym.map { unsafeBitCast($0, to: SetBrightnessFunc.self) }
        } else {
            self.getFunc = nil
            self.setFunc = nil
        }
    }

    deinit {
        if let handle { dlclose(handle) }
    }

    var isAvailable: Bool { getFunc != nil && setFunc != nil }

    func currentBrightness() -> Float? {
        guard let getFunc else { return nil }
        var level: Float = 0
        let status = getFunc(CGMainDisplayID(), &level)
        return status == 0 ? min(1, max(0, level)) : nil
    }

    func setBrightness(_ value: Float) -> Bool {
        guard let setFunc else { return false }
        let clamped = min(1, max(0, value))
        return setFunc(CGMainDisplayID(), clamped) == 0
    }
}

/// Public CoreMediaIO + CoreAudio monitor for camera & microphone privacy dots.
/// Zero private APIs and zero TCC prompts required.
final class PrivacyIndicatorMonitor {

    private var timer: Timer?
    var onChange: ((Bool, Bool) -> Void)?
    private var lastCamera = false
    private var lastMic = false
    private var isStarted = false
    private var isSuspended = false

    func start() {
        isStarted = true
        guard !isSuspended, timer == nil else { return }
        poll()
        let next = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.poll()
        }
        next.tolerance = 1.0
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    func stop() {
        isStarted = false
        timer?.invalidate()
        timer = nil
    }

    /// Fully invalidates the timer while suspended — true 0 wakeups during
    /// fullscreen games or Low-Power Game Mode.
    func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        if suspended {
            timer?.invalidate()
            timer = nil
        } else if isStarted {
            start()
        }
    }

    private func poll() {
        let camera = Self.isAnyCameraRunning()
        let mic = Self.isAnyMicrophoneRunning()
        if camera != lastCamera || mic != lastMic {
            lastCamera = camera
            lastMic = mic
            onChange?(camera, mic)
        }
    }

    private static func isAnyCameraRunning() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(
            CMIOObjectID(kCMIOObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr, size > 0 else {
            return false
        }
        let count = Int(size) / MemoryLayout<CMIODeviceID>.size
        var devices = [CMIODeviceID](repeating: 0, count: count)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject),
            &address,
            0,
            nil,
            size,
            &used,
            &devices
        ) == noErr else {
            return false
        }

        var runningAddress = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        for device in devices {
            var isRunning: UInt32 = 0
            let runSize = UInt32(MemoryLayout<UInt32>.size)
            var runUsed: UInt32 = 0
            let status = CMIOObjectGetPropertyData(
                device,
                &runningAddress,
                0,
                nil,
                runSize,
                &runUsed,
                &isRunning
            )
            if status == noErr && isRunning != 0 { return true }
        }
        return false
    }

    private static func isAnyMicrophoneRunning() -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr, size > 0 else {
            return false
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &devices
        ) == noErr else {
            return false
        }

        var inputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var runningAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioDevicePropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        for device in devices {
            var streamSize: UInt32 = 0
            let hasInput = AudioObjectGetPropertyDataSize(device, &inputAddress, 0, nil, &streamSize) == noErr
                && streamSize > 0
            guard hasInput else { continue }
            var isRunning: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            let status = AudioObjectGetPropertyData(device, &runningAddress, 0, nil, &runSize, &isRunning)
            if status == noErr && isRunning != 0 { return true }
        }
        return false
    }
}
