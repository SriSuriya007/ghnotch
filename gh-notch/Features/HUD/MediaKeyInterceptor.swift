import AppKit
import ApplicationServices
import Foundation

/// Optional `CGEvent` tap intercepting hardware volume & brightness keys to
/// render the sleek notch-native HUD.
///
/// Built around `InterceptSafety`: if applying a swallowed key fails twice in a
/// row (when not already at 0% or 100%), interception automatically backs off for
/// that key class so the user can never be locked out of volume or brightness.
/// Requires macOS Accessibility permission — never prompts automatically at
/// launch; users opt in via Settings → Media & HUD.
final class MediaKeyInterceptor {

    static let nxSystemDefinedEventType = CGEventType(rawValue: 14)

    var onHUDEvent: ((HUDEvent) -> Void)?

    private let audio: SystemAudioController
    private let brightness: BrightnessController
    private var safetyState = InterceptSafety.State.armed
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    init(audio: SystemAudioController, brightness: BrightnessController) {
        self.audio = audio
        self.brightness = brightness
    }

    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func promptAccessibilityIfNeeded() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    var isRunning: Bool { eventTap != nil }

    func start() -> Bool {
        guard eventTap == nil, Self.isAccessibilityTrusted else { return false }
        let rawType = Self.nxSystemDefinedEventType?.rawValue ?? 14
        let mask: CGEventMask = CGEventMask(1) << rawType
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, cgEvent, refcon in
                guard let refcon else { return Unmanaged.passUnretained(cgEvent) }
                let interceptor = Unmanaged<MediaKeyInterceptor>.fromOpaque(refcon).takeUnretainedValue()
                return interceptor.handleEvent(type: type, cgEvent: cgEvent)
            },
            userInfo: context
        ) else {
            return false
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        safetyState = InterceptSafety.reset(safetyState)
        return true
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    func resetSafety() {
        safetyState = InterceptSafety.reset(safetyState)
    }

    private func handleEvent(type: CGEventType, cgEvent: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            safetyState = InterceptSafety.reset(safetyState)
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(cgEvent)
        }
        guard let nsEvent = NSEvent(cgEvent: cgEvent),
              nsEvent.type == .systemDefined,
              nsEvent.subtype.rawValue == 8,
              let press = HUDLogic.parseSystemDefinedKey(data1: nsEvent.data1)
        else {
            return Unmanaged.passUnretained(cgEvent)
        }

        let kind = HUDLogic.hudKind(for: press.key)
        guard kind == .volume || kind == .brightness else {
            return Unmanaged.passUnretained(cgEvent)
        }
        guard InterceptSafety.isIntercepting(safetyState, keyClass: kind) else {
            return Unmanaged.passUnretained(cgEvent)
        }
        guard press.isDown else {
            return nil // swallow matching key-up
        }

        let fine = nsEvent.modifierFlags.contains([.option, .shift])
        let step = Float(HUDLogic.step(fine: fine))

        switch press.key {
        case .volumeUp, .volumeDown:
            guard let before = audio.currentVolume() else {
                safetyState = InterceptSafety.recording(safetyState, keyClass: .volume, changed: false, atRail: false)
                return Unmanaged.passUnretained(cgEvent)
            }
            let delta = press.key == .volumeUp ? step : -step
            let target = min(1, max(0, before + delta))
            let atRail = (press.key == .volumeUp && before >= 0.999)
                || (press.key == .volumeDown && before <= 0.001)
            let applied = atRail || audio.setVolume(target)
            if press.key == .volumeUp && audio.isMuted() {
                _ = audio.setMuted(false)
            }
            safetyState = InterceptSafety.recording(
                safetyState,
                keyClass: .volume,
                changed: applied && abs(target - before) > 0.0001,
                atRail: atRail
            )
            let name = audio.outputDeviceName(audio.defaultOutputDeviceID())
            onHUDEvent?(HUDEvent(kind: .volume, level: Double(target), isMuted: audio.isMuted(), deviceName: name))
            return nil

        case .mute:
            let nextMuted = !audio.isMuted()
            let applied = audio.setMuted(nextMuted)
            safetyState = InterceptSafety.recording(safetyState, keyClass: .volume, changed: applied, atRail: false)
            let level = Double(audio.currentVolume() ?? 0)
            let name = audio.outputDeviceName(audio.defaultOutputDeviceID())
            onHUDEvent?(HUDEvent(kind: .volume, level: level, isMuted: nextMuted, deviceName: name))
            return nil

        case .brightnessUp, .brightnessDown:
            guard brightness.isAvailable, let before = brightness.currentBrightness() else {
                safetyState = InterceptSafety.recording(
                    safetyState,
                    keyClass: .brightness,
                    changed: false,
                    atRail: false
                )
                return Unmanaged.passUnretained(cgEvent)
            }
            let delta = press.key == .brightnessUp ? step : -step
            let target = min(1, max(0, before + delta))
            let atRail = (press.key == .brightnessUp && before >= 0.999)
                || (press.key == .brightnessDown && before <= 0.001)
            let applied = atRail || brightness.setBrightness(target)
            safetyState = InterceptSafety.recording(
                safetyState,
                keyClass: .brightness,
                changed: applied && abs(target - before) > 0.0001,
                atRail: atRail
            )
            onHUDEvent?(HUDEvent(kind: .brightness, level: Double(target)))
            return nil

        case .keyboardBrightnessUp, .keyboardBrightnessDown:
            return Unmanaged.passUnretained(cgEvent)
        }
    }
}
