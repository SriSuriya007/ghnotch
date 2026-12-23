import AppKit
import Observation

/// Coordinates all HUD inputs: CoreAudio volume listener, optional `CGEvent`
/// media-key interceptor, Caps Lock observer, charging flashes, and camera/mic
/// privacy dots. Coalesces bursts through `HUDLogic.coalesceLatestPerKind`.
@Observable
@MainActor
final class HUDController {

    private(set) var currentEvent: HUDEvent?
    private(set) var cameraActive = false
    private(set) var microphoneActive = false
    private(set) var isInterceptionActive = false
    private(set) var isAccessibilityTrusted = MediaKeyInterceptor.isAccessibilityTrusted

    @ObservationIgnored var onHUD: ((HUDEvent) -> Void)?

    @ObservationIgnored private let audio = SystemAudioController()
    @ObservationIgnored private let brightness = BrightnessController()
    @ObservationIgnored private let privacy = PrivacyIndicatorMonitor()
    @ObservationIgnored private lazy var interceptor = MediaKeyInterceptor(audio: audio, brightness: brightness)
    @ObservationIgnored private var flagsMonitor: Any?
    @ObservationIgnored private var lastCapsLockOn = NSEvent.modifierFlags.contains(.capsLock)
    @ObservationIgnored private var isRunning = false

    func start(interceptionEnabled: Bool, privacyEnabled: Bool) {
        guard !isRunning else { return }
        isRunning = true

        audio.onVolumeChange = { [weak self] level, muted, deviceName in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.publish(HUDEvent(kind: .volume, level: Double(level), isMuted: muted, deviceName: deviceName))
            }
        }
        audio.startListening()

        flagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let capsOn = event.modifierFlags.contains(.capsLock)
                if capsOn != self.lastCapsLockOn {
                    self.lastCapsLockOn = capsOn
                    self.publish(HUDEvent(kind: .capsLock, isOn: capsOn))
                }
            }
        }

        privacy.onChange = { [weak self] camera, mic in
            Task { @MainActor [weak self] in
                self?.cameraActive = camera
                self?.microphoneActive = mic
            }
        }
        setPrivacyMonitoring(enabled: privacyEnabled)
        setInterception(enabled: interceptionEnabled)
    }

    func stop() {
        isRunning = false
        audio.stopListening()
        interceptor.stop()
        isInterceptionActive = false
        privacy.stop()
        if let flagsMonitor {
            NSEvent.removeMonitor(flagsMonitor)
        }
        flagsMonitor = nil
    }

    func setInterception(enabled: Bool) {
        isAccessibilityTrusted = MediaKeyInterceptor.isAccessibilityTrusted
        if enabled {
            isInterceptionActive = interceptor.start()
        } else {
            interceptor.stop()
            isInterceptionActive = false
        }
    }

    func setPrivacyMonitoring(enabled: Bool) {
        if enabled {
            privacy.start()
        } else {
            privacy.stop()
            cameraActive = false
            microphoneActive = false
        }
    }

    func setLowPowerMode(_ enabled: Bool) {
        privacy.setSuspended(enabled)
    }

    func toggleMute() {
        let next = !audio.isMuted()
        _ = audio.setMuted(next)
        let level = Double(audio.currentVolume() ?? 0)
        let name = audio.outputDeviceName(audio.defaultOutputDeviceID())
        publish(HUDEvent(kind: .volume, level: level, isMuted: next, deviceName: name))
    }

    func publishCharging(isCharging: Bool, percent: Int) {
        publish(HUDEvent(kind: .charging, level: Double(percent) / 100.0, isOn: isCharging))
    }

    func publish(_ event: HUDEvent) {
        let coalesced = HUDLogic.coalesceLatestPerKind([event])
        guard let latest = coalesced.last else { return }
        currentEvent = latest
        onHUD?(latest)
    }

    func requestAccessibilityPermission() {
        MediaKeyInterceptor.promptAccessibilityIfNeeded()
        isAccessibilityTrusted = MediaKeyInterceptor.isAccessibilityTrusted
    }
}
