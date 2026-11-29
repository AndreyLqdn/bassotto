import CoreServices
import Foundation

/// Notices when things are thrown in the Trash or the Trash is emptied, without Full Disk Access.
///
/// macOS blocks listing `~/.Trash` (and opening it for a vnode watch) unless the app has Full Disk
/// Access, but two things still work: an FSEvents stream on `~/.Trash` delivers change events, and
/// `stat()` on the folder itself is allowed. On APFS a directory's link count is `entries + 2`, so the
/// number of items is read from `st_nlink` without ever listing the folder. Events only trigger a
/// re-count; there is no polling unless the stream fails to start (then a 5 s `stat` fallback).
///
/// Limits: only the home-volume Trash is watched (not `/Volumes/*/.Trashes`), and counts are top-level
/// entries, so a trashed folder counts as one item. Keep the watcher alive while started and call
/// `stop()` before releasing it (the stream holds an unretained pointer to it).
@MainActor
final class TrashWatcher {
    /// Called with the number of items just added to the Trash.
    var onTrashed: (Int) -> Void = { _ in }
    /// Called when the Trash goes from having items to empty.
    var onEmptied: () -> Void = {}

    private let trashPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").path
    private var stream: FSEventStreamRef?
    private var fallbackTimer: Timer?
    private var lastCount: Int?

    init() {}

    /// Starts watching. Safe to call more than once.
    func start() {
        guard stream == nil, fallbackTimer == nil else { return }
        lastCount = itemCount()

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            MainActor.assumeIsolated {
                Unmanaged<TrashWatcher>.fromOpaque(info).takeUnretainedValue().refresh()
            }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        if let created = FSEventStreamCreate(
            nil, callback, &context, [trashPath] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags
        ) {
            FSEventStreamSetDispatchQueue(created, DispatchQueue.main)
            if FSEventStreamStart(created) {
                stream = created
                return
            }
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
        }
        fallbackTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Stops watching and releases the event stream.
    func stop() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        lastCount = nil
    }

    /// Re-counts the Trash and fires the matching callback.
    private func refresh() {
        guard let count = itemCount() else { return }
        defer { lastCount = count }
        guard let previous = lastCount else { return }
        if count > previous {
            onTrashed(count - previous)
        } else if count == 0, previous > 0 {
            onEmptied()
        }
    }

    /// Top-level items in the Trash, ignoring Finder's `.DS_Store`; nil if the folder can't be stat'd.
    private func itemCount() -> Int? {
        var info = stat()
        guard stat(trashPath, &info) == 0 else { return nil }
        var hidden = stat()
        let hasDSStore = stat(trashPath + "/.DS_Store", &hidden) == 0
        return max(0, Int(info.st_nlink) - 2 - (hasDSStore ? 1 : 0))
    }
}
