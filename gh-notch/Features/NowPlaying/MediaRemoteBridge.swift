import Darwin
import Foundation

/// Now-playing backend driven by an external `mediaremote-adapter` executable
/// (BSD-3-Clause, optional user-installed binary — never hard-required).
/// Reads JSON lines from stdout and merges diffs through `NowPlayingLogic`.
final class AdapterNowPlayingSource: NowPlayingSource {

    private let configuredPath: String

    init(configuredPath: String = "") {
        self.configuredPath = configuredPath
    }

    func resolvedExecutableURL() -> URL? {
        let fileManager = FileManager.default
        let trimmed = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, fileManager.isExecutableFile(atPath: trimmed) {
            return URL(fileURLWithPath: trimmed)
        }
        var candidates: [String] = []
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("mediaremote-adapter").path {
            candidates.append(bundled)
        }
        candidates.append("/opt/homebrew/bin/mediaremote-adapter")
        candidates.append("/usr/local/bin/mediaremote-adapter")
        return candidates
            .first { fileManager.isExecutableFile(atPath: $0) }
            .map(URL.init(fileURLWithPath:))
    }

    func probe() async -> Bool {
        resolvedExecutableURL() != nil
    }

    var updates: AsyncStream<NowPlayingState> {
        AsyncStream { continuation in
            guard let executable = self.resolvedExecutableURL() else {
                continuation.finish()
                return
            }
            let process = Process()
            let pipe = Pipe()
            process.executableURL = executable
            process.arguments = ["stream"]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice

            var current = NowPlayingState.idle
            var buffer = Data()

            pipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else {
                    handle.readabilityHandler = nil
                    continuation.finish()
                    return
                }
                buffer.append(chunk)
                while let newlineRange = buffer.firstRange(of: Data([0x0A])) {
                    let lineData = buffer.subdata(in: buffer.startIndex..<newlineRange.lowerBound)
                    buffer.removeSubrange(buffer.startIndex...newlineRange.lowerBound)
                    guard let line = String(data: lineData, encoding: .utf8),
                          let payload = NowPlayingLogic.parse(jsonLine: line)
                    else {
                        continue
                    }
                    current = NowPlayingLogic.applying(payload, to: current)
                    continuation.yield(current)
                }
                // Guard against unbounded buffer if the child emits no newlines.
                if buffer.count > 4 * 1024 * 1024 {
                    buffer.removeAll(keepingCapacity: false)
                }
            }

            process.terminationHandler = { _ in
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.finish()
            }

            do {
                try process.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.finish()
                return
            }

            continuation.onTermination = { _ in
                pipe.fileHandleForReading.readabilityHandler = nil
                if process.isRunning {
                    process.terminate()
                }
            }
        }
    }
}

/// Safe `dlopen`/`dlsym` bridge to MediaRemote.framework on macOS < 15.4.
/// Every symbol lookup is nil-checked so OS changes degrade cleanly without
/// ever crashing the app (see `docs/LICENSING-POLICY.md` §4).
final class DirectMediaRemoteSource: NowPlayingSource {

    private typealias GetInfoFunc = @convention(c) (
        DispatchQueue,
        @escaping @convention(block) (CFDictionary?) -> Void
    ) -> Void
    private typealias SendCommandFunc = @convention(c) (Int32, CFDictionary?) -> Bool

    private let handle: UnsafeMutableRawPointer?
    private let getInfo: GetInfoFunc?
    private let sendCommand: SendCommandFunc?
    private let queue = DispatchQueue(label: "company.gh.notch.mediaremote", qos: .utility)

    init() {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        guard NowPlayingSourceSelection.directMediaRemoteEligible(
            osMajor: version.majorVersion,
            osMinor: version.minorVersion
        ) else {
            self.handle = nil
            self.getInfo = nil
            self.sendCommand = nil
            return
        }
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        let opened = dlopen(path, RTLD_LAZY)
        self.handle = opened
        if let opened {
            let infoSym = dlsym(opened, "MRMediaRemoteGetNowPlayingInfo")
            self.getInfo = infoSym.map { unsafeBitCast($0, to: GetInfoFunc.self) }
            let cmdSym = dlsym(opened, "MRMediaRemoteSendCommand")
            self.sendCommand = cmdSym.map { unsafeBitCast($0, to: SendCommandFunc.self) }
        } else {
            self.getInfo = nil
            self.sendCommand = nil
        }
    }

    deinit {
        if let handle { dlclose(handle) }
    }

    func probe() async -> Bool {
        getInfo != nil
    }

    var updates: AsyncStream<NowPlayingState> {
        AsyncStream { continuation in
            let task = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { break }
                    let snapshot = await self.readSnapshot()
                    continuation.yield(snapshot)
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// MRCommand constants: 2 = TogglePlayPause, 4 = NextTrack, 5 = PreviousTrack.
    func togglePlayPause() -> Bool { sendCommand?(2, nil) ?? false }
    func nextTrack() -> Bool { sendCommand?(4, nil) ?? false }
    func previousTrack() -> Bool { sendCommand?(5, nil) ?? false }

    private func readSnapshot() async -> NowPlayingState {
        guard let getInfo else { return .idle }
        return await withCheckedContinuation { continuation in
            getInfo(queue) { rawDict in
                guard let info = rawDict as? [String: Any] else {
                    continuation.resume(returning: .idle)
                    return
                }
                let title = info["kMRMediaRemoteNowPlayingInfoTitle"] as? String
                let artist = info["kMRMediaRemoteNowPlayingInfoArtist"] as? String
                let album = info["kMRMediaRemoteNowPlayingInfoAlbum"] as? String
                let elapsed = (info["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? NSNumber)?.doubleValue ?? 0
                let duration = (info["kMRMediaRemoteNowPlayingInfoDuration"] as? NSNumber)?.doubleValue ?? 0
                let rate = (info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber)?.doubleValue ?? 0
                let artwork = info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data
                let state = NowPlayingState(
                    title: title,
                    artist: artist,
                    album: album,
                    elapsed: elapsed,
                    duration: duration,
                    isPlaying: rate > 0,
                    bundleID: nil,
                    artworkData: artwork
                )
                continuation.resume(returning: state)
            }
        }
    }
}
