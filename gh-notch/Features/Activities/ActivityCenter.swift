import AppKit
import Foundation
import Observation

/// Thin `@MainActor @Observable` shell over `ActivityCenterLogic`.
///
/// Uses an injected monotonic clock (`ProcessInfo.processInfo.systemUptime`) so
/// timers and expiries never jump on NTP/timezone adjustments. The ticker runs
/// ONLY while at least one timer or expiring activity is active — 0% CPU idle.
@Observable
@MainActor
final class ActivityCenter {

    private(set) var state: ActivityCenterLogic.State = .empty

    @ObservationIgnored var onActivityPosted: ((ActivityID) -> Void)?
    @ObservationIgnored var onActivityDismissed: ((ActivityID) -> Void)?
    @ObservationIgnored var onTimerCompleted: ((String) -> Void)?

    @ObservationIgnored private let now: () -> TimeInterval
    @ObservationIgnored private let downloadsWatcher = DownloadsWatcher()
    private typealias TimerSpec = (start: TimeInterval, duration: TimeInterval, label: String)
    @ObservationIgnored private var timerSpecs: [String: TimerSpec] = [:]
    @ObservationIgnored private var tickerTask: Task<Void, Never>?
    @ObservationIgnored private var soundOnTimerComplete = true
    @ObservationIgnored private var isStarted = false

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    var frontmost: Activity? {
        ActivityCenterLogic.frontmost(state)
    }

    var activeCount: Int { state.active.count }

    func setSoundOnTimerComplete(_ enabled: Bool) {
        soundOnTimerComplete = enabled
    }

    func start(downloadsEnabled: Bool) {
        guard !isStarted else { return }
        isStarted = true
        downloadsWatcher.onChange = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.applyDownloads(snapshot)
            }
        }
        setDownloadsWatcher(enabled: downloadsEnabled)
    }

    func stop() {
        isStarted = false
        tickerTask?.cancel()
        tickerTask = nil
        downloadsWatcher.stop()
    }

    func setDownloadsWatcher(enabled: Bool) {
        if enabled {
            downloadsWatcher.start()
        } else {
            downloadsWatcher.stop()
            removeActivity(id: "downloads.active")
        }
    }

    // MARK: - Activity mutations

    func post(_ activity: Activity) {
        state = ActivityCenterLogic.posting(activity, into: state)
        onActivityPosted?(ActivityID(raw: activity.id))
        updateTickerLoop()
    }

    func removeActivity(id: String) {
        let existed = state.active.contains { $0.id == id }
        guard existed else { return }
        timerSpecs.removeValue(forKey: id)
        state = ActivityCenterLogic.State(
            active: state.active.filter { $0.id != id },
            dismissed: state.dismissed.filter { $0.id != id },
            cycleIndex: 0
        )
        onActivityDismissed?(ActivityID(raw: id))
        updateTickerLoop()
    }

    func cycleForward() {
        state = ActivityCenterLogic.cycled(state, forward: true)
    }

    func cycleBackward() {
        state = ActivityCenterLogic.cycled(state, forward: false)
    }

    func dismissFrontmost() {
        guard let front = frontmost else { return }
        state = ActivityCenterLogic.dismissingFrontmost(state)
        onActivityDismissed?(ActivityID(raw: front.id))
        updateTickerLoop()
    }

    func restore(id: String) {
        let next = ActivityCenterLogic.restoring(id: id, in: state)
        guard next != state else { return }
        state = next
        if let front = frontmost {
            onActivityPosted?(ActivityID(raw: front.id))
        }
        updateTickerLoop()
    }

    // MARK: - Timers (powered by TimerParsing)

    @discardableResult
    func startTimer(duration: TimeInterval, label: String?) -> String {
        let clamped = min(max(1, duration), TimerParsing.maxDuration)
        let current = now()
        let id = "timer.\(UUID().uuidString)"
        let title = label?.isEmpty == false ? (label ?? "Timer") : "Timer"
        timerSpecs[id] = (start: current, duration: clamped, label: title)
        let activity = Activity(
            id: id,
            kind: .timer,
            priority: 60,
            title: title,
            subtitle: NowPlayingLogic.timeLabel(clamped),
            progress: 0,
            postedAt: current,
            expiresAt: current + clamped,
            dismissBehavior: .restorable
        )
        post(activity)
        return id
    }

    func clearTimers() {
        let ids = Array(timerSpecs.keys)
        for id in ids {
            removeActivity(id: id)
        }
    }

    // MARK: - System provider bridges

    func updateCalendarCountdown(events: [CalendarEvent], referenceDate: Date = Date()) {
        guard let next = CalendarLogic.nextEvent(events, now: referenceDate) else {
            removeActivity(id: "calendar.upcoming")
            return
        }
        let secondsUntil = next.start.timeIntervalSince(referenceDate)
        guard secondsUntil > 0, secondsUntil <= 15 * 60 else {
            removeActivity(id: "calendar.upcoming")
            return
        }
        let current = now()
        let activity = Activity(
            id: "calendar.upcoming",
            kind: .calendarCountdown,
            priority: 50,
            title: next.title,
            subtitle: CalendarFormatting.relative(for: next, now: referenceDate),
            progress: 1.0 - (secondsUntil / (15 * 60)),
            postedAt: current,
            expiresAt: current + secondsUntil,
            dismissBehavior: .restorable
        )
        // Skip noisy re-posting if unchanged title & subtitle.
        if let existing = state.active.first(where: { $0.id == "calendar.upcoming" }),
           existing.title == activity.title, existing.subtitle == activity.subtitle {
            return
        }
        post(activity)
    }

    func updateBatteryAlert(_ snapshot: BatterySnapshot) {
        guard snapshot.hasBattery, !snapshot.isPluggedIn, snapshot.percent <= 20 else {
            removeActivity(id: "battery.low")
            return
        }
        let priority = snapshot.percent <= 10 ? 90 : 40
        let activity = Activity(
            id: "battery.low",
            kind: .battery,
            priority: priority,
            title: "Low Battery · \(snapshot.percent)%",
            subtitle: snapshot.timeDescription ?? "Connect power soon",
            progress: Double(snapshot.percent) / 100.0,
            postedAt: now(),
            expiresAt: nil,
            dismissBehavior: .restorable
        )
        if let existing = state.active.first(where: { $0.id == "battery.low" }),
           existing.title == activity.title, existing.subtitle == activity.subtitle {
            return
        }
        post(activity)
    }

    private func applyDownloads(_ snapshot: DownloadsWatcher.Snapshot?) {
        guard let snapshot else {
            removeActivity(id: "downloads.active")
            return
        }
        let title = snapshot.count == 1 ? snapshot.firstName : "\(snapshot.count) Downloads"
        let activity = Activity(
            id: "downloads.active",
            kind: .download,
            priority: 30,
            title: title,
            subtitle: FileMetadata.humanSize(snapshot.totalBytes),
            progress: nil,
            postedAt: now(),
            expiresAt: nil,
            dismissBehavior: .restorable
        )
        post(activity)
    }

    // MARK: - Ticker (runs ONLY when timed activities exist)

    func tickOnce() {
        let current = now()
        var completedLabels: [String] = []
        var updatedActive = state.active

        for index in updatedActive.indices {
            let item = updatedActive[index]
            guard let spec = timerSpecs[item.id] else { continue }
            let elapsed = max(0, current - spec.start)
            let remaining = max(0, spec.duration - elapsed)
            updatedActive[index].progress = min(1, elapsed / spec.duration)
            updatedActive[index].subtitle = NowPlayingLogic.timeLabel(remaining)
            if remaining <= 0 {
                completedLabels.append(spec.label)
                timerSpecs.removeValue(forKey: item.id)
            }
        }

        state.active = updatedActive
        state = ActivityCenterLogic.expiring(state, now: current)

        for label in completedLabels {
            if soundOnTimerComplete {
                NSSound(named: "Glass")?.play()
            }
            onTimerCompleted?(label)
        }
        updateTickerLoop()
    }

    private func updateTickerLoop() {
        let needsTick = !timerSpecs.isEmpty || state.active.contains { $0.expiresAt != nil }
        guard needsTick else {
            tickerTask?.cancel()
            tickerTask = nil
            return
        }
        guard tickerTask == nil else { return }
        tickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { break }
                self.tickOnce()
            }
        }
    }
}
