import SwiftUI

/// Notch-native HUD overlay rendered inside the transient island.
/// Uses `HUDLogic.filledSegments`, `HUDLogic.glowStage`, and `HUDLogic.percentText`.
struct HUDTransientView: View {
    let event: HUDEvent
    private let segmentCount = 16

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tintColor)
                .frame(width: 18)

            switch event.kind {
            case .capsLock:
                Text(event.isOn ? "Caps Lock On" : "Caps Lock Off")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                Spacer(minLength: 4)
            case .charging:
                Text(event.isOn ? "Charging · \(HUDLogic.percentText(level: event.level))" : "On Battery")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Spacer(minLength: 4)
            case .volume, .brightness, .keyboardBacklight:
                segmentBar
                Text(event.isMuted ? "Muted" : HUDLogic.percentText(level: event.level))
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 34, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 7)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var segmentBar: some View {
        let filled = event.isMuted ? 0 : HUDLogic.filledSegments(level: event.level, total: segmentCount)
        return HStack(spacing: 2) {
            ForEach(0..<segmentCount, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(index < filled ? tintColor : Color.white.opacity(0.18))
                    .frame(height: 5)
            }
        }
    }

    private var symbolName: String {
        switch event.kind {
        case .volume:
            if event.isMuted || event.level <= 0.001 { return "speaker.slash.fill" }
            if event.level < 0.34 { return "speaker.wave.1.fill" }
            if event.level < 0.67 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        case .brightness:
            return "sun.max.fill"
        case .keyboardBacklight:
            return "light.max"
        case .capsLock:
            return event.isOn ? "capslock.fill" : "capslock"
        case .charging:
            return event.isOn ? "bolt.fill" : "battery.50percent"
        }
    }

    private var tintColor: Color {
        switch event.kind {
        case .volume:
            if event.isMuted { return .secondary }
            return HUDLogic.glowStage(level: event.level) == .hot ? .red : .white
        case .charging:
            return event.isOn ? .green : .white
        case .capsLock:
            return event.isOn ? .orange : .secondary
        case .brightness, .keyboardBacklight:
            return .yellow
        }
    }

    private var accessibilityText: String {
        switch event.kind {
        case .volume:
            let device = event.deviceName.map { " on \($0)" } ?? ""
            return event.isMuted
                ? "Volume muted\(device)"
                : "Volume \(HUDLogic.percentText(level: event.level))\(device)"
        case .brightness:
            return "Brightness \(HUDLogic.percentText(level: event.level))"
        case .keyboardBacklight:
            return "Keyboard backlight \(HUDLogic.percentText(level: event.level))"
        case .capsLock:
            return event.isOn ? "Caps Lock On" : "Caps Lock Off"
        case .charging:
            return event.isOn
                ? "Charging \(HUDLogic.percentText(level: event.level))"
                : "Running on battery"
        }
    }
}

/// Camera (green) & microphone (orange) privacy indicator dots shown inside
/// the collapsed strip when active.
struct PrivacyDotsView: View {
    let cameraActive: Bool
    let microphoneActive: Bool

    var body: some View {
        HStack(spacing: 4) {
            if cameraActive {
                Circle()
                    .fill(Color.green)
                    .frame(width: 6, height: 6)
                    .help("Camera in use")
                    .accessibilityLabel("Camera in use")
            }
            if microphoneActive {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 6, height: 6)
                    .help("Microphone in use")
                    .accessibilityLabel("Microphone in use")
            }
        }
    }
}
