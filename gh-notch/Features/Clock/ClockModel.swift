import AppKit
import Foundation
import Observation

/// Observable clock: current time + localized date, aligned to the minute
/// boundary so idle wakeups and SwiftUI invalidations drop by ~60× compared to
/// a 1-second poll (the UI displays `HHmm`). Resyncs immediately on system wake.
@Observable
@MainActor
final class ClockModel {

    private(set) var now: Date

    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored var onMinuteTick: ((Date) -> Void)?

    init(clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        self.now = clock()
    }

    // No deinit cleanup: app-lifetime model, stop() tears down (see
    // CalendarModel for the strict-concurrency rationale).

    /// Begin minute-aligned ticking and listen for wake-from-sleep.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        tick()
        scheduleNextMinuteTick()

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.tick()
                self.scheduleNextMinuteTick()
            }
        }
    }

    /// Stop ticking and remove wake observer.
    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
    }

    private func tick() {
        let current = clock()
        now = current
        onMinuteTick?(current)
    }

    /// Fire right after the next `:00` second mark (prevents drift and cuts
    /// wakeups from 3,600/hr to 60/hr).
    private func scheduleNextMinuteTick() {
        timer?.invalidate()
        let current = clock()
        let secondsIntoMinute = current.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
        let normalized = secondsIntoMinute >= 0 ? secondsIntoMinute : secondsIntoMinute + 60
        let delay = max(0.5, 60.05 - normalized)

        let next = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.tick()
                self.scheduleNextMinuteTick()
            }
        }
        next.tolerance = 0.25
        RunLoop.main.add(next, forMode: .common)
        self.timer = next
    }

    var timeText: String { ClockModel.timeFormatter.string(from: now) }
    var dateText: String { ClockModel.dateFormatter.string(from: now) }

    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("HHmm")
        return formatter
    }()

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return formatter
    }()
}
