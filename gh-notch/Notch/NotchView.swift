import AppKit
import SwiftUI

/// SwiftUI root rendered inside the (pre-sized, never-resizing) notch panel.
///
/// Collapsed: transparent menu-bar-level strip (or solid island when
/// `blendCollapsed` is off) with next event, clock, privacy dots, mini live
/// indicator, and battery. Transients render real `NowPlayingPeekView`,
/// `HUDTransientView`, and `ActivityTransientView`. Expanded renders every
/// enabled section (Now Playing, Live Activities, AI Command Bar, Calendar,
/// File Shelf, and Clock & Battery) with content-driven height.
struct NotchView: View {
    @Bindable var viewModel: NotchViewModel
    let battery: BatteryMonitor
    let clock: ClockModel
    let calendar: CalendarModel
    let shelf: ShelfStore
    let nowPlaying: NowPlayingModel
    let hud: HUDController
    let activities: ActivityCenter

    @State private var commandBar = CommandBarViewModel()
    @State private var gearHover = false
    @State private var hoverTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openSettings) private var openSettings
    private let settings = AppSettingsStore.shared

    var body: some View {
        Group {
            switch viewModel.state {
            case .collapsed:
                collapsed.transition(.opacity)
            case .peek, .hud, .activity:
                transientIsland.transition(.asymmetric(
                    insertion: .opacity.combined(with: .scale(scale: 0.9, anchor: .top)),
                    removal: .opacity
                ))
            case .expanded:
                expanded.transition(.asymmetric(
                    insertion: .opacity.combined(with: .scale(scale: 0.97, anchor: .top)),
                    removal: .opacity
                ))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { wireCommandActions() }
        .onDisappear { hoverTask?.cancel() }
        .onChange(of: commandBar.shouldStayOpen) { _, active in
            viewModel.setPin(.commandBar, active)
        }
        .onChange(of: calendar.isRequestingAccess) { _, active in
            viewModel.setPin(.permissionDialog, active)
        }
        .onChange(of: shelf.isDraggingOut) { _, active in
            viewModel.setPin(.shelfDrag, active)
        }
        .animation(NotchMotion.stateChange(reduceMotion: reduceMotion), value: viewModel.state)
        .animation(NotchMotion.stateChange(reduceMotion: reduceMotion), value: viewModel.expandedContentHeight)
    }

    private func wireCommandActions() {
        commandBar.onAction = { action in
            switch action {
            case .none:
                break
            case .startTimer(let duration, let label):
                activities.startTimer(duration: duration, label: label)
            case .clearTimers:
                activities.clearTimers()
            case .playPause:
                nowPlaying.playPause()
            case .nextTrack:
                nowPlaying.nextTrack()
            case .previousTrack:
                nowPlaying.previousTrack()
            case .toggleMute:
                hud.toggleMute()
            case .toggleGameMode:
                settings.gameModeEnabled.toggle()
            case .openSettings:
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            case .clearShelf:
                shelf.clear()
            }
        }
    }

    // MARK: - Collapsed: status flanking the physical notch

    private var collapsed: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                if calendar.permission == .granted, let next = calendar.nextEvent {
                    CalendarChip(event: next, now: clock.now)
                }
                Text(clock.timeText)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            .contentShape(Rectangle())
            .onTapGesture { viewModel.handle(.tap) }
            .padding(.trailing, collapsedGap)
            .frame(width: viewModel.sideWidth, alignment: .trailing)

            Group {
                if settings.blendCollapsed {
                    Color.clear
                } else {
                    NotchIslandBackground(state: .collapsed)
                }
            }
            .frame(width: viewModel.collapsedNotchWidth)
            .contentShape(Rectangle())
            .onHover { hovering in
                hoverTask?.cancel()
                hoverTask = nil
                guard hovering, !viewModel.hoverSuppressed else { return }
                let dwell = settings.hoverDwell
                hoverTask = Task {
                    try? await Task.sleep(nanoseconds: UInt64(dwell * 1_000_000_000))
                    guard !Task.isCancelled, !viewModel.hoverSuppressed else { return }
                    viewModel.handle(.hoverEnter)
                }
            }
            .onTapGesture { viewModel.handle(.tap) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Open gh-notch")
            .accessibilityAddTraits(.isButton)

            HStack(spacing: 6) {
                if settings.privacyIndicatorsEnabled && (hud.cameraActive || hud.microphoneActive) {
                    PrivacyDotsView(cameraActive: hud.cameraActive, microphoneActive: hud.microphoneActive)
                }
                collapsedBattery
            }
            .contentShape(Rectangle())
            .onTapGesture { viewModel.handle(.tap) }
            .padding(.leading, collapsedGap)
            .frame(width: viewModel.sideWidth, alignment: .leading)
        }
        .frame(height: viewModel.collapsedNotchHeight)
    }

    private let collapsedGap: CGFloat = 10

    private var collapsedBattery: some View {
        HStack(spacing: 5) {
            Image(systemName: collapsedBatterySymbol)
                .font(.system(size: 13))
                .foregroundStyle(collapsedBatteryTint)
                .symbolRenderingMode(.hierarchical)
            Text("\(battery.snapshot.percent)%")
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(battery.snapshot.hasBattery ? "Battery \(battery.snapshot.percent) percent" : "AC power")
    }

    private var collapsedBatterySymbol: String {
        let snapshot = battery.snapshot
        guard snapshot.hasBattery else { return "powerplug" }
        if snapshot.isCharging { return "battery.100percent.bolt" }
        switch snapshot.percent {
        case ..<10: return "battery.0percent"
        case ..<35: return "battery.25percent"
        case ..<60: return "battery.50percent"
        case ..<85: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private var collapsedBatteryTint: Color {
        let snapshot = battery.snapshot
        if snapshot.isCharging || snapshot.isPluggedIn { return .green }
        if snapshot.hasBattery && snapshot.percent <= 10 { return .red }
        return .white
    }

    // MARK: - Transients: real peek / HUD / activity island

    private var transientIsland: some View {
        let size = viewModel.islandSize(for: viewModel.state)
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            transientBody
        }
        .frame(width: size.width, height: size.height, alignment: .bottom)
        .background(NotchIslandBackground(state: viewModel.state))
        .contentShape(Rectangle())
        .onTapGesture { viewModel.handle(.tap) }
    }

    @ViewBuilder private var transientBody: some View {
        switch viewModel.state {
        case .hud(let kind):
            if let current = hud.currentEvent, current.kind == kind {
                HUDTransientView(event: current)
            } else {
                HUDTransientView(event: HUDEvent(kind: kind))
            }
        case .activity:
            ActivityTransientView(center: activities)
        case .peek:
            NowPlayingPeekView(model: nowPlaying)
        case .collapsed, .expanded:
            EmptyView()
        }
    }

    // MARK: - Expanded: dropdown below the notch, content-driven height

    private var expanded: some View {
        let size = viewModel.islandSize(for: .expanded)
        return VStack(spacing: 0) {
            Color.clear.frame(height: viewModel.collapsedNotchHeight)
            expandedScroll
        }
        .frame(width: size.width, height: size.height)
        .background(NotchIslandBackground(state: .expanded))
        .onHover { hovering in
            if !hovering { viewModel.handle(.hoverExit) }
        }
    }

    private var expandedScroll: some View {
        ScrollView(.vertical) {
            expandedSurface
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    viewModel.expandedContentHeight = height
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.never)
    }

    private var expandedSurface: some View {
        let sections = settings.visibleSections
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(sections) { section in
                sectionBody(section)
                if section != sections.last {
                    Divider().overlay(Color.white.opacity(0.08))
                }
            }
        }
        .padding(16)
        .onExitCommand { viewModel.handle(.escape) }
        .task {
            await calendar.requestAccess()
        }
        .onDisappear {
            commandBar.reset()
            gearHover = false
        }
    }

    @ViewBuilder
    private func sectionBody(_ section: ExpandedSection) -> some View {
        switch section {
        case .nowPlaying:
            NowPlayingExpandedView(model: nowPlaying, showVisualizer: settings.visualizerEnabled)
        case .activities:
            ActivitiesExpandedView(center: activities)
        case .commandBar:
            CommandBarView(viewModel: commandBar)
        case .calendar:
            CalendarAgendaView(model: calendar, now: clock.now)
        case .shelf:
            ShelfView(store: shelf)
        case .statusRow:
            statusRow
        }
    }

    private var statusRow: some View {
        HStack(alignment: .center, spacing: 12) {
            ClockView(model: clock)
            Spacer(minLength: 8)
            if settings.privacyIndicatorsEnabled && (hud.cameraActive || hud.microphoneActive) {
                PrivacyDotsView(cameraActive: hud.cameraActive, microphoneActive: hud.microphoneActive)
            }
            BatteryView(monitor: battery)
            SettingsLink {
                Image(systemName: "gearshape")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(gearHover ? Color.primary : Color.secondary)
                    .scaleEffect(gearHover ? 1.1 : 1.0)
            }
            .buttonStyle(.plain)
            .onHover { gearHover = $0 }
            .animation(NotchMotion.micro, value: gearHover)
            .help("Settings")
            .accessibilityLabel("Open Settings")
        }
    }
}

#Preview {
    NotchView(
        viewModel: NotchViewModel(),
        battery: BatteryMonitor(),
        clock: ClockModel(),
        calendar: CalendarModel(),
        shelf: ShelfStore(),
        nowPlaying: NowPlayingModel(),
        hud: HUDController(),
        activities: ActivityCenter()
    )
    .frame(width: 480, height: 420)
    .background(Color.gray)
}
