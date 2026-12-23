import Foundation
import Observation

/// Observable, persisted app-level settings (feature toggles, display options).
///
/// Deliberately separate from `SettingsStore` (the AI command bar's endpoint +
/// Keychain store): these are plain `UserDefaults` booleans/lists under
/// namespaced keys (`feature.*`, `display.*`). Injectable defaults for tests.
@MainActor
@Observable
final class AppSettingsStore {

    /// Shared instance used by the panel and the Settings window.
    static let shared = AppSettingsStore()

    /// Sections the user has switched off (persisted as raw strings; unknown
    /// values are dropped on load). Always-on sections are filtered back in by
    /// `SectionsLogic.visibleSections` regardless of this set.
    var disabledSections: Set<ExpandedSection> {
        didSet { persistDisabledSections() }
    }

    /// Collapsed look: `true` keeps the v0.3 transparent menu-bar blend;
    /// `false` draws the island pill even when collapsed (the morph-native
    /// look). Slice E adds the Settings UI.
    var blendCollapsed: Bool {
        didSet { defaults.set(blendCollapsed, forKey: Keys.blendCollapsed) }
    }

    /// Which displays host a panel. `PanelManager` observes and rebuilds.
    var showOnDisplays: ShowOnDisplays {
        didSet { defaults.set(showOnDisplays.rawValue, forKey: Keys.showOnDisplays) }
    }

    /// Seconds the pointer must dwell on the notch before hover expands the
    /// panel — kills accidental expansions from crossing the screen top.
    var hoverDwell: TimeInterval {
        didSet {
            let clamped = Self.clampDwell(hoverDwell)
            if hoverDwell != clamped { hoverDwell = clamped } // in-didSet assignment does not recurse
            defaults.set(hoverDwell, forKey: Keys.hoverDwell)
        }
    }

    /// Manual notch/pill width in points; nil = automatic (sampled).
    var notchWidthOverride: Double? {
        didSet {
            if let notchWidthOverride {
                defaults.set(notchWidthOverride, forKey: Keys.notchWidthOverride)
            } else {
                defaults.removeObject(forKey: Keys.notchWidthOverride)
            }
        }
    }

    /// Expanded content height cap as a fraction of screen height (0.35...0.9).
    var expandedHeightFraction: Double {
        didSet {
            let clamped = Self.clamp(expandedHeightFraction, min: 0.35, max: 0.9, fallback: 0.6)
            if expandedHeightFraction != clamped { expandedHeightFraction = clamped }
            defaults.set(expandedHeightFraction, forKey: Keys.expandedHeightFraction)
        }
    }

    /// Shelf item limit (`0` = unlimited).
    var shelfMaxItems: Int {
        didSet {
            let clamped = max(0, shelfMaxItems)
            if shelfMaxItems != clamped { shelfMaxItems = clamped }
            defaults.set(shelfMaxItems, forKey: Keys.shelfMaxItems)
        }
    }

    /// Opt-in CGEvent media-key interception (requires Accessibility TCC).
    var hudInterceptionEnabled: Bool {
        didSet { defaults.set(hudInterceptionEnabled, forKey: Keys.hudInterceptionEnabled) }
    }

    /// Auto-dismiss durations (seconds) for transient islands.
    var hudDuration: Double {
        didSet {
            let clamped = Self.clamp(hudDuration, min: 0.5, max: 5.0, fallback: 1.5)
            if hudDuration != clamped { hudDuration = clamped }
            defaults.set(hudDuration, forKey: Keys.hudDuration)
        }
    }

    var peekDuration: Double {
        didSet {
            let clamped = Self.clamp(peekDuration, min: 0.5, max: 6.0, fallback: 2.0)
            if peekDuration != clamped { peekDuration = clamped }
            defaults.set(peekDuration, forKey: Keys.peekDuration)
        }
    }

    var activityDuration: Double {
        didSet {
            let clamped = Self.clamp(activityDuration, min: 1.0, max: 15.0, fallback: 5.0)
            if activityDuration != clamped { activityDuration = clamped }
            defaults.set(activityDuration, forKey: Keys.activityDuration)
        }
    }

    var visualizerEnabled: Bool {
        didSet { defaults.set(visualizerEnabled, forKey: Keys.visualizerEnabled) }
    }

    var downloadsWatcherEnabled: Bool {
        didSet { defaults.set(downloadsWatcherEnabled, forKey: Keys.downloadsWatcherEnabled) }
    }

    var privacyIndicatorsEnabled: Bool {
        didSet { defaults.set(privacyIndicatorsEnabled, forKey: Keys.privacyIndicatorsEnabled) }
    }

    var soundOnTimerComplete: Bool {
        didSet { defaults.set(soundOnTimerComplete, forKey: Keys.soundOnTimerComplete) }
    }

    var commandHistoryEnabled: Bool {
        didSet { defaults.set(commandHistoryEnabled, forKey: Keys.commandHistoryEnabled) }
    }

    /// Optional explicit path to a `mediaremote-adapter` binary (empty = auto).
    var adapterPath: String {
        didSet { defaults.set(adapterPath, forKey: Keys.adapterPath) }
    }

    /// Manual lightweight/game mode override (pauses background polling & visualizer).
    var gameModeEnabled: Bool {
        didSet { defaults.set(gameModeEnabled, forKey: Keys.gameModeEnabled) }
    }

    /// Automatically enter lightweight mode whenever a fullscreen app/game is active.
    var autoGameModeInFullscreen: Bool {
        didSet { defaults.set(autoGameModeInFullscreen, forKey: Keys.autoGameModeInFullscreen) }
    }

    /// Order the panel out in fullscreen (0 WindowServer compositing overhead).
    var hideInFullscreen: Bool {
        didSet { defaults.set(hideInFullscreen, forKey: Keys.hideInFullscreen) }
    }

    /// Block accidental top-edge hover expansions during fullscreen apps/games.
    var suppressHoverInFullscreen: Bool {
        didSet { defaults.set(suppressHoverInFullscreen, forKey: Keys.suppressHoverInFullscreen) }
    }

    var transientDurations: TransientDurations {
        TransientDurations(peek: peekDuration, hud: hudDuration, activity: activityDuration)
    }

    /// Sections to render right now, in order.
    var visibleSections: [ExpandedSection] {
        SectionsLogic.visibleSections(disabled: disabledSections)
    }

    func setSection(_ section: ExpandedSection, enabled: Bool) {
        if enabled {
            disabledSections.remove(section)
        } else if !section.isAlwaysOn {
            disabledSections.insert(section)
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    private enum Keys {
        static let disabledSections = "feature.sections.disabled"
        static let blendCollapsed = "display.blendCollapsed"
        static let showOnDisplays = "display.showOn"
        static let hoverDwell = "display.hoverDwell"
        static let notchWidthOverride = "display.notchWidthOverride"
        static let expandedHeightFraction = "display.expandedHeightFraction"
        static let shelfMaxItems = "feature.shelf.maxItems"
        static let hudInterceptionEnabled = "feature.hud.interceptionEnabled"
        static let hudDuration = "feature.hud.duration"
        static let peekDuration = "feature.peek.duration"
        static let activityDuration = "feature.activity.duration"
        static let visualizerEnabled = "feature.nowPlaying.visualizer"
        static let downloadsWatcherEnabled = "feature.activities.downloads"
        static let privacyIndicatorsEnabled = "feature.hud.privacyIndicators"
        static let soundOnTimerComplete = "feature.activities.timerSound"
        static let commandHistoryEnabled = "feature.commandBar.history"
        static let adapterPath = "feature.nowPlaying.adapterPath"
        static let gameModeEnabled = "perf.gameModeEnabled"
        static let autoGameModeInFullscreen = "perf.autoGameModeInFullscreen"
        static let hideInFullscreen = "perf.hideInFullscreen"
        static let suppressHoverInFullscreen = "perf.suppressHoverInFullscreen"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let raw = defaults.stringArray(forKey: Keys.disabledSections) ?? []
        self.disabledSections = SectionsLogic.disabledSet(fromRawValues: raw)
        self.blendCollapsed = defaults.object(forKey: Keys.blendCollapsed) as? Bool ?? true
        self.showOnDisplays = defaults.string(forKey: Keys.showOnDisplays)
            .flatMap(ShowOnDisplays.init(rawValue:)) ?? .builtInOnly
        let dwell = defaults.object(forKey: Keys.hoverDwell) as? Double
        self.hoverDwell = dwell.map(Self.clampDwell) ?? NotchMotion.defaultHoverDwell
        self.notchWidthOverride = defaults.object(forKey: Keys.notchWidthOverride) as? Double
        let heightFrac = defaults.object(forKey: Keys.expandedHeightFraction) as? Double
        self.expandedHeightFraction = heightFrac.map { Self.clamp($0, min: 0.35, max: 0.9, fallback: 0.6) } ?? 0.6
        self.shelfMaxItems = max(0, defaults.object(forKey: Keys.shelfMaxItems) as? Int ?? 0)
        self.hudInterceptionEnabled = defaults.object(forKey: Keys.hudInterceptionEnabled) as? Bool ?? false
        let hudDur = defaults.object(forKey: Keys.hudDuration) as? Double
        self.hudDuration = hudDur.map { Self.clamp($0, min: 0.5, max: 5.0, fallback: 1.5) } ?? 1.5
        let peekDur = defaults.object(forKey: Keys.peekDuration) as? Double
        self.peekDuration = peekDur.map { Self.clamp($0, min: 0.5, max: 6.0, fallback: 2.0) } ?? 2.0
        let actDur = defaults.object(forKey: Keys.activityDuration) as? Double
        self.activityDuration = actDur.map { Self.clamp($0, min: 1.0, max: 15.0, fallback: 5.0) } ?? 5.0
        self.visualizerEnabled = defaults.object(forKey: Keys.visualizerEnabled) as? Bool ?? true
        self.downloadsWatcherEnabled = defaults.object(forKey: Keys.downloadsWatcherEnabled) as? Bool ?? true
        self.privacyIndicatorsEnabled = defaults.object(forKey: Keys.privacyIndicatorsEnabled) as? Bool ?? true
        self.soundOnTimerComplete = defaults.object(forKey: Keys.soundOnTimerComplete) as? Bool ?? true
        self.commandHistoryEnabled = defaults.object(forKey: Keys.commandHistoryEnabled) as? Bool ?? true
        self.adapterPath = defaults.string(forKey: Keys.adapterPath) ?? ""
        self.gameModeEnabled = defaults.object(forKey: Keys.gameModeEnabled) as? Bool ?? false
        self.autoGameModeInFullscreen = defaults.object(forKey: Keys.autoGameModeInFullscreen) as? Bool ?? true
        self.hideInFullscreen = defaults.object(forKey: Keys.hideInFullscreen) as? Bool ?? false
        self.suppressHoverInFullscreen = defaults.object(forKey: Keys.suppressHoverInFullscreen) as? Bool ?? true
    }

    /// Hover-dwell is bounded to [0, 0.5]s — enforced identically on load and on
    /// assignment so an out-of-range write can't persist a bad value until relaunch.
    private static func clampDwell(_ seconds: TimeInterval) -> TimeInterval {
        clamp(seconds, min: 0.0, max: 0.5, fallback: NotchMotion.defaultHoverDwell)
    }

    private static func clamp(_ value: Double, min lower: Double, max upper: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return Swift.min(Swift.max(value, lower), upper)
    }

    private func persistDisabledSections() {
        defaults.set(SectionsLogic.rawValues(from: disabledSections), forKey: Keys.disabledSections)
    }
}
