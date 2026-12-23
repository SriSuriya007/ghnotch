import AppKit
import Observation
import SwiftUI

/// Owns one notch panel (+ view model + gesture monitor) per selected screen,
/// tearing down and rebuilding ONLY when the display configuration or
/// `showOnDisplays` mode changes. Width, height cap, durations, and feature
/// settings update live in place with zero window flicker.
///
/// System-wide feature models live here (single instance, single observer set,
/// single disk writer for the shelf).
@MainActor
final class PanelManager {

    let battery = BatteryMonitor()
    let clock = ClockModel()
    let calendar = CalendarModel()
    let shelf = ShelfStore()
    let nowPlaying = NowPlayingModel()
    let hud = HUDController()
    let activities = ActivityCenter()
    let fullscreen = FullscreenMonitor()

    private let settings: AppSettingsStore
    private var panels: [NotchPanel] = []
    private var viewModels: [NotchViewModel] = []
    private var monitors: [GestureMonitor] = []
    private var rebuildTask: Task<Void, Never>?
    private var lastDisplayMode: ShowOnDisplays?
    private var lastAdapterPath = ""
    private var isLowPowerActive = false

    init(settings: AppSettingsStore = .shared) {
        self.settings = settings
    }

    func start() {
        shelf.maxItems = settings.shelfMaxItems
        lastDisplayMode = settings.showOnDisplays
        lastAdapterPath = settings.adapterPath
        nowPlaying.updateAdapterPath(settings.adapterPath)
        nowPlaying.setVisualizerEnabled(settings.visualizerEnabled)
        activities.setSoundOnTimerComplete(settings.soundOnTimerComplete)

        wireFeatureEvents()

        fullscreen.onChange = { [weak self] _ in
            self?.applyPerformancePolicy()
        }
        fullscreen.start()

        battery.start()
        clock.start()
        calendar.start()
        nowPlaying.start()
        hud.start(
            interceptionEnabled: settings.hudInterceptionEnabled,
            privacyEnabled: settings.privacyIndicatorsEnabled
        )
        activities.start(downloadsEnabled: settings.downloadsWatcherEnabled)

        rebuild()
        applyPerformancePolicy()
        observeSettings()
    }

    /// Debounced rebuild — `didChangeScreenParametersNotification` fires in
    /// bursts during display reconfiguration.
    func scheduleRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.rebuild()
            self?.fullscreen.scheduleEvaluation()
        }
    }

    func rebuild() {
        teardownPanels()

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let descriptors = screens.map(ScreenDescriptor.init(screen:))

        for index in DisplaySelection.targetIndices(of: descriptors, mode: settings.showOnDisplays) {
            let screen = screens[index]
            let viewModel = NotchViewModel(durations: settings.transientDurations)
            viewModel.notchWidthOverride = settings.notchWidthOverride.map { CGFloat($0) }
            viewModel.expandedHeightFraction = CGFloat(settings.expandedHeightFraction)

            let panel = NotchPanel(viewModel: viewModel)
            viewModel.onStateChange = { [weak self, weak panel] state in
                panel?.updateClickAwayMonitor(isExpanded: state == .expanded)
                self?.syncVisualizerVisibility()
            }
            panel.attachContent(NotchView(
                viewModel: viewModel,
                battery: battery,
                clock: clock,
                calendar: calendar,
                shelf: shelf,
                nowPlaying: nowPlaying,
                hud: hud,
                activities: activities
            ))
            viewModel.update(geometry: .sample(screen), screenFrame: screen.frame)
            panel.orderFrontRegardless()

            let monitor = GestureMonitor(viewModel: viewModel, panel: panel) { [weak self] direction in
                self?.handleHorizontalSwipe(direction, in: viewModel)
            }
            monitor.start()

            panels.append(panel)
            viewModels.append(viewModel)
            monitors.append(monitor)
        }
        applyPerformancePolicy()
        syncVisualizerVisibility()
    }

    func stop() {
        rebuildTask?.cancel()
        teardownPanels()
        fullscreen.stop()
        battery.stop()
        clock.stop()
        calendar.stop()
        nowPlaying.stop()
        hud.stop()
        activities.stop()
    }

    // MARK: - Feature wiring

    private func wireFeatureEvents() {
        nowPlaying.onTrackChange = { [weak self] state in
            guard let self, !self.isLowPowerActive, let id = state.trackIdentity else { return }
            self.broadcast(.peekPosted(PeekContent(id: id)))
        }
        hud.onHUD = { [weak self] event in
            self?.broadcast(.hudEvent(event.kind))
        }
        activities.onActivityPosted = { [weak self] id in
            self?.broadcast(.activityPosted(id))
        }
        activities.onActivityDismissed = { [weak self] id in
            self?.broadcast(.activityDismissed(id))
        }
        activities.onTimerCompleted = { [weak self] label in
            guard let self else { return }
            let notice = Activity(
                id: "timer.done.\(UUID().uuidString)",
                kind: .timer,
                priority: 100,
                title: "\(label) done",
                subtitle: "Time's up",
                progress: 1.0,
                postedAt: ProcessInfo.processInfo.systemUptime,
                expiresAt: ProcessInfo.processInfo.systemUptime + 4.0,
                dismissBehavior: .remove
            )
            self.activities.post(notice)
        }
        battery.onSnapshotChange = { [weak self] previous, next in
            guard let self else { return }
            self.activities.updateBatteryAlert(next)
            if previous.isCharging != next.isCharging && next.hasBattery {
                self.hud.publishCharging(isCharging: next.isCharging, percent: next.percent)
            }
        }
        calendar.onAgendaChange = { [weak self] events in
            guard let self else { return }
            self.activities.updateCalendarCountdown(events: events, referenceDate: self.clock.now)
        }
        clock.onMinuteTick = { [weak self] now in
            guard let self else { return }
            self.activities.updateCalendarCountdown(events: self.calendar.agenda, referenceDate: now)
        }
    }

    private func handleHorizontalSwipe(_ direction: SwipeDirection, in viewModel: NotchViewModel) {
        if case .activity = viewModel.state {
            if direction == .left { activities.cycleForward() }
            if direction == .right { activities.cycleBackward() }
            return
        }
        guard nowPlaying.state.hasTrack else { return }
        if direction == .left { nowPlaying.nextTrack() }
        if direction == .right { nowPlaying.previousTrack() }
    }

    private func broadcast(_ event: NotchEvent) {
        for viewModel in viewModels {
            viewModel.handle(event)
        }
    }

    private func teardownPanels() {
        monitors.forEach { $0.stop() }
        panels.forEach { $0.close() } // isReleasedWhenClosed=false: ARC owns them
        monitors.removeAll()
        panels.removeAll()
        viewModels.removeAll()
    }

    /// Re-arm-on-fire observation of live-updatable settings. Rebuilds windows
    /// ONLY when `showOnDisplays` actually changes — width/height/duration
    /// sliders apply instantaneously with zero flicker.
    private func observeSettings() {
        withObservationTracking {
            _ = settings.showOnDisplays
            _ = settings.notchWidthOverride
            _ = settings.expandedHeightFraction
            _ = settings.shelfMaxItems
            _ = settings.hudInterceptionEnabled
            _ = settings.hudDuration
            _ = settings.peekDuration
            _ = settings.activityDuration
            _ = settings.visualizerEnabled
            _ = settings.downloadsWatcherEnabled
            _ = settings.privacyIndicatorsEnabled
            _ = settings.soundOnTimerComplete
            _ = settings.adapterPath
            _ = settings.gameModeEnabled
            _ = settings.autoGameModeInFullscreen
            _ = settings.hideInFullscreen
            _ = settings.suppressHoverInFullscreen
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyLiveSettings()
                self.observeSettings()
            }
        }
    }

    private func applyLiveSettings() {
        let override = settings.notchWidthOverride.map { CGFloat($0) }
        let heightFraction = CGFloat(settings.expandedHeightFraction)
        let durations = settings.transientDurations
        for viewModel in viewModels {
            viewModel.notchWidthOverride = override
            viewModel.expandedHeightFraction = heightFraction
            viewModel.durations = durations
        }
        shelf.maxItems = settings.shelfMaxItems
        nowPlaying.setVisualizerEnabled(settings.visualizerEnabled)
        hud.setInterception(enabled: settings.hudInterceptionEnabled)
        hud.setPrivacyMonitoring(enabled: settings.privacyIndicatorsEnabled)
        activities.setDownloadsWatcher(enabled: settings.downloadsWatcherEnabled)
        activities.setSoundOnTimerComplete(settings.soundOnTimerComplete)

        if settings.adapterPath != lastAdapterPath {
            lastAdapterPath = settings.adapterPath
            nowPlaying.updateAdapterPath(settings.adapterPath)
        }
        if settings.showOnDisplays != lastDisplayMode {
            lastDisplayMode = settings.showOnDisplays
            scheduleRebuild()
        }
        applyPerformancePolicy()
    }

    /// Keep background CPU, wakeups, and WindowServer compositing minimal in
    /// manual Game Mode or fullscreen apps/games.
    private func applyPerformancePolicy() {
        let inFullscreen = fullscreen.isFullscreenActive
        let lowPower = settings.gameModeEnabled || (settings.autoGameModeInFullscreen && inFullscreen)
        isLowPowerActive = lowPower
        let hidePanels = inFullscreen && settings.hideInFullscreen
        let suppressHover = lowPower || (inFullscreen && settings.suppressHoverInFullscreen)

        nowPlaying.setLowPowerMode(lowPower)
        hud.setLowPowerMode(lowPower)
        for viewModel in viewModels {
            viewModel.hoverSuppressed = suppressHover
        }
        for panel in panels {
            if hidePanels {
                if panel.isVisible { panel.orderOut(nil) }
            } else if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        }
        syncVisualizerVisibility()
    }

    private func syncVisualizerVisibility() {
        let anyShowingMedia = viewModels.contains { vm in
            switch vm.state {
            case .peek, .expanded:
                return true
            case .collapsed, .hud, .activity:
                return false
            }
        }
        nowPlaying.setPresentationVisible(anyShowingMedia)
    }
}

extension ScreenDescriptor {
    @MainActor
    init(screen: NSScreen) {
        let screenNumberKey = NSDeviceDescriptionKey("NSScreenNumber")
        let displayID = (screen.deviceDescription[screenNumberKey] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
        self.init(
            isBuiltIn: displayID.map { CGDisplayIsBuiltin($0) != 0 } ?? false,
            hasNotch: screen.safeAreaInsets.top > 0,
            isMenuBarPrimary: screen.frame.origin == .zero
        )
    }
}
