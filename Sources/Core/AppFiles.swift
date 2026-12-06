// AppFiles.swift
// The only code that writes Find's OWN files: logs, themes, journals, temporary work files.
// Every write and every removal is checked to be inside one of Find's own folders,
// after resolving symlinks, so it can never touch user files.

#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import CSQLite

final class AppFiles {
    static var shared: AppFiles!

    /// ~/Library/Application Support/PhotoLab
    let supportDir: String
    /// ~/Library/Caches/PhotoLab
    let cachesDir: String
    /// ~/Library/Logs/PhotoLab
    let logsDir: String

    private var realRoots: [String] = []

    init(supportDir: String, cachesDir: String, logsDir: String) {
        self.supportDir = supportDir
        self.cachesDir = cachesDir
        self.logsDir = logsDir
        for d in [supportDir, cachesDir, logsDir] {
            try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true, attributes: nil)
        }
        realRoots = [supportDir, cachesDir, logsDir].map { Sys.realPath($0) ?? $0 }
    }

    var themesDir: String { return Paths.join(supportDir, "Themes") }
    var journalsDir: String { return Paths.join(supportDir, "Journals") }
    var tempDir: String { return Paths.join(cachesDir, "tmp") }

    /// True only if `path` (resolving symlinks in its parent folders) is inside one of Find's folders.
    func isOwned(_ path: String) -> Bool {
        let parent = Paths.parent(path)
        guard let realParent = Sys.realPath(parent) else { return false }
        let full = Paths.join(realParent, Paths.lastComponent(path))
        for root in realRoots where Paths.isInside(full, root: root) && full != root {
            return true
        }
        return false
    }

    /// Review #8 (alpha.123): true when `path` is one of PhotoLab's own folders, is inside one, or holds one -
    /// links resolved in the part of it that exists (a path whose last folders don't exist yet included).
    /// For paths others hand PhotoLab to change (plugins): PhotoLab's own folders are never theirs.
    func touchesOwn(_ path: String) -> Bool {
        guard Paths.isPlain(path) else { return true }
        var head = path
        while head.count > 1 && head.hasSuffix("/") { head = String(head.dropLast()) }
        var tail: [String] = []
        var real: String? = nil
        while true {
            if let r = Sys.realPath(head) { real = r; break }
            if head == "/" { break }
            tail.insert(Paths.lastComponent(head), at: 0)
            head = Paths.parent(head)
        }
        guard var full = real else { return true }
        for t in tail { full = Paths.join(full, t) }
        for root in realRoots where Paths.isInside(full, root: root) || Paths.isInside(root, root: full) { return true }
        return false
    }

    func makeDir(_ path: String) -> Bool {
        let parent = Paths.parent(path)
        if !Sys.exists(parent) { _ = makeDir(parent) }
        guard isOwned(path) || realRoots.contains(Sys.realPath(path) ?? "") else { return false }
        if Sys.exists(path) { return true }
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: nil)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    func writeText(_ text: String, to path: String) -> Bool {
        // The folder first (makeDir refuses anything outside Find's folders), then the ownership check,
        // which needs the folder to exist (0.17: saving into a new subfolder was refused - SESS-03).
        _ = makeDir(Paths.parent(path))
        guard isOwned(path) else { return false }
        guard let data = text.data(using: .utf8) else { return false }
        return FileManager.default.createFile(atPath: path, contents: data, attributes: nil)
    }

    /// Write binary data atomically (temporary file, then replaced in one step). Find's own folders only.
    @discardableResult
    func writeData(_ data: Data, to path: String) -> Bool {
        _ = makeDir(Paths.parent(path))
        guard isOwned(path) else { return false }
        do {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    func appendText(_ text: String, to path: String) -> Bool {
        _ = makeDir(Paths.parent(path))
        guard isOwned(path) else { return false }
        guard let data = text.data(using: .utf8) else { return false }
        if !Sys.exists(path) {
            _ = makeDir(Paths.parent(path))
            return FileManager.default.createFile(atPath: path, contents: data, attributes: nil)
        }
        guard let h = FileHandle(forWritingAtPath: path) else { return false }
        h.seekToEndOfFile()
        h.write(data)
        h.closeFile()
        return true
    }

    /// alpha.53 (P23): a plugin the user added (copied into PhotoLab's Plugins folder from the disk image)
    /// may start: the "downloaded" flag is cleared on that copy only - inside PhotoLab's own folder, never
    /// anywhere else (as the user's "Open Anyway" for PhotoLab itself). False if the path is not owned.
    @discardableResult
    func clearQuarantine(_ path: String) -> Bool {
        guard isOwned(path) else { return false }
        #if os(macOS)
        var paths = [path]
        if let e = FileManager.default.enumerator(atPath: path) {
            while let rel = e.nextObject() as? String { paths.append(Paths.join(path, rel)) }
        }
        for p in paths { _ = removexattr(p, "com.apple.quarantine", XATTR_NOFOLLOW) }
        #endif
        return true
    }

    /// Department tools' own settings folders, shared with the original apps (alpha.47 Turnover QC,
    /// alpha.55 File Router): folder -> the file names in it that PhotoLab may write for a plugin. Set by
    /// the app. Only those files, directly in their folder, can be written - never anything else there,
    /// never user files.
    var sharedTools: [String: Set<String>] = [:]
    /// alpha.114: folders a plugin keeps files of its own in (InstaBinder's custom layouts: made by InDesign,
    /// removed to the Trash through PhotoLab). Export / Import PhotoLab Data carry their files (not subfolders).
    var sharedToolFolders: [String] = []

    /// The real path of a shared file PhotoLab may write, or nil. Makes its folder if missing.
    private func sharedToolTarget(_ path: String) -> String? {
        let name = Paths.lastComponent(path), dir = Paths.parent(path)
        guard !name.isEmpty, !name.contains("/"), let names = sharedTools[dir], names.contains(name) else { return nil }
        if !Sys.exists(dir) { try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: nil) }
        // The folder as it really is (no symlink leading elsewhere).
        guard let real = Sys.realPath(dir),
            sharedTools.keys.contains(where: { (Sys.realPath($0) ?? $0) == real }) else { return nil }
        let full = Paths.join(real, name)
        var e: Int32 = 0
        if let i = Sys.lstatInfo(full, &e), i.isDirectory || i.isSymlink { return nil }
        return full
    }

    /// Adds text at the end of one of the shared files (made if missing). False if the path is not one.
    @discardableResult
    func appendSharedToolText(_ text: String, to path: String) -> Bool {
        guard let full = sharedToolTarget(path), let data = text.data(using: .utf8) else { return false }
        if !Sys.exists(full) { return FileManager.default.createFile(atPath: full, contents: data, attributes: nil) }
        guard let h = FileHandle(forWritingAtPath: full) else { return false }
        h.seekToEndOfFile()
        h.write(data)
        h.closeFile()
        return true
    }

    /// alpha.55: replaces one of the shared files (a tool's settings) as a whole: written to a temporary
    /// name beside it, read back and compared, then renamed over the old one in one step - the way the
    /// original apps save them, so a failed write never leaves half a file. False if not allowed or failed.
    @discardableResult
    func writeSharedToolText(_ text: String, to path: String) -> Bool {
        guard let full = sharedToolTarget(path), let data = text.data(using: .utf8) else { return false }
        let temp = Paths.join(Paths.parent(full), "." + Paths.lastComponent(full) + ".photolab-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath: temp, contents: data, attributes: nil) else { return false }
        #if os(Linux)
        let moved = FileManager.default.contents(atPath: temp) == data && Glibc.rename(temp, full) == 0
        #else
        let moved = FileManager.default.contents(atPath: temp) == data && Darwin.rename(temp, full) == 0
        #endif
        guard moved else {
            try? FileManager.default.removeItem(atPath: temp)
            return false
        }
        return true
    }

    /// Remove one of Find's own files or folders. Refuses anything outside Find's folders.
    @discardableResult
    func removeOwned(_ path: String) -> Bool {
        guard isOwned(path) else {
            Log.shared?.warn("E-GUARD-1 refused to remove a path outside PhotoLab's folders: \(path)")
            return false
        }
        do {
            try FileManager.default.removeItem(atPath: path)
            return true
        } catch {
            return false
        }
    }

    /// Test support: set a file's modification/creation dates. Only inside Find's own folders.
    @discardableResult
    func setDates(_ path: String, modified: Date) -> Bool {
        guard isOwned(path) else { return false }
        let secs = Int(modified.timeIntervalSince1970)
        var times = [timeval(tv_sec: secs, tv_usec: 0), timeval(tv_sec: secs, tv_usec: 0)]
        return utimes(path, &times) == 0
    }

    /// Test support: set POSIX permissions. Only inside Find's own folders.
    @discardableResult
    func setPermissions(_ path: String, _ mode: Int) -> Bool {
        guard isOwned(path) else { return false }
        return chmod(path, mode_t(mode)) == 0
    }

    /// PhotoLab P22: the face database's folder.
    var facesDir: String { return Paths.join(supportDir, "Faces") }

    /// A writable SQLite database of PhotoLab's own (the face database; later the lab network's
    /// caches). Only inside PhotoLab's folders - the one place a writable SQLite open is allowed
    /// (tools/check_mutations.sh; the Archives' databases are opened read-only elsewhere).
    func openOwnDatabase(_ path: String) -> OpaquePointer? {
        _ = makeDir(Paths.parent(path))
        guard isOwned(path) else {
            Log.shared?.warn("E-GUARD-1 refused to open a writable database outside PhotoLab's folders: \(path)")
            return nil
        }
        var p: OpaquePointer?
        if sqlite3_open_v2(path, &p, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            if p != nil { sqlite3_close_v2(p) }
            return nil
        }
        sqlite3_busy_timeout(p, 5000)
        return p
    }

    /// PhotoLab P22 Identify from Screen: macOS's own area selection (screencapture -i), saved as a
    /// picture in PhotoLab's temporary folder. nil: cancelled (Esc), or not allowed (Screen Recording,
    /// 10.15+). The caller removes the picture with removeOwned when done.
    /// full: the whole main screen, no selection (the face tool's Fullscreen).
    func captureScreenArea(full: Bool = false) -> String? {
        _ = makeDir(tempDir)
        let path = Paths.join(tempDir, "screen-\(UUID().uuidString).png")
        guard isOwned(path) else { return nil }
        #if os(macOS)
        let p = Process()
        p.launchPath = "/usr/sbin/screencapture"
        p.arguments = (full ? ["-x", "-m"] : ["-i", "-x"]) + ["-t", "png", path]
        p.launch()
        p.waitUntilExit()
        #endif
        return Sys.exists(path) ? path : nil
    }

    /// PhotoLab data export: a folder of PhotoLab's own made into a zip next to it (ditto, as Finder's
    /// Compress). Both inside PhotoLab's folders; the caller copies the zip out with copyVerified.
    func zipOwned(_ folder: String, to zip: String) -> Bool {
        guard isOwned(folder), isOwned(zip), !Sys.exists(zip) else { return false }
        #if os(macOS)
        let p = Process()
        p.launchPath = "/usr/bin/ditto"
        p.arguments = ["-c", "-k", "--norsrc", folder, zip]
        p.launch()
        p.waitUntilExit()
        return p.terminationStatus == 0 && Sys.exists(zip)
        #else
        return false
        #endif
    }

    /// PhotoLab data import: a zip unpacked into a new folder of PhotoLab's own (its temporary folder).
    func unzipToOwned(_ zip: String, into folder: String) -> Bool {
        guard isOwned(folder), !Sys.exists(folder), makeDir(folder) else { return false }
        #if os(macOS)
        let p = Process()
        p.launchPath = "/usr/bin/ditto"
        p.arguments = ["-x", "-k", zip, folder]
        p.launch()
        p.waitUntilExit()
        return p.terminationStatus == 0
        #else
        return false
        #endif
    }

    /// Test support: rename inside Find's own folders.
    @discardableResult
    func moveOwned(_ from: String, _ to: String) -> Bool {
        guard isOwned(from), isOwned(to) else { return false }
        return (try? FileManager.default.moveItem(atPath: from, toPath: to)) != nil
    }

    /// Test support: create a symbolic link inside Find's own folders.
    @discardableResult
    func makeSymlink(_ path: String, to target: String) -> Bool {
        guard isOwned(path) else { return false }
        return (try? FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)) != nil
    }

    // MARK: PhotoLab's own updates (alpha.108, Updater)

    /// The running PhotoLab.app, set by the app at start. The only app bundle AppFiles may replace.
    var ownBundle: String?

    /// The new PhotoLab is first copied next to the running one under this name (same folder, same disk),
    /// so the swap at quit is two renames that cannot run out of room halfway.
    static let updateSiblingName = ".PhotoLab-update.app"

    /// `bundle` if it is the running PhotoLab (not a translocated copy, which is read-only), else nil.
    private func ownBundleChecked(_ bundle: String) -> String? {
        guard let own = ownBundle, bundle == own, own.hasSuffix(".app"), !own.contains("/AppTranslocation/"),
            own.count > 5, Paths.parent(own) != own else { return nil }
        return own
    }

    func updateSibling(of bundle: String) -> String? {
        guard let own = ownBundleChecked(bundle) else { return nil }
        return Paths.join(Paths.parent(own), AppFiles.updateSiblingName)
    }

    /// A left-over new copy (a quit that was cancelled, a failed swap) goes to the Trash. Nil, or a message.
    @discardableResult
    func discardAppUpdate(bundle: String) -> String? {
        guard let sib = updateSibling(of: bundle) else { return "not the running PhotoLab" }
        var e: Int32 = 0
        guard Sys.lstatInfo(sib, &e) != nil else { return nil }
        #if os(macOS)
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: sib), resultingItemURL: nil)
            return nil
        } catch {
            return "the left-over update copy could not go to the Trash (\(error.localizedDescription))"
        }
        #else
        return "not on this system"
        #endif
    }

    /// Copies a checked new PhotoLab.app (unpacked in PhotoLab's own folder) next to the running one as
    /// updateSiblingName (ditto keeps its signature). Nil when done, else what went wrong (nothing else changed).
    func stageAppUpdate(_ newApp: String, bundle: String) -> String? {
        guard let sib = updateSibling(of: bundle) else { return "not the running PhotoLab" }
        guard isOwned(newApp), newApp.hasSuffix(".app") else { return "the new copy is not in PhotoLab's folder" }
        if let why = discardAppUpdate(bundle: bundle) { return why }
        #if os(macOS)
        let p = Process()
        p.launchPath = "/usr/bin/ditto"
        p.arguments = [newApp, sib]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.launch()
        p.waitUntilExit()
        if p.terminationStatus != 0 || !Sys.exists(sib) {
            _ = discardAppUpdate(bundle: bundle)
            return "the new copy could not be put next to PhotoLab (ditto \(p.terminationStatus))"
        }
        return nil
        #else
        return "not on this system"
        #endif
    }

    /// At quit: the running PhotoLab.app to the Trash, the staged copy renamed into its place. If the rename
    /// fails the old app is put back. Returns nil when done, else what went wrong and whether the old one is
    /// still in place. Never overwrites: the place is empty when the rename runs.
    func swapAppUpdate(bundle: String) -> (error: String?, trashed: String?) {
        guard let own = ownBundleChecked(bundle), let sib = updateSibling(of: bundle) else { return ("not the running PhotoLab", nil) }
        var e: Int32 = 0
        guard let si = Sys.lstatInfo(sib, &e), si.isDirectory else { return ("no new copy next to PhotoLab", nil) }
        #if os(macOS)
        var trashedURL: NSURL?
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: own), resultingItemURL: &trashedURL)
        } catch {
            let ns = error as NSError
            let denied = ns.code == NSFileWriteNoPermissionError || (ns.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(EPERM)
            return (denied ? "macOS did not let PhotoLab replace itself (System Settings > Privacy & Security > App Management)"
                           : "the old PhotoLab could not go to the Trash (\(ns.code))", nil)
        }
        let trashed = trashedURL?.path
        if Darwin.rename(sib, own) == 0 { return (nil, trashed) }
        let err = errno
        // Review #11 (alpha.124): say what really happened - the old one back in its place, or still in the Trash.
        var putBack = false
        if let t = trashed { putBack = (try? FileManager.default.moveItem(atPath: t, toPath: own)) != nil }
        if putBack { return ("the new PhotoLab could not be put in place (errno \(err)); the old one was put back", trashed) }
        return ("the new PhotoLab could not be put in place (errno \(err)) and the old one could not be taken back out of the Trash (Put Back there restores it)", trashed)
        #else
        return ("not on this system", nil)
        #endif
    }

    func list(_ dir: String) -> [String] {
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
    }

    /// Delete everything in the temporary folder (called at launch and quit).
    func clearTemp() {
        for n in list(tempDir) { removeOwned(Paths.join(tempDir, n)) }
    }
}
