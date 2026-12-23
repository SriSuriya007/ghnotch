import XCTest
@testable import gh_notch

final class FullscreenLogicTests: XCTestCase {

    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func testDetectsFullscreenThirdPartyWindow() {
        let game = FullscreenLogic.WindowSample(
            ownerBundleID: "com.valvesoftware.steam.game",
            bounds: screen,
            layer: 0
        )
        XCTAssertTrue(
            FullscreenLogic.hasFullscreenWindow(
                windows: [game],
                screenFrames: [screen],
                ownBundleID: "company.gh.notch"
            )
        )
    }

    func testIgnoresFinderDockAndSelfWindows() {
        let ignored = [
            FullscreenLogic.WindowSample(ownerBundleID: "com.apple.finder", bounds: screen, layer: 0),
            FullscreenLogic.WindowSample(ownerBundleID: "com.apple.dock", bounds: screen, layer: 0),
            FullscreenLogic.WindowSample(ownerBundleID: "company.gh.notch", bounds: screen, layer: 0)
        ]
        XCTAssertFalse(
            FullscreenLogic.hasFullscreenWindow(
                windows: ignored,
                screenFrames: [screen],
                ownBundleID: "company.gh.notch"
            )
        )
    }

    func testIgnoresNonLayerZeroOrPartialWindows() {
        let partial = FullscreenLogic.WindowSample(
            ownerBundleID: "com.example.app",
            bounds: CGRect(x: 0, y: 0, width: 1000, height: 700),
            layer: 0
        )
        let overlay = FullscreenLogic.WindowSample(
            ownerBundleID: "com.example.overlay",
            bounds: screen,
            layer: 25
        )
        XCTAssertFalse(
            FullscreenLogic.hasFullscreenWindow(
                windows: [partial, overlay],
                screenFrames: [screen],
                ownBundleID: "company.gh.notch"
            )
        )
    }

    func testZeroSizedOrEmptyScreensReturnFalse() {
        let game = FullscreenLogic.WindowSample(ownerBundleID: "com.example.game", bounds: screen, layer: 0)
        XCTAssertFalse(FullscreenLogic.hasFullscreenWindow(windows: [game], screenFrames: [], ownBundleID: nil))
        XCTAssertFalse(
            FullscreenLogic.hasFullscreenWindow(windows: [game], screenFrames: [.zero], ownBundleID: nil)
        )
    }

    func testNearlyFullBorderlessWindowMatchesThreshold() {
        // Covers ~98.6% of the display (small notch inset trimmed off).
        let borderless = FullscreenLogic.WindowSample(
            ownerBundleID: "com.example.game",
            bounds: CGRect(x: 0, y: 0, width: 1512, height: 969),
            layer: 0
        )
        XCTAssertTrue(
            FullscreenLogic.hasFullscreenWindow(
                windows: [borderless],
                screenFrames: [screen],
                ownBundleID: "company.gh.notch"
            )
        )
    }
}
