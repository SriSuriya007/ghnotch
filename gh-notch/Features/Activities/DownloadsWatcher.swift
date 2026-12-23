import Darwin
import Foundation

/// Event-driven watcher for in-progress downloads in `~/Downloads`
/// (`.download`, `.crdownload`, `.part`, `.opdownload`). Zero private APIs and
/// 0% idle CPU via `DispatchSourceFileSystemObject`.
final class DownloadsWatcher {

    struct Snapshot: Equatable {
        let count: Int
        let firstName: String
        let totalBytes: Int64
    }

    var onChange: ((Snapshot?) -> Void)?

    private let directoryURL: URL
    private let queue = DispatchQueue(label: "company.gh.notch.downloads", qos: .utility)
    private var fileDescriptor: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var lastSnapshot: Snapshot?
    private static let activeExtensions: Set<String> = ["download", "crdownload", "part", "opdownload"]

    init(directoryURL: URL? = nil) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let root = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
            self.directoryURL = root
        }
    }

    deinit {
        stop()
    }

    func start() {
        guard source == nil else { return }
        let fd = open(directoryURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        fileDescriptor = fd

        let dispatchSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete],
            queue: queue
        )
        dispatchSource.setEventHandler { [weak self] in
            self?.scan()
        }
        dispatchSource.setCancelHandler {
            close(fd)
        }
        fileDescriptor = -1
        source = dispatchSource
        dispatchSource.resume()
        queue.async { [weak self] in
            self?.scan()
        }
    }

    func stop() {
        source?.cancel()
        source = nil
        lastSnapshot = nil
    }

    private func scan() {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            emit(nil)
            return
        }
        let active = urls.filter { Self.activeExtensions.contains($0.pathExtension.lowercased()) }
        guard let first = active.first else {
            emit(nil)
            return
        }
        let totalBytes = active.reduce(Int64(0)) { partial, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return partial + max(0, size)
        }
        emit(Snapshot(count: active.count, firstName: first.lastPathComponent, totalBytes: totalBytes))
    }

    private func emit(_ snapshot: Snapshot?) {
        guard snapshot != lastSnapshot else { return }
        lastSnapshot = snapshot
        onChange?(snapshot)
    }
}
