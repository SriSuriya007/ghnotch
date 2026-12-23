import AppKit
import Observation
import SwiftUI

/// System-wide now-playing controller built on `NowPlayingSourceSelection`,
/// `NowPlayingLogic`, and `VisualizerLogic`.
///
/// Key optimizations:
/// - Artwork `NSImage` decoding and dominant-color sampling are cached by
///   `NowPlayingLogic.artworkCacheKey` (stable across pause/scrub/poll).
/// - The visualizer timer runs ONLY while playing and visible — 0% CPU idle.
/// - Fallback chain automatically selects adapter → direct MediaRemote →
///   AppleScript (Music/Spotify).
@Observable
@MainActor
final class NowPlayingModel {

    private(set) var state: NowPlayingState = .idle
    private(set) var activeBackend: NowPlayingBackend?
    private(set) var capturedAt: Date = Date()
    private(set) var cachedArtwork: NSImage?
    private(set) var artworkAccent: Color = .white
    private(set) var visualizerBars: [Double] = Array(repeating: 0.1, count: 16)

    @ObservationIgnored var onTrackChange: ((NowPlayingState) -> Void)?
    @ObservationIgnored var onStateChange: ((NowPlayingState) -> Void)?

    @ObservationIgnored private var adapterSource: AdapterNowPlayingSource
    @ObservationIgnored private let directSource: DirectMediaRemoteSource
    @ObservationIgnored private let appleScriptSource: AppleScriptNowPlayingSource
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var visualizerTask: Task<Void, Never>?
    @ObservationIgnored private var cachedArtworkKey: String?
    @ObservationIgnored private var lastTrackIdentity: String?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var visualizerPhase: Double = 0
    @ObservationIgnored private var previousBars: [Double] = Array(repeating: 0.1, count: 16)
    @ObservationIgnored private let barCount = 16
    @ObservationIgnored private var isVisualizerVisible = true
    @ObservationIgnored private var isPresentationVisible = false
    @ObservationIgnored private var isLowPowerMode = false

    init(adapterPath: String = "") {
        self.adapterSource = AdapterNowPlayingSource(configuredPath: adapterPath)
        self.directSource = DirectMediaRemoteSource()
        self.appleScriptSource = AppleScriptNowPlayingSource()
    }

    var backendLabel: String {
        switch activeBackend {
        case .adapter: return "MediaRemote Adapter"
        case .directMediaRemote: return "MediaRemote"
        case .appleScript: return "Music / Spotify"
        case nil: return "Inactive"
        }
    }

    func updateAdapterPath(_ path: String) {
        adapterSource = AdapterNowPlayingSource(configuredPath: path)
        if isRunning {
            Task { await selectAndSubscribe() }
        }
    }

    func setVisualizerEnabled(_ enabled: Bool) {
        isVisualizerVisible = enabled
        updateVisualizerLoop()
    }

    /// Gate the visualizer loop so it runs ONLY when a panel actually shows
    /// media (`.peek` or `.expanded`) — 0 fps / 0% CPU when collapsed.
    func setPresentationVisible(_ visible: Bool) {
        guard isPresentationVisible != visible else { return }
        isPresentationVisible = visible
        updateVisualizerLoop()
    }

    /// Suspend background AppleScript polling and visualizer during fullscreen
    /// games or manual Low-Power Game Mode.
    func setLowPowerMode(_ enabled: Bool) {
        guard isLowPowerMode != enabled else { return }
        isLowPowerMode = enabled
        appleScriptSource.setSuspended(enabled)
        updateVisualizerLoop()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        Task { await selectAndSubscribe() }
    }

    func stop() {
        isRunning = false
        streamTask?.cancel()
        streamTask = nil
        visualizerTask?.cancel()
        visualizerTask = nil
        activeBackend = nil
    }

    // MARK: - Derived playback helpers

    func interpolatedElapsed(at date: Date = Date()) -> TimeInterval {
        NowPlayingLogic.interpolatedElapsed(state, sinceCapture: date.timeIntervalSince(capturedAt))
    }

    func progress(at date: Date = Date()) -> Double {
        NowPlayingLogic.progress(state, sinceCapture: date.timeIntervalSince(capturedAt))
    }

    // MARK: - Controls

    func playPause() {
        if activeBackend == .directMediaRemote, directSource.togglePlayPause() {
            state.isPlaying.toggle()
            capturedAt = Date()
            updateVisualizerLoop()
            return
        }
        appleScriptSource.playPause()
        state.isPlaying.toggle()
        capturedAt = Date()
        updateVisualizerLoop()
    }

    func nextTrack() {
        if activeBackend == .directMediaRemote, directSource.nextTrack() {
            return
        }
        appleScriptSource.nextTrack()
    }

    func previousTrack() {
        if activeBackend == .directMediaRemote, directSource.previousTrack() {
            return
        }
        appleScriptSource.previousTrack()
    }

    func seek(to seconds: TimeInterval) {
        let clamped = state.duration > 0 ? min(max(0, seconds), state.duration) : max(0, seconds)
        state.elapsed = clamped
        capturedAt = Date()
        appleScriptSource.seek(to: clamped)
    }

    // MARK: - Backend selection & streaming

    private func selectAndSubscribe() async {
        streamTask?.cancel()
        streamTask = nil

        let probes: [NowPlayingBackend: Bool] = [
            .adapter: await adapterSource.probe(),
            .directMediaRemote: await directSource.probe(),
            .appleScript: await appleScriptSource.probe()
        ]
        guard isRunning else { return }
        guard let selected = NowPlayingSourceSelection.select(probes: probes) else {
            activeBackend = nil
            return
        }
        activeBackend = selected

        let source: NowPlayingSource
        switch selected {
        case .adapter: source = adapterSource
        case .directMediaRemote: source = directSource
        case .appleScript: source = appleScriptSource
        }

        streamTask = Task { [weak self] in
            for await snapshot in source.updates {
                guard let self, !Task.isCancelled else { break }
                self.apply(snapshot)
            }
            // If a higher-priority backend stops emitting, re-select smoothly.
            guard let self, self.isRunning, !Task.isCancelled else { return }
            if selected != .appleScript {
                await self.selectAndSubscribe()
            }
        }
    }

    private func apply(_ snapshot: NowPlayingState) {
        let identity = snapshot.trackIdentity
        let changedTrack = identity != nil && identity != lastTrackIdentity
        if snapshot != state {
            state = snapshot
            capturedAt = Date()
            updateArtworkCache(for: snapshot)
            updateVisualizerLoop()
            onStateChange?(snapshot)
        }
        if changedTrack {
            lastTrackIdentity = identity
            onTrackChange?(snapshot)
        } else if identity == nil {
            lastTrackIdentity = nil
        }
    }

    private func updateArtworkCache(for snapshot: NowPlayingState) {
        let key = NowPlayingLogic.artworkCacheKey(snapshot)
        guard key != cachedArtworkKey else { return }
        cachedArtworkKey = key
        guard let data = snapshot.artworkData, let image = NSImage(data: data) else {
            cachedArtwork = nil
            artworkAccent = .white
            return
        }
        cachedArtwork = image
        artworkAccent = Self.sampleAccentColor(from: image) ?? .white
    }

    /// Downsample artwork to a tiny 8×8 RGBA bitmap once per track to compute a
    /// tasteful accent tint without burning CPU on full-res images.
    private static func sampleAccentColor(from image: NSImage) -> Color? {
        let size = 8
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else {
            return nil
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var redSum = 0.0
        var greenSum = 0.0
        var blueSum = 0.0
        var count = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3]) / 255.0
            if alpha < 0.2 { continue }
            redSum += Double(pixels[index]) / 255.0
            greenSum += Double(pixels[index + 1]) / 255.0
            blueSum += Double(pixels[index + 2]) / 255.0
            count += 1
        }
        guard count > 0 else { return nil }
        return Color(
            red: min(1, max(0.3, redSum / count)),
            green: min(1, max(0.3, greenSum / count)),
            blue: min(1, max(0.3, blueSum / count))
        )
    }

    // MARK: - Visualizer loop (visible + playing + non-game-mode only)

    private func updateVisualizerLoop() {
        let shouldAnimate = isRunning
            && isVisualizerVisible
            && isPresentationVisible
            && !isLowPowerMode
            && state.isPlaying
            && state.hasTrack
        guard shouldAnimate else {
            visualizerTask?.cancel()
            visualizerTask = nil
            let quiet = Array(repeating: 0.08, count: barCount)
            if visualizerBars != quiet { visualizerBars = quiet }
            previousBars = quiet
            return
        }
        guard visualizerTask == nil else { return }
        visualizerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                self.stepVisualizer()
                try? await Task.sleep(nanoseconds: 83_000_000) // ~12 fps: crisp & low-power
            }
        }
    }

    private func stepVisualizer() {
        visualizerPhase += 0.28
        let raw = (0..<barCount).map { idx -> Double in
            let offset = Double(idx) * 0.65
            let wave = 0.5 + 0.35 * sin(visualizerPhase + offset)
                + 0.15 * cos(visualizerPhase * 1.7 - offset * 0.8)
            return max(0.08, wave)
        }
        let bucketed = VisualizerLogic.bucket(magnitudes: raw, bars: barCount)
        let smoothed = VisualizerLogic.smoothed(
            previous: previousBars,
            target: bucketed,
            attack: 0.6,
            release: 0.25
        )
        previousBars = smoothed
        visualizerBars = VisualizerLogic.normalized(smoothed, reference: 1.0)
    }
}
