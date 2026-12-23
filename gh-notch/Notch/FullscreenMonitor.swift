import AppKit
import CoreGraphics
import Foundation
import Observation

/// Pure geometry & bundle-id rules for detecting whether a fullscreen app or
/// game currently occupies a display. Kept free of AppKit/CGWindow calls so it
/// is exhaustively CI-testable.
enum FullscreenLogic {

    struct WindowSample: Equatable {
        let ownerBundleID: String?
        let bounds: CGRect
        let layer: Int
    }

    private static let ignoredBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.WindowManager",
        "com.apple.screencaptureui"
    ]

    /// True when any layer-0 window belonging to a non-system app (and not our
    /// own bundle) covers at least 98% of one of the provided display frames.
    static func hasFullscreenWindow(
        windows: [WindowSample],
        screenFrames: [CGRect],
        ownBundleID: String?
    ) -> Bool {
        guard !screenFrames.isEmpty else { return false }
        for window in windows {
            guard window.layer == 0 else { continue }
            if let owner = window.ownerBundleID {
                if owner == ownBundleID || ignoredBundleIDs.contains(owner) {
                    continue
                }
            }
            for screen in screenFrames {
                guard screen.width > 0, screen.height > 0 else { continue }
                let overlap = window.bounds.intersection(screen)
                guard !overlap.isNull else { continue }
                let coverage = (overlap.width * overlap.height) / (screen.width * screen.height)
                if coverage >= 0.98 {
                    return true
                }
            }
        }
        return false
    }
}

/// Event-driven fullscreen/game detector. Fires ONLY on Space switches, app
/// activation changes, and display reconfiguration — zero continuous polling
/// loop, zero Accessibility permission required.
@Observable
@MainActor
final class FullscreenMonitor {

    private(set) var isFullscreenActive = false
    @ObservationIgnored var onChange: ((Bool) -> Void)?

    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var isStarted = false

    func start() {
        guard !isStarted else { return }
        isStarted = true
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleEvaluation()
                }
            }
            observers.append(token)
        }
        scheduleEvaluation()
    }

    func stop() {
        isStarted = false
        checkTask?.cancel()
        checkTask = nil
        let center = NSWorkspace.shared.notificationCenter
        for token in observers {
            center.removeObserver(token)
        }
        observers.removeAll()
        if isFullscreenActive {
            isFullscreenActive = false
            onChange?(false)
        }
    }

    /// Re-evaluate after display parameter changes or manually on demand.
    func scheduleEvaluation() {
        guard isStarted else { return }
        checkTask?.cancel()
        checkTask = Task { [weak self] in
            // Short coalesce so Space transitions settle before inspecting windows.
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, let self else { return }
            let active = self.evaluateCurrentWindows()
            if active != self.isFullscreenActive {
                self.isFullscreenActive = active
                self.onChange?(active)
            }
        }
    }

    private func evaluateCurrentWindows() -> Bool {
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? screens.first?.frame.height
        else {
            return false
        }
        // Convert AppKit bottom-left screen frames into CG top-left coordinates.
        let cgScreens = screens.map { screen -> CGRect in
            let frame = screen.frame
            return CGRect(
                x: frame.origin.x,
                y: primaryHeight - frame.maxY,
                width: frame.width,
                height: frame.height
            )
        }

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return false
        }

        let pidToBundle = Dictionary(
            NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0.bundleIdentifier) },
            uniquingKeysWith: { first, _ in first }
        )
        var samples: [FullscreenLogic.WindowSample] = []
        samples.reserveCapacity(rawList.count)

        for entry in rawList {
            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict)
            else {
                continue
            }
            let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? -1
            let bundleID = pidToBundle[pid].flatMap { $0 }
            samples.append(FullscreenLogic.WindowSample(
                ownerBundleID: bundleID,
                bounds: bounds,
                layer: layer
            ))
        }

        return FullscreenLogic.hasFullscreenWindow(
            windows: samples,
            screenFrames: cgScreens,
            ownBundleID: Bundle.main.bundleIdentifier
        )
    }
}
