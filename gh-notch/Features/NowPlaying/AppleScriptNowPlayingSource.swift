import AppKit
import Foundation

/// Zero-dependency fallback now-playing backend using `NSAppleScript` against
/// already-running Music.app or Spotify. Never launches a media app — checks
/// `NSWorkspace.shared.runningApplications` first.
///
/// Artwork bytes are fetched only when the track identity changes so periodic
/// polls stay cheap and never leak CPU or memory.
final class AppleScriptNowPlayingSource: NowPlayingSource {

    private let pollInterval: TimeInterval
    private let pausedPollInterval: TimeInterval = 5.0
    private let idleWaitInterval: TimeInterval = 15.0
    private let scriptQueue = DispatchQueue(label: "company.gh.notch.applescript", qos: .utility)
    private var lastArtworkKey: String?
    private var cachedArtwork: Data?
    private var isSuspended = false

    private enum PlayerApp: String {
        case music = "com.apple.Music"
        case spotify = "com.spotify.client"
    }

    init(pollInterval: TimeInterval = 2.0) {
        self.pollInterval = max(0.5, pollInterval)
    }

    func setSuspended(_ suspended: Bool) {
        isSuspended = suspended
    }

    func probe() async -> Bool {
        true // Always available on macOS as the clean fallback backend.
    }

    var updates: AsyncStream<NowPlayingState> {
        AsyncStream { continuation in
            let task = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { break }
                    if self.isSuspended {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        continue
                    }
                    let hasPlayer = await self.isAnySupportedPlayerRunning()
                    if !hasPlayer {
                        self.lastArtworkKey = nil
                        self.cachedArtwork = nil
                        continuation.yield(.idle)
                        // Zero AppleScript overhead while neither player is open.
                        try? await Task.sleep(nanoseconds: UInt64(self.idleWaitInterval * 1_000_000_000))
                        continue
                    }
                    let snapshot = await self.fetchCurrentState()
                    continuation.yield(snapshot)
                    let delay = snapshot.isPlaying ? self.pollInterval : self.pausedPollInterval
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func isAnySupportedPlayerRunning() async -> Bool {
        await MainActor.run {
            NSWorkspace.shared.runningApplications.contains { app in
                app.bundleIdentifier == PlayerApp.music.rawValue
                    || app.bundleIdentifier == PlayerApp.spotify.rawValue
            }
        }
    }

    func fetchCurrentState() async -> NowPlayingState {
        let running = await MainActor.run {
            Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        }
        return await withCheckedContinuation { continuation in
            scriptQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: .idle)
                    return
                }
                if running.contains(PlayerApp.music.rawValue),
                   let state = self.queryMusic() {
                    continuation.resume(returning: state)
                    return
                }
                if running.contains(PlayerApp.spotify.rawValue),
                   let state = self.querySpotify() {
                    continuation.resume(returning: state)
                    return
                }
                self.lastArtworkKey = nil
                self.cachedArtwork = nil
                continuation.resume(returning: .idle)
            }
        }
    }

    // MARK: - Playback controls

    func playPause() {
        runControl(music: "playpause", spotify: "playpause")
    }

    func nextTrack() {
        runControl(music: "next track", spotify: "next track")
    }

    func previousTrack() {
        runControl(music: "previous track", spotify: "previous track")
    }

    func seek(to seconds: TimeInterval) {
        let safe = max(0, seconds)
        guard safe.isFinite else { return }
        let value = String(format: "%.2f", safe)
        runControl(
            music: "set player position to \(value)",
            spotify: "set player position to \(value)"
        )
    }

    private func runControl(music: String, spotify: String) {
        Task { @MainActor in
            let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            scriptQueue.async { [weak self] in
                guard let self else { return }
                if running.contains(PlayerApp.music.rawValue) {
                    _ = self.execute("tell application \"Music\" to \(music)")
                } else if running.contains(PlayerApp.spotify.rawValue) {
                    _ = self.execute("tell application \"Spotify\" to \(spotify)")
                }
            }
        }
    }

    // MARK: - Player queries

    private func queryMusic() -> NowPlayingState? {
        let sep = "\u{1f}"
        let script = """
        tell application "Music"
            if player state is stopped then return ""
            set ps to "paused"
            if player state is playing then set ps to "playing"
            set tName to name of current track
            set tArtist to artist of current track
            set tAlbum to album of current track
            set tPos to player position as text
            set tDur to duration of current track as text
            return ps & "\(sep)" & tName & "\(sep)" & tArtist & "\(sep)" & tAlbum & "\(sep)" & tPos & "\(sep)" & tDur
        end tell
        """
        guard let output = execute(script)?.stringValue, !output.isEmpty else { return nil }
        let parts = output.components(separatedBy: sep)
        guard parts.count >= 6 else { return nil }
        let isPlaying = parts[0] == "playing"
        let elapsed = Self.parseLocalizedDouble(parts[4]) ?? 0
        let duration = Self.parseLocalizedDouble(parts[5]) ?? 0

        var state = NowPlayingState(
            title: parts[1],
            artist: parts[2],
            album: parts[3],
            elapsed: elapsed,
            duration: duration,
            isPlaying: isPlaying,
            bundleID: PlayerApp.music.rawValue
        )
        let key = NowPlayingLogic.artworkCacheKey(state)
        if key != lastArtworkKey {
            lastArtworkKey = key
            cachedArtwork = fetchMusicArtwork()
        }
        state.artworkData = cachedArtwork
        return state
    }

    private func querySpotify() -> NowPlayingState? {
        let sep = "\u{1f}"
        let script = """
        tell application "Spotify"
            if player state is stopped then return ""
            set ps to "paused"
            if player state is playing then set ps to "playing"
            set tName to name of current track
            set tArtist to artist of current track
            set tAlbum to album of current track
            set tPos to player position as text
            set tDur to ((duration of current track) / 1000) as text
            return ps & "\(sep)" & tName & "\(sep)" & tArtist & "\(sep)" & tAlbum & "\(sep)" & tPos & "\(sep)" & tDur
        end tell
        """
        guard let output = execute(script)?.stringValue, !output.isEmpty else { return nil }
        let parts = output.components(separatedBy: sep)
        guard parts.count >= 6 else { return nil }
        let isPlaying = parts[0] == "playing"
        let elapsed = Self.parseLocalizedDouble(parts[4]) ?? 0
        let duration = Self.parseLocalizedDouble(parts[5]) ?? 0

        let state = NowPlayingState(
            title: parts[1],
            artist: parts[2],
            album: parts[3],
            elapsed: elapsed,
            duration: duration,
            isPlaying: isPlaying,
            bundleID: PlayerApp.spotify.rawValue
        )
        let key = NowPlayingLogic.artworkCacheKey(state)
        if key != lastArtworkKey {
            lastArtworkKey = key
            cachedArtwork = fetchSpotifyArtwork()
        }
        var enriched = state
        enriched.artworkData = cachedArtwork
        return enriched
    }

    private func fetchMusicArtwork() -> Data? {
        let script = """
        tell application "Music"
            if (count of artworks of current track) > 0 then
                return raw data of artwork 1 of current track
            end if
        end tell
        """
        return execute(script)?.data
    }

    private func fetchSpotifyArtwork() -> Data? {
        let script = """
        tell application "Spotify"
            return artwork url of current track
        end tell
        """
        guard let rawURL = execute(script)?.stringValue,
              let url = URL(string: rawURL),
              url.scheme?.lowercased() == "https"
        else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    private func execute(_ source: String) -> NSAppleEventDescriptor? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var errorInfo: NSDictionary?
        let descriptor = script.executeAndReturnError(&errorInfo)
        return errorInfo == nil ? descriptor : nil
    }

    private static func parseLocalizedDouble(_ text: String) -> Double? {
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        return Double(normalized)
    }
}
