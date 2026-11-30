// BusyFolders.swift
// alpha.32: folders a move or copy of PhotoLab's is working in right now.
//
// While files land in (or leave) a folder, its watcher fires again and again. Each time the panes
// read the whole folder again, and Photography mode read every picture's details again (the count
// changed) - on a share all of that went over the same connection as the move and slowed it down
// many times (600 files: 30 s one time, 4 minutes the next). Now the panes leave a busy folder alone
// and read it once when the move or copy is done. Read-only bookkeeping; thread-safe.

import Foundation

enum BusyFolders {
    private static let lock = NSLock()
    private static var counts: [String: Int] = [:]
    private static var heldBack = 0

    /// A transfer starts working in these folders.
    static func begin(_ folders: [String]) {
        lock.lock()
        for f in Set(folders) { counts[f, default: 0] += 1 }
        lock.unlock()
    }

    /// The transfer is done. Returns how many reloads and detail reads were held back meanwhile.
    @discardableResult
    static func end(_ folders: [String]) -> Int {
        lock.lock()
        for f in Set(folders) {
            let n = (counts[f] ?? 1) - 1
            if n <= 0 { counts.removeValue(forKey: f) } else { counts[f] = n }
        }
        let h = counts.isEmpty ? heldBack : 0
        if counts.isEmpty { heldBack = 0 }
        lock.unlock()
        return h
    }

    /// Is a transfer working in this folder? (Counts a held-back reload or read when `holding`.)
    static func isBusy(_ folder: String, holding: Bool = false) -> Bool {
        lock.lock()
        let b = counts[folder] != nil
        if b && holding { heldBack += 1 }
        lock.unlock()
        return b
    }
}
