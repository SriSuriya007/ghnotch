import XCTest
@testable import gh_notch

@MainActor
final class ActivityCenterTests: XCTestCase {

    func testStartTimerProgressesAndCompletes() {
        var uptime: TimeInterval = 100
        let center = ActivityCenter(now: { uptime })
        var completed: [String] = []
        center.onTimerCompleted = { completed.append($0) }

        let id = center.startTimer(duration: 10, label: "Tea")
        XCTAssertEqual(center.frontmost?.id, id)
        XCTAssertEqual(center.frontmost?.title, "Tea")
        XCTAssertEqual(center.frontmost?.progress, 0)

        uptime = 105
        center.tickOnce()
        XCTAssertEqual(center.frontmost?.progress ?? -1, 0.5, accuracy: 0.001)
        XCTAssertEqual(center.frontmost?.subtitle, "0:05")

        uptime = 110
        center.tickOnce()
        XCTAssertTrue(center.state.active.isEmpty)
        XCTAssertEqual(completed, ["Tea"])
        center.stop()
    }

    func testDismissAndRestoreTimerActivity() {
        let center = ActivityCenter(now: { 50 })
        let id = center.startTimer(duration: 60, label: "Focus")
        center.dismissFrontmost()
        XCTAssertTrue(center.state.active.isEmpty)
        XCTAssertEqual(center.state.dismissed.map(\.id), [id])

        center.restore(id: id)
        XCTAssertEqual(center.frontmost?.id, id)
        XCTAssertTrue(center.state.dismissed.isEmpty)
        center.stop()
    }

    func testBatteryAlertPostsAndClearsWhenPluggedIn() {
        let center = ActivityCenter(now: { 10 })
        center.updateBatteryAlert(
            BatterySnapshot(percent: 15, isCharging: false, isPluggedIn: false, minutesRemaining: 30, hasBattery: true)
        )
        XCTAssertEqual(center.frontmost?.kind, .battery)

        center.updateBatteryAlert(
            BatterySnapshot(percent: 15, isCharging: true, isPluggedIn: true, minutesRemaining: 60, hasBattery: true)
        )
        XCTAssertNil(center.frontmost)
        center.stop()
    }

    func testCalendarCountdownShowsWithinFifteenMinutes() {
        let center = ActivityCenter(now: { 10 })
        let ref = Date(timeIntervalSince1970: 1_000)
        let soon = CalendarEvent(
            id: "e1",
            title: "Sync",
            start: ref.addingTimeInterval(300),
            end: ref.addingTimeInterval(1_800),
            isAllDay: false
        )
        center.updateCalendarCountdown(events: [soon], referenceDate: ref)
        XCTAssertEqual(center.frontmost?.kind, .calendarCountdown)
        XCTAssertEqual(center.frontmost?.title, "Sync")

        let far = CalendarEvent(
            id: "e2",
            title: "Later",
            start: ref.addingTimeInterval(3_600),
            end: ref.addingTimeInterval(5_400),
            isAllDay: false
        )
        center.updateCalendarCountdown(events: [far], referenceDate: ref)
        XCTAssertNil(center.frontmost)
        center.stop()
    }
}
