// FolderWatchSet.swift  (PhotoLab alpha.88)
// Watches on a set of folders, so changes come as notices instead of being looked for on a timer.
// Each folder is opened for events only (O_EVTONLY) and watched with kqueue (DispatchSource). On a
// share, macOS's SMB client then asks the file server to report changes in that folder (SMB2
// CHANGE_NOTIFY): the server pushes them, nothing is polled - confirmed on the lab's server (user,
// 2026-12-02). Used by tabs that are not shown (alpha.82, now with their Subfolders trees), the Goodbye
// Drill's Keep watching and the combo window's open tree folders.
// Each watch is one open folder handle (and, on a share, one waiting request at the server), so there is
// a limit per set, and WatchBudget's per share and for the whole app (alpha.89); a folder that can't be
// watched is reported as such and the caller falls back to what it did before.
// alpha.89: a folder that reports again and again (a copy into it; or a share over its watch budget, where
// macOS sends events for any change on the share) is passed on at most once a second - the last report is
// never lost, it is passed on when the second is up.

import Foundation

final class FolderWatchSet {
    /// Reports from one folder are passed on at most this often.
    static let minInterval: TimeInterval = 1

    /// Where events arrive and folders are opened when asked to do it later (never the main thread).
    let queue = DispatchQueue(label: "photolab.folderwatch", qos: .utility)
    let limit: Int
    private let onChange: (String) -> Void
    private let lock = NSLock()
    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var closed = false
    // On `queue` only: when each folder last reported, and folders with a report held back.
    private var lastSent: [String: Date] = [:]
    private var held = Set<String>()

    /// `onChange(folder)` is called on `queue` - once per notice, so a burst of changes gives a burst of
    /// calls: collect them.
    init(limit: Int, onChange: @escaping (String) -> Void) {
        self.limit = limit
        self.onChange = onChange
    }

    deinit { cancelAll() }

    /// Starts watching `folder` now, on the calling thread (one open; on a share, one request - never call
    /// it on the main thread for a share). False: not watched (a limit, or it could not be opened).
    @discardableResult
    func add(_ folder: String) -> Bool {
        lock.lock()
        if closed { lock.unlock(); return false }
        if sources[folder] != nil { lock.unlock(); return true }
        let full = sources.count >= limit
        lock.unlock()
        let net = VolumeRegistry.shared.treatAsNetwork(folder)
        if full || !WatchBudget.shared.take(folder, network: net) { return false }
        let fd = Darwin.open(folder, O_EVTONLY)
        if fd < 0 { WatchBudget.shared.give(folder, network: net); return false }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .link, .revoke],
                                                            queue: queue)
        src.setEventHandler { [weak self] in self?.reported(folder) }
        src.setCancelHandler { Darwin.close(fd); WatchBudget.shared.give(folder, network: net) }
        lock.lock()
        let keep = !closed && sources[folder] == nil
        if keep { sources[folder] = src }
        lock.unlock()
        src.resume()
        if !keep { src.cancel() }
        return keep || watching(folder)
    }

    /// On `queue`: passed on now, or held until a second after the folder's last report.
    private func reported(_ folder: String) {
        let now = Date()
        if held.contains(folder) { return }
        if let last = lastSent[folder], now.timeIntervalSince(last) < FolderWatchSet.minInterval {
            held.insert(folder)
            queue.asyncAfter(deadline: .now() + (FolderWatchSet.minInterval - now.timeIntervalSince(last))) { [weak self] in
                guard let s = self else { return }
                s.held.remove(folder)
                if !s.watching(folder) { return }
                s.lastSent[folder] = Date()
                s.onChange(folder)
            }
            return
        }
        lastSent[folder] = now
        if lastSent.count > 2000 { lastSent = lastSent.filter { now.timeIntervalSince($0.value) < FolderWatchSet.minInterval } }
        onChange(folder)
    }

    /// The same, off the calling thread; `done` (on `queue`) gets the folders that could not be watched.
    func addLater(_ folders: [String], done: (([String]) -> Void)? = nil) {
        queue.async { [weak self] in
            guard let s = self else { return }
            var failed: [String] = []
            for f in folders where !s.add(f) { failed.append(f) }
            done?(failed)
        }
    }

    func watching(_ folder: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return sources[folder] != nil
    }

    var watched: Set<String> {
        lock.lock(); defer { lock.unlock() }
        return Set(sources.keys)
    }

    func remove(_ folder: String) {
        lock.lock()
        let s = sources.removeValue(forKey: folder)
        lock.unlock()
        s?.cancel()
    }

    /// Stops watching every folder not in `folders`.
    func keepOnly(_ folders: Set<String>) {
        lock.lock()
        let gone = sources.filter { !folders.contains($0.key) }
        for k in gone.keys { sources.removeValue(forKey: k) }
        lock.unlock()
        for s in gone.values { s.cancel() }
    }

    func cancelAll() {
        lock.lock()
        closed = true
        let all = Array(sources.values)
        sources.removeAll()
        lock.unlock()
        for s in all { s.cancel() }
    }
}
