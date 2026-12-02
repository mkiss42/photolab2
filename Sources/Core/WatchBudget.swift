// WatchBudget.swift  (PhotoLab alpha.89)
// How many folders PhotoLab watches, per share and over the app.
// Why a limit per share (Apple's SMB client, smbfs_notify_change.c): a mounted share may keep only so many
// change watches waiting at the server - half the server's request credits, divided by the shares mounted
// from that server, for every app on the Mac together. Past that, macOS switches the share's top folder to
// a whole-tree watch and sends every watch over the budget a "something changed" event whenever anything
// changes on the share - for PhotoLab, a re-listing of each of those folders on every change. So PhotoLab
// stays well below it (120 per share by default: a server granting 512 credits gives 128 per share with two
// shares mounted) and falls back to its own safe path when refused (each caller says which).
// Local disks have no such budget; only the app-wide limit (open files) counts there.

import Foundation

final class WatchBudget {
    static let shared = WatchBudget()

    var perShare = 120
    var appLimit = 1000
    private let lock = NSLock()
    private var total = 0
    private var byShare: [String: Int] = [:]
    private var peakShare = 0
    private(set) var refused = 0

    init(perShare: Int = 120, appLimit: Int = 1000) {
        self.perShare = perShare
        self.appLimit = appLimit
    }

    /// One more watch on `path`; `network`: it is on a share. False: over a limit (nothing taken).
    func take(_ path: String, network: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if total >= appLimit { refused += 1; return false }
        if network {
            let root = VolumeRegistry.volumeRoot(path)
            let n = byShare[root] ?? 0
            if n >= perShare { refused += 1; return false }
            byShare[root] = n + 1
            peakShare = max(peakShare, n + 1)
        }
        total += 1
        return true
    }

    /// The watch taken for `path` (with the same `network`) has ended.
    func give(_ path: String, network: Bool) {
        lock.lock(); defer { lock.unlock() }
        total = max(0, total - 1)
        if network {
            let root = VolumeRegistry.volumeRoot(path)
            let n = (byShare[root] ?? 1) - 1
            byShare[root] = n > 0 ? n : nil
        }
    }

    var live: Int { lock.lock(); defer { lock.unlock() }; return total }

    /// The Short Report's line: watches now, the most on one share now and since launch, refusals.
    var reportLine: String {
        lock.lock(); defer { lock.unlock() }
        let most = byShare.values.max() ?? 0
        return "WATCH \(total) now, \(most) on one share (most \(peakShare) of \(perShare)), \(refused) refused"
    }
}

/// alpha.89: which folders of a tree to watch - those whose contents are on screen - with a grace period
/// for folders that just left the screen (scrolling back and forth costs nothing). Pure bookkeeping; the
/// owner says what is wanted (from the rows on screen) and what it watches, and does the starting and
/// stopping.
final class ViewportPlan {
    let grace: TimeInterval
    private var leftAt: [String: Date] = [:]

    init(grace: TimeInterval = 10) { self.grace = grace }

    /// `wanted`: folders whose contents are on screen now. `watched`: the folders the owner watches now.
    /// start: wanted and not watched. stop: watched, not wanted, and off screen for `grace` seconds.
    /// `next`: when to ask again (a folder's grace ends), nil if nothing is waiting.
    func plan(wanted: Set<String>, watched: Set<String>, now: Date = Date()) -> (start: Set<String>, stop: Set<String>, next: Date?) {
        for p in wanted { leftAt[p] = nil }
        var stop = Set<String>()
        var next: Date? = nil
        for p in watched where !wanted.contains(p) {
            let since = leftAt[p] ?? now
            leftAt[p] = since
            let end = since.addingTimeInterval(grace)
            if end <= now {
                stop.insert(p)
                leftAt[p] = nil
            } else if next == nil || end < next! {
                next = end
            }
        }
        for p in Array(leftAt.keys) where !watched.contains(p) { leftAt[p] = nil }
        return (wanted.subtracting(watched), stop, next)
    }

    /// Folders closed (collapsed) or gone: no grace for them.
    func forget(_ paths: Set<String>) { for p in paths { leftAt[p] = nil } }
}
