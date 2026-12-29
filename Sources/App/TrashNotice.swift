// TrashNotice.swift  (PhotoLab alpha.174)
// Files trashed on an external drive were in the drive's own Trash folder, but Finder's Trash stayed empty and
// so could not be emptied (user). Finder is told those folders changed: once per folder and burst of files.
// Nothing on disk is changed.

import AppKit

enum TrashNotice {
    private static let lock = NSLock()
    private static var waiting = Set<String>()

    /// `trashed`: where the item is now, inside the Trash. Any thread.
    static func tell(_ trashed: String) {
        guard trashed.hasPrefix("/Volumes/") else { return }
        let folder = Paths.parent(trashed)
        lock.lock()
        let new = waiting.insert(folder).inserted
        lock.unlock()
        if !new { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
            lock.lock(); waiting.remove(folder); lock.unlock()
            let root = VolumeRegistry.volumeRoot(folder)
            for p in [folder, Paths.parent(folder), root, Paths.join(NSHomeDirectory(), ".Trash")] {
                NSWorkspace.shared.noteFileSystemChanged(p)
            }
        }
    }
}
