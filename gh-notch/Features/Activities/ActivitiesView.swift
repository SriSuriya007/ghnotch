import SwiftUI

/// Compact live activity rendered in the transient notch island.
struct ActivityTransientView: View {
    @Bindable var center: ActivityCenter

    var body: some View {
        if let activity = center.frontmost {
            HStack(spacing: 8) {
                Image(systemName: symbol(for: activity.kind))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint(for: activity.kind))

                Text(activity.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if let subtitle = activity.subtitle {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if center.activeCount > 1 {
                    Button { center.cycleForward() } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Next activity")
                }

                Button { center.dismissFrontmost() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss activity")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 7)
        }
    }

    private func symbol(for kind: Activity.Kind) -> String {
        ActivitiesPalette.symbol(for: kind)
    }

    private func tint(for kind: Activity.Kind) -> Color {
        ActivitiesPalette.tint(for: kind)
    }
}

/// Expanded Live Activities & quick-timer panel.
struct ActivitiesExpandedView: View {
    @Bindable var center: ActivityCenter
    private let presets: [(String, TimeInterval)] = [
        ("5m", 300),
        ("10m", 600),
        ("25m", 1500)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Activities")
                    .font(.system(size: 11, weight: .semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                Spacer()
                ForEach(presets, id: \.0) { label, seconds in
                    Button("+\(label)") {
                        center.startTimer(duration: seconds, label: "\(label) timer")
                    }
                    .font(.system(size: 10, weight: .medium))
                    .buttonStyle(.plain)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.white.opacity(0.08)))
                    .foregroundStyle(.secondary)
                    .help("Start a \(label) timer")
                }
            }

            if center.state.active.isEmpty && center.state.dismissed.isEmpty {
                Text("No active timers or events. Try \"timer 10m coffee\" below.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(center.state.active) { activity in
                    activityRow(activity)
                }
                if !center.state.dismissed.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(center.state.dismissed) { dismissed in
                                Button {
                                    center.restore(id: dismissed.id)
                                } label: {
                                    Label("Restore \(dismissed.title)", systemImage: "arrow.uturn.backward")
                                        .font(.system(size: 10))
                                        .lineLimit(1)
                                }
                                .buttonStyle(.plain)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(.white.opacity(0.06)))
                                .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func activityRow(_ activity: Activity) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: ActivitiesPalette.symbol(for: activity.kind))
                    .font(.system(size: 12))
                    .foregroundStyle(ActivitiesPalette.tint(for: activity.kind))
                    .frame(width: 16)
                Text(activity.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let subtitle = activity.subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Button { center.removeActivity(id: activity.id) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss \(activity.title)")
            }
            if let progress = activity.progress {
                ProgressView(value: progress, total: 1.0)
                    .tint(ActivitiesPalette.tint(for: activity.kind))
                    .controlSize(.mini)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.05)))
    }
}

private enum ActivitiesPalette {
    static func symbol(for kind: Activity.Kind) -> String {
        switch kind {
        case .battery: return "battery.25percent"
        case .deviceConnect: return "airpodspro"
        case .focus: return "moon.fill"
        case .timer: return "timer"
        case .download: return "arrow.down.circle.fill"
        case .screenRecording: return "record.circle"
        case .calendarCountdown: return "calendar.badge.clock"
        }
    }

    static func tint(for kind: Activity.Kind) -> Color {
        switch kind {
        case .battery: return .red
        case .deviceConnect: return .cyan
        case .focus: return .indigo
        case .timer: return .orange
        case .download: return .blue
        case .screenRecording: return .red
        case .calendarCountdown: return .green
        }
    }
}
