// FileOperations.swift
// THE ONLY CODE IN FIND THAT CHANGES USER FILES.
//
// Safety rules (see the architecture document, "File safety guarantees"):
//  - Nothing is ever permanently deleted. Removal = move to Trash.
//  - Nothing is ever overwritten. Renames and moves use an exclusive rename that fails if the target exists.
//  - Copies go to a hidden temporary name first, are verified, then renamed into place exclusively.
//  - Cross-volume moves: copy, verify every file, then move the originals to the Trash.
//  - Every change returns an UndoRecord so it can be reversed.
//
// build.sh refuses to build if any other source file uses a file-changing API.

#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation

enum FileOpError: Error, CustomStringConvertible {
    case targetExists(String)
    case notFound(String)
    case invalidName(String, String)
    case trashUnavailable(String, String)
    case system(String, Int32, String)
    case verifyFailed(String, String)
    case refused(String)
    case cancelled

    var description: String {
        switch self {
        case .targetExists(let p): return "An item named \"\(Paths.lastComponent(p))\" already exists in that location. Nothing was replaced."
        case .notFound(let p): return "\"\(p)\" no longer exists."
        case .invalidName(let n, let why): return "\"\(n)\" can't be used as a name: \(why)."
        case .trashUnavailable(let p, let why): return "\"\(Paths.lastComponent(p))\" could not be moved to the Trash (\(why)). It was left untouched."
        case .system(let op, let code, let p): return "\(op) failed for \"\(p)\": \(Sys.errorText(code)) (code \(code))."
        case .verifyFailed(let p, let why): return "Verification failed for \"\(p)\": \(why). The original was kept."
        case .refused(let why): return why
        case .cancelled: return "Cancelled."
        }
    }

    /// Short machine code for logs (E-OP-n).
    var code: String {
        switch self {
        case .targetExists: return "E-OP-EXISTS"
        case .notFound: return "E-OP-NOTFOUND"
        case .invalidName: return "E-OP-NAME"
        case .trashUnavailable: return "E-OP-NOTRASH"
        case .system: return "E-OP-SYS"
        case .verifyFailed: return "E-OP-VERIFY"
        case .refused: return "E-OP-REFUSED"
        case .cancelled: return "E-OP-CANCEL"
        }
    }
}

/// The OS-specific primitives FileOperations needs. macOS: DarwinPlatform. Tests: LinuxTestPlatform.
protocol FilePlatform: class {
    /// Free space where `path` is, if known (0.17.3: checked before a copy starts).
    func freeBytes(_ path: String) -> Int64?
    /// Rename within one volume. MUST fail (EEXIST) instead of replacing an existing target.
    func exclusiveRename(_ src: String, _ dst: String) throws
    /// Move an item to the Trash. Returns its new path inside the Trash.
    func moveToTrash(_ path: String) throws -> String
    /// Copy one item (recursively for folders) to a path that does not exist yet. Must not overwrite.
    /// 0.17.1: `onFile(source file, its copy, size)` is called before each file is copied; returning
    /// false stops the copy (nothing more is copied) and the call throws FileOpError.cancelled.
    func copyItem(_ src: String, _ dst: String, onFile: ((String, String, Int64) -> Bool)?) throws
    /// 0.18.5: give `to` (a new version Find just wrote) the Finder tags, labels, comments and other
    /// extended attributes, permissions and creation date of `from`. Never the dates of change.
    func carryAttributes(from: String, to: String)
    /// 0.18.8: write `data` at each offset of an existing file - never moving or shortening it - and make
    /// sure it is on the disk. Only the in-place metadata change uses this (within the old metadata
    /// blocks, past the old end, or a directory entry / pointer).
    func patchFile(_ path: String, writes: [(offset: Int64, data: Data)]) throws
    /// 0.18.8: shorten a file back to `length` (only when an in-place change is put back).
    func truncateFile(_ path: String, to length: Int64) throws
    /// Make an alias file at `path` (which must not exist) pointing to `target`.
    func makeAlias(target: String, at path: String) throws
    /// Permanent removal of Find's own temporary: the previous version of a file whose metadata was just
    /// rewritten, after the new version was verified (same picture data, the intended metadata) and put
    /// in its place. Must refuse any name not starting with ".find-rename-" (Find's own temporary name).
    func removeReplacedOriginal(_ path: String) throws
    /// 0.18.14: a verified new version (".find-partial-...") takes the place of a sidecar / JPEG / TIFF in one
    /// rename that replaces it (either the old or the new file is there at every moment). Never a RAW (its
    /// previous version goes to the Trash). Throws if the volume can't do it: the two-rename way is used.
    func replaceWithVerified(_ temp: String, _ target: String) throws
    /// 0.18.4: Finder's "Delete Immediately" - ONLY after you confirmed it in a dialog that names the items
    /// (FileOperations.deleteImmediately checks the paths first). Folders with everything in them.
    func deletePermanently(_ path: String) throws
    /// PhotoLab (S1/S2): can items on this volume go to a Trash? (SMB/NFS/WebDAV shares: no.)
    func hasTrash(_ path: String) -> Bool
    /// Finder tag names on an item (colour labels are tags such as "Red").
    func tagNames(_ path: String) -> [String]
    /// Replace an item's Finder tags. Changes metadata only, never the file's contents.
    func setTagNames(_ path: String, _ names: [String]) throws
    /// alpha.97 (Adjust Camera Dates and Times): the creation date of a new version PhotoLab just wrote
    /// (a ".find-partial-" file, before it takes the original's place). Never the file's contents.
    func setCreationDate(_ path: String, _ date: Date) throws
}

extension FilePlatform {
    func replaceWithVerified(_ temp: String, _ target: String) throws { throw FileOpError.refused("not supported here") }
    func hasTrash(_ path: String) -> Bool { return true }
    /// The checks every replaceWithVerified makes before renaming.
    func replaceAllowed(_ temp: String, _ target: String) -> Bool {
        guard Paths.parent(temp) == Paths.parent(target), Paths.lastComponent(temp).hasPrefix(".find-partial-"),
            !PhotoFormats.isRaw(Paths.lastComponent(target)) else { return false }
        var e: Int32 = 0
        guard let a = Sys.lstatInfo(temp, &e), a.isRegular, let b = Sys.lstatInfo(target, &e), b.isRegular else { return false }
        return true
    }
    func copyItem(_ src: String, _ dst: String) throws { try copyItem(src, dst, onFile: nil) }
    func freeBytes(_ path: String) -> Int64? { return nil }
    func carryAttributes(from: String, to: String) {}
    func setCreationDate(_ path: String, _ date: Date) throws { throw FileOpError.refused("not supported here") }
}

// MARK: - alpha.168 (user): the tutorial's fence

/// While PhotoLab's tutorial runs, every change is refused outside its practice folder (plus PhotoLab's own
/// folders and the Trash, where the practice files go and come back from). Off: nothing is checked.
final class FileFence {
    static let shared = FileFence()
    private let lock = NSLock()
    private var roots: [String] = []
    private var own: ((String) -> Bool)?

    static let refusal = "The PhotoLab tutorial is running: until you end it (Help > PhotoLab Tutorial), PhotoLab only changes files in its practice folder. Nothing was changed."

    var isOn: Bool { lock.lock(); defer { lock.unlock() }; return !roots.isEmpty }

    /// `roots`: the practice folders (empty = fence off). `own`: PhotoLab's own folders (AppFiles.touchesOwn).
    func set(_ newRoots: [String], own: ((String) -> Bool)?) {
        let real = newRoots.map { FileFence.resolved($0) }
        lock.lock()
        roots = real
        self.own = own
        lock.unlock()
    }

    /// The path with links resolved in the part of it that exists.
    static func resolved(_ path: String) -> String {
        var head = path
        while head.count > 1 && head.hasSuffix("/") { head = String(head.dropLast()) }
        var tail: [String] = []
        while true {
            if let r = Sys.realPath(head) {
                var full = r
                for t in tail { full = Paths.join(full, t) }
                return full
            }
            if head == "/" || head.isEmpty { return path }
            tail.insert(Paths.lastComponent(head), at: 0)
            head = Paths.parent(head)
        }
    }

    /// What is set now (the self-check puts it back after its own test).
    func current() -> (roots: [String], own: ((String) -> Bool)?) {
        lock.lock(); defer { lock.unlock() }
        return (roots, own)
    }

    func restore(_ c: (roots: [String], own: ((String) -> Bool)?)) {
        lock.lock()
        roots = c.roots
        own = c.own
        lock.unlock()
    }

    func allows(_ path: String) -> Bool {
        lock.lock()
        let rs = roots, o = own
        lock.unlock()
        if rs.isEmpty { return true }
        let full = FileFence.resolved(path)
        for r in rs where full == r || Paths.isInside(full, root: r) { return true }
        if full.contains("/.Trash/") || full.contains("/.Trashes/") { return true }
        if let o = o, o(path) { return true }
        return false
    }

    func check(_ paths: [String]) throws {
        guard isOn else { return }
        for p in paths where !allows(p) {
            Log.shared?.warn("E-FENCE-1 the tutorial is running: a change outside its practice folder was refused")
            throw FileOpError.refused(FileFence.refusal)
        }
    }
}

/// The platform FileOperations uses, behind the tutorial's fence (a pass-through while it is off).
final class FencedPlatform: FilePlatform {
    let inner: FilePlatform
    init(_ inner: FilePlatform) { self.inner = inner }
    private var fence: FileFence { return FileFence.shared }
    func freeBytes(_ path: String) -> Int64? { return inner.freeBytes(path) }
    func exclusiveRename(_ src: String, _ dst: String) throws { try fence.check([src, dst]); try inner.exclusiveRename(src, dst) }
    func moveToTrash(_ path: String) throws -> String { try fence.check([path]); return try inner.moveToTrash(path) }
    func copyItem(_ src: String, _ dst: String, onFile: ((String, String, Int64) -> Bool)?) throws {
        try fence.check([dst])
        try inner.copyItem(src, dst, onFile: onFile)
    }
    func carryAttributes(from: String, to: String) { if fence.allows(to) { inner.carryAttributes(from: from, to: to) } }
    func patchFile(_ path: String, writes: [(offset: Int64, data: Data)]) throws { try fence.check([path]); try inner.patchFile(path, writes: writes) }
    func truncateFile(_ path: String, to length: Int64) throws { try fence.check([path]); try inner.truncateFile(path, to: length) }
    func makeAlias(target: String, at path: String) throws { try fence.check([path]); try inner.makeAlias(target: target, at: path) }
    func removeReplacedOriginal(_ path: String) throws { try fence.check([path]); try inner.removeReplacedOriginal(path) }
    func replaceWithVerified(_ temp: String, _ target: String) throws { try fence.check([temp, target]); try inner.replaceWithVerified(temp, target) }
    func deletePermanently(_ path: String) throws { try fence.check([path]); try inner.deletePermanently(path) }
    func hasTrash(_ path: String) -> Bool { return inner.hasTrash(path) }
    func tagNames(_ path: String) -> [String] { return inner.tagNames(path) }
    func setTagNames(_ path: String, _ names: [String]) throws { try fence.check([path]); try inner.setTagNames(path, names) }
    func setCreationDate(_ path: String, _ date: Date) throws { try fence.check([path]); try inner.setCreationDate(path, date) }
}

/// ExifTool behind the tutorial's fence: it writes files itself (new versions beside the pictures).
final class FencedMetadataTool: MetadataTool {
    let inner: MetadataTool
    init(_ inner: MetadataTool) { self.inner = inner }
    func writeBeside(_ args: [String], files: [String], prefix: String) -> String? {
        if (try? FileFence.shared.check(files)) == nil { return FileFence.refusal }
        return inner.writeBeside(args, files: files, prefix: prefix)
    }
    func imageHashes(_ files: [String]) -> [String: String] { return inner.imageHashes(files) }
    func write(_ args: [String], files: [String]) -> String? {
        if (try? FileFence.shared.check(files)) == nil { return FileFence.refusal }
        return inner.write(args, files: files)
    }
    func read(_ tags: [String], files: [String]) -> [String: [String: Any]] { return inner.read(tags, files: files) }
}

/// Finder's seven colour labels, in Finder's menu order, with Finder's colour numbers.
enum ColorLabel {
    static let names = ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"]
    static let finderNumbers = [6, 7, 5, 2, 4, 3, 1]

    /// Colour number (1...7) -> index in `names`, or nil.
    static func index(ofFinderNumber n: Int) -> Int? {
        return finderNumbers.index(of: n)
    }
}

/// A record of a completed change, enough to reverse it.
enum UndoRecord {
    case renamed(from: String, to: String)
    /// Batch rename: every (from, to) pair; undo renames them all back as one batch.
    case renamedMany([(from: String, to: String)])
    case createdFolder(path: String)
    /// original path -> path inside Trash
    case trashed([(original: String, trashed: String)])
    /// same-volume move
    case moved([(from: String, to: String)])
    /// cross-volume move: copy now at `copy`, original in Trash at `trashedOriginal`
    case movedAcrossVolumes([(original: String, copy: String, trashedOriginal: String)])
    case copied([String])
    /// New items made by Find (archive, alias): undo sends them to the Trash.
    case createdItems([String], label: String)
    /// Tags before a colour-label change: undo puts them back.
    case tagsChanged([(path: String, names: [String])])
    /// Ratings / metadata before a change: undo writes the old values back (same safe way).
    case metadata([(image: String, change: MetaChange)])
    /// alpha.97: capture dates and times before Adjust Camera Dates and Times: undo writes them back.
    case captureTimes([CaptureValues])
    /// 0.18.2: several changes made as one (Find and Replace in names AND metadata): undone last
    /// first, as one Undo.
    case group([UndoRecord], label: String)

    var actionName: String {
        switch self {
        case .renamed: return "Rename"
        case .renamedMany(let pairs): return "Rename \(pairs.count) Items"
        case .createdFolder: return "New Folder"
        case .trashed: return "Move to Trash"
        case .moved, .movedAcrossVolumes: return "Move"
        case .copied: return "Copy"
        case .createdItems(_, let label): return label
        case .tagsChanged: return "Color Label"
        case .metadata: return "Metadata"
        case .captureTimes: return "Adjust Camera Dates and Times"
        case .group(_, let label): return label
        }
    }
}

enum ConflictChoice {
    case keepBoth
    case skip
    case replace
    case cancel
}

/// Outcome of a multi-item operation: what happened to each item.
struct BatchReport {
    var done: [(from: String, to: String)] = []
    /// alpha.51: files that already had the values asked for - not written at all.
    var unchanged: [String] = []
    var skipped: [String] = []
    var failed: [(path: String, error: FileOpError)] = []
    var notes: [String] = []
    var cancelled = false
    var undo: UndoRecord? = nil

    var summaryLines: [String] {
        var out: [String] = []
        out.append("Completed: \(done.count). Skipped: \(skipped.count). Failed: \(failed.count).\(cancelled ? " Stopped early (cancelled)." : "")")
        for f in failed { out.append("FAILED \(f.error.code): \(f.error.description)") }
        for s in skipped { out.append("SKIPPED: \(s)") }
        for n in notes { out.append("NOTE: \(n)") }
        return out
    }

    /// alpha.40 (user): what a report dialog shows - counts, each kind of failure once (how many, one
    /// example), a few names at most; the full list is in the log. Never more than about 14 lines, so
    /// the dialog's buttons stay on screen however many items failed.
    var dialogSummary: String {
        func short(_ s: String, _ n: Int = 160) -> String { return s.count <= n ? s : String(s.prefix(n - 1)) + "\u{2026}" }
        func plural(_ n: Int, _ w: String) -> String { return "\(n) \(w)\(n == 1 ? "" : "s")" }
        var out: [String] = []
        var head = "\(done.count) done"
        if !failed.isEmpty { head += ", \(failed.count) failed" }
        if !skipped.isEmpty { head += ", \(skipped.count) skipped" }
        if cancelled { head += ", stopped early" }
        out.append(head + ".")
        if !failed.isEmpty {
            // One line per kind of failure, the commonest first.
            var groups: [(code: String, count: Int, example: String)] = []
            for f in failed {
                if let i = groups.firstIndex(where: { $0.code == f.error.code }) { groups[i].count += 1 }
                else { groups.append((f.error.code, 1, f.error.description)) }
            }
            groups.sort { $0.count > $1.count }
            out.append("")
            for g in groups.prefix(4) {
                out.append(g.count == 1 ? short(g.example) : "\(g.count) items: " + short(g.example) + " (and the same for the others)")
            }
            if groups.count > 4 { out.append("\(groups.count - 4) other kind\(groups.count == 5 ? "" : "s") of failure.") }
        }
        if !skipped.isEmpty {
            out.append("")
            let names = skipped.prefix(3).map { short($0, 60) }.joined(separator: ", ")
            out.append("Skipped: " + names + (skipped.count > 3 ? " and \(skipped.count - 3) more" : "") + ".")
        }
        if !notes.isEmpty {
            out.append("")
            for n in notes.prefix(2) { out.append(short(n)) }
            if notes.count > 2 { out.append("\(plural(notes.count - 2, "more note")).") }
        }
        if failed.count + skipped.count + notes.count > 1 { out.append(""); out.append("The full list is in the log (Help > Show Logs Folder).") }
        return out.joined(separator: "\n")
    }
}

final class FileOperations {
    let platform: FilePlatform
    /// Called with a one-line description of every change and failure (for the log).
    var logger: ((String) -> Void)?
    /// Notes about temporary items in user folders while an operation runs (recovery after a crash).
    var journal: OperationJournal?

    /// ExifTool, for ratings and metadata (set by the app; nil = not available). alpha.168: kept behind the
    /// tutorial's fence (FencedMetadataTool), as the platform is.
    var metadataTool: MetadataTool? {
        get { return fencedTool }
        set { fencedTool = newValue.map { ($0 as? FencedMetadataTool) ?? FencedMetadataTool($0) } }
    }
    private var fencedTool: MetadataTool?

    private func noteBegin(_ lines: [String]) -> String? { return journal?.begin(lines) }
    private func noteEnd(_ token: String?) { if let t = token { journal?.end(t) } }

    init(platform: FilePlatform) {
        self.platform = (platform as? FencedPlatform) ?? FencedPlatform(platform)    // alpha.168: the tutorial's fence
    }

    private func log(_ s: String) { logger?(s) }

    /// Every path this instance has put in the Trash (used by the self-check to clean up after itself).
    /// Operations may run on several threads, so access is locked.
    private var trashHistoryStore: [String] = []
    private let historyLock = NSLock()

    var trashHistory: [String] {
        historyLock.lock()
        defer { historyLock.unlock() }
        return trashHistoryStore
    }

    private func toTrash(_ path: String) throws -> String {
        let t = try platform.moveToTrash(path)
        historyLock.lock()
        trashHistoryStore.append(t)
        if trashHistoryStore.count > 500 { trashHistoryStore.removeFirst(100) }
        historyLock.unlock()
        return t
    }

    // MARK: - Names

    /// nil if the name is usable, otherwise the reason.
    static func nameProblem(_ name: String) -> String? {
        if name.isEmpty { return "the name is empty" }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "the name is only spaces" }
        if name == "." || name == ".." { return "\".\" and \"..\" are reserved" }
        if name.contains("/") { return "it contains \"/\"" }
        if name.contains(":") { return "it contains \":\"" }
        if name.unicodeScalars.contains(where: { $0.value == 0 }) { return "it contains a null character" }
        if name.utf8.count > 255 { return "it is longer than 255 bytes" }
        return nil
    }

    /// "name 2.ext", "name 3.ext", ... first one not present in `dir`.
    static func uniqueName(for name: String, in dir: String) -> String {
        if !Sys.exists(Paths.join(dir, name)) { return name }
        let ext = Paths.fileExtension(name)
        // keep the original extension case
        let base: String
        let extPart: String
        if ext.isEmpty {
            base = name
            extPart = ""
        } else {
            base = String(name.dropLast(ext.count + 1))
            extPart = String(name.suffix(ext.count + 1))
        }
        var n = 2
        while true {
            let candidate = "\(base) \(n)\(extPart)"
            if !Sys.exists(Paths.join(dir, candidate)) { return candidate }
            n += 1
        }
    }

    // MARK: - Rename

    /// Rename an item in place. Returns the new path.
    func rename(_ path: String, to newName: String) throws -> (String, UndoRecord) {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        if let why = FileOperations.nameProblem(newName) { throw FileOpError.invalidName(newName, why) }
        var err: Int32 = 0
        guard let srcInfo = Sys.lstatInfo(path, &err) else {
            throw err == ENOENT ? FileOpError.notFound(path) : FileOpError.system("Rename", err, path)
        }
        let dir = Paths.parent(path)
        let newPath = Paths.join(dir, newName)
        if newPath == path { return (path, .renamed(from: path, to: path)) }
        // Case-only change on a case-insensitive volume: the "existing" target is the same file.
        var e2: Int32 = 0
        if let dstInfo = Sys.lstatInfo(newPath, &e2) {
            if dstInfo.device == srcInfo.device && dstInfo.inode == srcInfo.inode {
                var rErr: Int32 = 0
                if !FileOperations.plainRename(path, newPath, &rErr) {
                    throw FileOpError.system("Rename", rErr, path)
                }
                log("RENAME (case change) \(path) -> \(newPath)")
                return (newPath, .renamed(from: path, to: newPath))
            }
            throw FileOpError.targetExists(newPath)
        }
        try platform.exclusiveRename(path, newPath)
        log("RENAME \(path) -> \(newPath)")
        return (newPath, .renamed(from: path, to: newPath))
    }

    // MARK: - Batch rename

    /// Rename many items at once (each stays in its folder). Two steps, both with the no-overwrite
    /// rename: every item first gets a unique temporary name, then its new name. So swaps (A <-> B) and
    /// case-only changes are safe. If any step fails, everything done so far is put back exactly as it
    /// was and the error is thrown: all or nothing.
    /// 0.18: a batch that may hold folders AND items inside them (Find & Replace over subfolders).
    /// Renamed level by level, deepest first, so every path is still right when its turn comes; each level
    /// is a checked renameBatch. If a level fails, the levels already done are put back. The pairs give
    /// every item's original path and its FINAL path (with its renamed folders), so Undo (also deepest
    /// first) finds everything. A batch without nesting is exactly one renameBatch.
    func renameNested(_ items: [(path: String, newName: String)]) throws -> ([(from: String, to: String)], UndoRecord) {
        let work = items.filter { Paths.lastComponent($0.path) != $0.newName }
        if work.isEmpty { return ([], .renamedMany([])) }
        func depth(_ p: String) -> Int { return p.split(separator: "/").count }
        let levels = Set(work.map { depth($0.path) }).sorted(by: >)
        var doneLevels: [[(from: String, to: String)]] = []
        for lv in levels {
            let group = work.filter { depth($0.path) == lv }
            do {
                let (pairs, _) = try renameBatch(group)
                doneLevels.append(pairs)
            } catch {
                for pairs in doneLevels.reversed() {
                    _ = try? renameBatch(pairs.map { (path: $0.to, newName: Paths.lastComponent($0.from)) })
                }
                if !doneLevels.isEmpty { log("NESTED RENAME failed at depth \(lv); the deeper levels were put back") }
                throw error
            }
        }
        // Final paths: apply the renamed folders to every new path, deepest folder first, then its parents.
        var folderMoves: [(from: String, to: String)] = []
        for pairs in doneLevels { folderMoves += pairs }
        func final(_ p: String) -> String {
            var out = p
            for m in folderMoves where out.hasPrefix(m.from + "/") {
                out = m.to + String(out.dropFirst(m.from.count))
            }
            return out
        }
        var all: [(from: String, to: String)] = []
        for pairs in doneLevels {
            for pr in pairs { all.append((from: pr.from, to: final(pr.to))) }
        }
        return (all, .renamedMany(all))
    }

    func renameBatch(_ items: [(path: String, newName: String)]) throws -> ([(from: String, to: String)], UndoRecord) {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        let work = items.filter { Paths.lastComponent($0.path) != $0.newName }
        if work.isEmpty { return ([], .renamedMany([])) }
        for it in work {
            if let why = FileOperations.nameProblem(it.newName) { throw FileOpError.invalidName(it.newName, why) }
            var e: Int32 = 0
            if Sys.lstatInfo(it.path, &e) == nil {
                throw e == ENOENT ? FileOpError.notFound(it.path) : FileOpError.system("Rename", e, it.path)
            }
        }
        // New names must not collide with each other or with items that aren't being renamed.
        var finalKeys = Set<String>()
        let leaving = Set(work.map { $0.path.lowercased() })
        for it in work {
            let target = Paths.join(Paths.parent(it.path), it.newName)
            let key = target.lowercased()
            if finalKeys.contains(key) { throw FileOpError.refused("Two items would both be named \"\(it.newName)\". Nothing was renamed.") }
            finalKeys.insert(key)
            if !leaving.contains(key) && Sys.exists(target) { throw FileOpError.targetExists(target) }
        }
        let token = UUID().uuidString.prefix(8)
        var temps: [String] = []
        let tempNames = work.enumerated().map { Paths.join(Paths.parent($0.element.path), ".find-rename-\(token)-\($0.offset)") }
        // Note every temporary name first: if Find is interrupted, the next start renames them back.
        let note = noteBegin(work.enumerated().map {
            "RENAME \(tempNames[$0.offset])\t\($0.element.path)\t\(Paths.join(Paths.parent($0.element.path), $0.element.newName))"
        })
        // Review #4 (alpha.123): the note ends only when every item has its final or its original name;
        // if putting them back fails, it stays and the next start renames them back.
        var keepNote = false
        defer { if !keepNote { noteEnd(note) } }
        // Step 1: originals -> temporary names.
        for (i, it) in work.enumerated() {
            let t = tempNames[i]
            do {
                try platform.exclusiveRename(it.path, t)
                temps.append(t)
            } catch {
                var back = true
                for k in stride(from: temps.count - 1, through: 0, by: -1) where (try? platform.exclusiveRename(temps[k], work[k].path)) == nil { back = false }
                keepNote = !back
                log(back ? "BATCH RENAME failed at step 1 (\(it.path)); all put back"
                         : "BATCH RENAME E-RENAME-2 failed at step 1 (\(it.path)); not all could be put back yet - PhotoLab renames them back at its next start")
                throw back ? error : (FileOpError.refused(FileOperations.renameNotPutBack) as Error)
            }
        }
        // Step 2: temporary names -> new names.
        var finals: [String] = []
        for (i, it) in work.enumerated() {
            let f = Paths.join(Paths.parent(it.path), it.newName)
            do {
                try platform.exclusiveRename(temps[i], f)
                finals.append(f)
            } catch {
                // Back out: new names -> temporary names, then temporary names -> original names.
                var back = true
                for k in stride(from: finals.count - 1, through: 0, by: -1) where (try? platform.exclusiveRename(finals[k], temps[k])) == nil { back = false }
                for k in stride(from: temps.count - 1, through: 0, by: -1) where Sys.exists(temps[k]) {
                    if (try? platform.exclusiveRename(temps[k], work[k].path)) == nil { back = false }
                }
                keepNote = !back
                log(back ? "BATCH RENAME failed at step 2 (\(it.newName)); all put back"
                         : "BATCH RENAME E-RENAME-2 failed at step 2 (\(it.newName)); not all could be put back yet - PhotoLab renames them back at its next start")
                throw back ? error : (FileOpError.refused(FileOperations.renameNotPutBack) as Error)
            }
        }
        var pairs: [(from: String, to: String)] = []
        for (i, it) in work.enumerated() {
            pairs.append((it.path, finals[i]))
            log("RENAME \(it.path) -> \(finals[i])")
        }
        log("BATCH RENAME \(pairs.count) items done")
        return (pairs, .renamedMany(pairs))
    }

    // MARK: - New folder

    func createFolder(in dir: String, name: String = "untitled folder") throws -> (String, UndoRecord) {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        if let why = FileOperations.nameProblem(name) { throw FileOpError.invalidName(name, why) }
        try FileFence.shared.check([Paths.join(dir, name)])     // alpha.168: the tutorial's fence, said plainly
        var attemptName = name
        for _ in 0..<1000 {
            let p = Paths.join(dir, attemptName)
            var err: Int32 = 0
            if FileOperations.makeDirectory(p, &err) {
                log("NEWFOLDER \(p)")
                return (p, .createdFolder(path: p))
            }
            if err != EEXIST { throw FileOpError.system("New Folder", err, p) }
            attemptName = FileOperations.uniqueName(for: name, in: dir)
        }
        throw FileOpError.refused("Could not find a free folder name in \(dir).")
    }

    /// PhotoLab ingest: the folder `path` and the folders above it, made where they are missing; an
    /// existing folder is used as it is (nothing in it is touched). Fails if a FILE has one of the names.
    func ensureFolders(_ path: String) throws {
        var missing: [String] = []
        var p = path
        var isDir: ObjCBool = false
        while !p.isEmpty && p != "/" {
            if FileManager.default.fileExists(atPath: p, isDirectory: &isDir) {
                if !isDir.boolValue { throw FileOpError.refused("\(p) is a file, not a folder.") }
                break
            }
            missing.append(p)
            p = Paths.parent(p)
        }
        try FileFence.shared.check(missing)
        for d in missing.reversed() {
            var err: Int32 = 0
            if FileOperations.makeDirectory(d, &err) {
                log("NEWFOLDER \(d)")
            } else if err != EEXIST {
                throw FileOpError.system("New Folder", err, d)
            }
        }
    }

    /// PhotoLab ingest: erase a card's files after they were copied and checked. Permanent (a card's
    /// Trash would keep the space taken) - called only after an ingest where everything worked, with the
    /// setting the user confirmed. Each file only if it is still the same (size, date to 2 s) and each of
    /// its copies is there; anything else stays on the card. Folders stay.
    func eraseIngested(_ items: [(path: String, size: Int64, mtime: Int, copies: [String])]) -> BatchReport {
        var r = BatchReport()
        for it in items {
            var e: Int32 = 0
            guard let st = Sys.lstatInfo(it.path, &e), st.isRegular else {
                r.failed.append((it.path, FileOpError.refused("it is not on the card any more")))
                continue
            }
            if st.size != it.size || abs(Int(st.modified) - it.mtime) > 2 {
                r.failed.append((it.path, FileOpError.refused("it changed after it was copied")))
                continue
            }
            if it.copies.isEmpty || it.copies.contains(where: { c in Sys.lstatInfo(c, &e) == nil }) {
                r.failed.append((it.path, FileOpError.refused("a copy of it is missing")))
                continue
            }
            do {
                try platform.deletePermanently(it.path)
                log("ERASE \(it.path) copies=\(it.copies.count)")
                r.done.append((it.path, ""))
            } catch let fe as FileOpError {
                r.failed.append((it.path, fe))
            } catch {
                r.failed.append((it.path, FileOpError.refused("\(error)")))
            }
        }
        return r
    }

    // MARK: - Embedding sidecars (alpha.50, P27: Turnover QC's Prepare for Archive)

    struct EmbedResult {
        var embedded: [String] = []
        var failed: [(path: String, why: String)] = []
        var notes: [String] = []
        var cancelled = false
    }

    /// Each picture gets its XMP sidecar's contents embedded (ExifTool -xmp<=sidecar), as every metadata
    /// write here: a NEW version is made beside the picture (journaled), read back - every XMP value of the
    /// sidecar must be in it, and the picture data must be unchanged where ExifTool can fingerprint it -
    /// and only then takes the picture's place. The sidecars are only read. Stops only between pictures.
    func embedSidecars(_ pairs: [(image: String, sidecar: String)], isCancelled: () -> Bool = { false },
                       progress: ((Int, Int) -> Void)? = nil) -> EmbedResult {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        var out = EmbedResult()
        guard let tool = metadataTool else {
            out.failed = pairs.map { ($0.image, "ExifTool is not available") }
            return out
        }
        func xmpOnly(_ r: [String: Any]) -> [String: Any] {
            var o: [String: Any] = [:]
            for (k, v) in r where k.hasPrefix("XMP") && k != "XMP-x:XMPToolkit" { o[k] = v }
            return o
        }
        // What each sidecar holds, read before anything is written (the same reader reads the result).
        var want: [String: [String: Any]] = [:]
        var i = 0
        let sidecars = Array(Set(pairs.map { $0.sidecar }))
        while i < sidecars.count {
            let chunk = Array(sidecars[i..<min(sidecars.count, i + 100)])
            i += 100
            for (k, v) in tool.read(["-XMP:all"], files: chunk) { want[k] = xmpOnly(v) }
        }
        for (n, p) in pairs.enumerated() {
            if isCancelled() { out.cancelled = true; break }
            progress?(n, pairs.count)
            let image = p.image, dir = Paths.parent(image), name = Paths.lastComponent(image)
            guard let expect = want[p.sidecar], !expect.isEmpty else { out.failed.append((image, "the sidecar contains no readable XMP")); continue }
            var e: Int32 = 0
            guard let info = Sys.statInfo(image, &e) else { out.failed.append((image, "the picture can't be read")); continue }
            if let free = platform.freeBytes(dir), info.size + FileOperations.spaceMargin > free {
                out.failed.append((image, "not enough free space beside it for the new version")); continue
            }
            let prefix = ".find-partial-\(UUID().uuidString.prefix(12))-"
            let temp = Paths.join(dir, prefix + name)
            if Sys.exists(temp) { out.failed.append((image, "a working file of that name is in the way")); continue }
            let note = noteBegin(["PARTIAL " + temp])
            func fail(_ why: String) {
                out.failed.append((image, why))
                discardPartial(temp)
                noteEnd(note)
                log("EMBED FAILED \(image): \(why)")
            }
            let args = ["-P", "-xmp<=" + p.sidecar]
            var err = tool.writeBeside(args, files: [image], prefix: prefix)
            if !Sys.exists(temp), let er = err, er.contains("[minor]") {
                // ExifTool refuses on "minor" (harmless, often maker-note) problems unless told to ignore
                // them; the result is still checked below.
                err = tool.writeBeside(["-m"] + args, files: [image], prefix: prefix)
            }
            guard Sys.exists(temp) else { fail("ExifTool did not embed it" + (err.map { " (" + $0 + ")" } ?? "")); continue }
            platform.carryAttributes(from: image, to: temp)
            let got = xmpOnly(tool.read(["-XMP:all"], files: [temp])[temp] ?? [:])
            let missing = expect.keys.sorted().filter { k in
                guard let g = got[k] else { return true }
                return !(g as AnyObject).isEqual(expect[k])
            }
            if !missing.isEmpty { fail("checking it found these not embedded: " + missing.prefix(5).joined(separator: ", ")); continue }
            let h = tool.imageHashes([image, temp])
            if let h0 = h[image] {
                guard h[temp] == h0 else { fail("the picture data would have changed"); continue }
            } else {
                out.notes.append("\(name): ExifTool can't fingerprint this RAW type's picture data, so only the metadata was checked.")
            }
            // Review #5: someone else saved the picture while its new version was made: theirs stays.
            if changedSince(image, info) { fail("it was changed by someone else meanwhile, so their version was kept"); continue }
            // Verified: the new version takes the picture's place (journaled, as every metadata write).
            let old = Paths.join(dir, ".find-rename-\(UUID().uuidString.prefix(8))-0")
            let note2 = noteBegin(["RENAME \(old)\t\(image)\t\(image)"])
            do {
                try platform.exclusiveRename(image, old)
            } catch {
                fail("it could not be renamed to be replaced"); noteEnd(note2); continue
            }
            do {
                try platform.exclusiveRename(temp, image)
            } catch {
                if (try? platform.exclusiveRename(old, image)) != nil { noteEnd(note2) } else {
                    out.notes.append("\(name): the original is safe under a hidden name; PhotoLab puts it back at its next start.")
                }
                fail("the new version could not take its place"); continue
            }
            do { try platform.removeReplacedOriginal(old) } catch {
                out.notes.append("\(name): the previous version could not be removed and is kept hidden.")
            }
            noteEnd(note2)
            noteEnd(note)
            out.embedded.append(image)
            log("EMBED sidecar into \(image) (verified)")
        }
        progress?(pairs.count, pairs.count)
        return out
    }

    // MARK: - Trash

    func trash(_ paths: [String]) -> BatchReport {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        var report = BatchReport()
        var records: [(original: String, trashed: String)] = []
        for p in paths {
            if !Sys.exists(p) {
                report.failed.append((p, .notFound(p)))
                continue
            }
            do {
                let t = try toTrash(p)
                report.done.append((p, t))
                if t.isEmpty {
                    report.notes.append("\"\(Paths.lastComponent(p))\" is in the Trash, but macOS did not report where, so this can't be undone from PhotoLab. Use Put Back in the Trash.")
                } else {
                    records.append((p, t))
                }
                log("TRASH \(p) -> \(t.isEmpty ? "(Trash)" : t)")
            } catch let e as FileOpError {
                report.failed.append((p, e))
                log("TRASH FAILED \(p): \(e.description)")
            } catch {
                let fe = FileOpError.trashUnavailable(p, "\(error)")
                report.failed.append((p, fe))
                log("TRASH FAILED \(p): \(error)")
            }
        }
        if !records.isEmpty { report.undo = .trashed(records) }
        return report
    }

    // MARK: - Delete Immediately (0.18.4)

    /// Why a path may never be deleted outright (nil = allowed): the top of the disk, a disk or share
    /// itself, your home folder or a folder it sits in, and the main folders inside it.
    static func deleteRefusal(_ p: String) -> String? {
        // Review #6 (alpha.123): "/Volumes/Share/." or "/Volumes/Share/Job/.." name the share itself.
        if !Paths.isPlain(p) { return "not a plain full path (it has \".\" or \"..\" in it)" }
        let parts = p.split(separator: "/").map(String.init)
        let home = NSHomeDirectory()
        if p == "/" || parts.isEmpty { return "the top of the disk" }
        if parts.count < 2 || (parts[0] == "Volumes" && parts.count < 3) { return "a whole disk or shared volume" }
        if p == home || home.hasPrefix(p + "/") { return "your home folder" }
        if Paths.parent(p) == home { return "one of the main folders of your home folder" }
        if ["System", "Library", "Applications", "Users", "bin", "sbin", "usr", "private", "etc", "var"].contains(parts[0]) && parts.count < 3 {
            return "a system folder"
        }
        return nil
    }

    /// Finder's "Delete Immediately": for items that can't go to the Trash (most shared volumes have
    /// none). Called ONLY after you confirmed it in a dialog that lists the items. No Undo.
    func deleteImmediately(_ paths: [String]) -> BatchReport {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        var report = BatchReport()
        for p in paths {
            if let why = FileOperations.deleteRefusal(p) {
                report.failed.append((p, .refused("E-GUARD-3 \"\(Paths.lastComponent(p))\" was not deleted: it is \(why).")))
                log("DELETE REFUSED \(p): \(why)")
                continue
            }
            var e: Int32 = 0
            guard Sys.lstatInfo(p, &e) != nil else {
                report.failed.append((p, .notFound(p)))
                continue
            }
            do {
                try platform.deletePermanently(p)
                report.done.append((p, ""))
                log("DELETE IMMEDIATELY \(p)")
            } catch let fe as FileOpError {
                report.failed.append((p, fe))
                log("DELETE FAILED \(p): \(fe.description)")
            } catch {
                report.failed.append((p, .system("Delete", EIO, p)))
                log("DELETE FAILED \(p): \(error)")
            }
        }
        return report
    }

    // MARK: - Move and copy

    /// Plan a move/copy: which items would clash with existing names in `destDir`.
    static func conflicts(_ sources: [String], into destDir: String) -> [String] {
        return sources.filter { Sys.exists(Paths.join(destDir, Paths.lastComponent($0))) }
    }

    /// Move items into `destDir`. `choose` is asked for each name clash (on the calling thread).
    /// `forceCrossVolume` is only for tests.
    /// PhotoLab S1/S2 (decided 2026-11-27): where there is no Trash (shares), and only after you
    /// confirmed it in the dialog: `replaceWithoutTrash` - Replace deletes the existing FILE permanently,
    /// after the new one is in place under a "name 2" and verified; `deleteOriginalsWithoutTrash` - a move
    /// to another volume deletes each original after its copy is verified, if the original did not
    /// change meanwhile. Neither can be undone. Without them such items fail / both copies are kept.
    func move(_ sources: [String], into destDir: String,
              choose: (String) -> ConflictChoice,
              isCancelled: () -> Bool = { return false },
              forceCrossVolume: Bool = false, progress: TransferProgress? = nil,
              replaceWithoutTrash: Bool = false, deleteOriginalsWithoutTrash: Bool = false) -> BatchReport {
        return transfer(sources, into: destDir, isMove: true, choose: choose,
                        isCancelled: isCancelled, forceCrossVolume: forceCrossVolume, progress: progress,
                        replaceWithoutTrash: replaceWithoutTrash, deleteOriginalsWithoutTrash: deleteOriginalsWithoutTrash)
    }

    func copy(_ sources: [String], into destDir: String,
              choose: (String) -> ConflictChoice,
              isCancelled: () -> Bool = { return false }, progress: TransferProgress? = nil,
              replaceWithoutTrash: Bool = false) -> BatchReport {
        return transfer(sources, into: destDir, isMove: false, choose: choose,
                        isCancelled: isCancelled, forceCrossVolume: false, progress: progress,
                        replaceWithoutTrash: replaceWithoutTrash, deleteOriginalsWithoutTrash: false)
    }

    /// Self-tests only: behave as if no volume had a Trash (the S1/S2 paths).
    var simulateNoTrash = false

    /// PhotoLab S1/S2: can `path` go to a Trash?
    func hasTrash(_ path: String) -> Bool { return !simulateNoTrash && platform.hasTrash(path) }

    /// A file or folder tree as (relative path, size, modified) - to tell whether an original changed
    /// while it was being copied. Nil if it can't be read completely.
    private func snapshot(_ path: String) -> [String: (Int64, Double)]? {
        var out: [String: (Int64, Double)] = [:]
        var e: Int32 = 0
        guard let top = Sys.lstatInfo(path, &e) else { return nil }
        out[""] = (top.isDirectory ? 0 : top.size, top.isDirectory ? 0 : top.modified)
        guard top.isDirectory else { return out }
        var stack = [""]
        while let rel = stack.popLast() {
            let dir = rel.isEmpty ? path : Paths.join(path, rel)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
            for n in names {
                let r = rel.isEmpty ? n : rel + "/" + n
                guard let i = Sys.lstatInfo(Paths.join(path, r), &e) else { return nil }
                out[r] = (i.isDirectory ? 0 : i.size, i.isDirectory ? 0 : i.modified)
                if i.isDirectory { stack.append(r) }
                if out.count > 200_000 { return nil }
            }
        }
        return out
    }

    private static func sameSnapshot(_ a: [String: (Int64, Double)]?, _ b: [String: (Int64, Double)]?) -> Bool {
        guard let a = a, let b = b, a.count == b.count else { return false }
        for (k, v) in a { guard let w = b[k], w.0 == v.0, w.1 == v.1 else { return false } }
        return true
    }

    /// `progress` (0.17): told which item is in progress, where its unfinished copy is and when it is
    /// finished, for the Copies window. It only observes.
    private func transfer(_ sources: [String], into destDir: String, isMove: Bool,
                          choose: (String) -> ConflictChoice,
                          isCancelled: () -> Bool,
                          forceCrossVolume: Bool, progress: TransferProgress? = nil,
                          replaceWithoutTrash: Bool = false, deleteOriginalsWithoutTrash: Bool = false) -> BatchReport {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        var report = BatchReport()
        var moved: [(from: String, to: String)] = []
        var crossMoved: [(original: String, copy: String, trashedOriginal: String)] = []
        var copied: [String] = []
        var replacedTrash: [(original: String, trashed: String)] = []

        var dErr: Int32 = 0
        guard let destInfo = Sys.statInfo(destDir, &dErr), destInfo.isDirectory else {
            report.failed.append((destDir, dErr == 0 ? .refused("The destination is not a folder.") : .system("Open destination", dErr, destDir)))
            return report
        }
        let destReal = Sys.realPath(destDir) ?? destDir

        for src in sources {
            if isCancelled() {
                report.cancelled = true
                progress?.note("Stopped before \(Paths.lastComponent(src))")
                break
            }
            progress?.begin(src)
            let doneBefore = report.done.count
            defer { progress?.finish(src, ok: report.done.count > doneBefore) }
            var sErr: Int32 = 0
            guard let srcInfo = Sys.lstatInfo(src, &sErr) else {
                report.failed.append((src, sErr == ENOENT ? .notFound(src) : .system("Read", sErr, src)))
                continue
            }
            // Refuse moving/copying a folder into itself or its own subfolder.
            if srcInfo.isDirectory, let srcReal = Sys.realPath(src), Paths.isInside(destReal, root: srcReal) {
                report.failed.append((src, .refused("\"\(Paths.lastComponent(src))\" can't be put inside itself.")))
                continue
            }
            let name = Paths.lastComponent(src)
            var target = Paths.join(destDir, name)
            if isMove && Paths.parent(src) == destDir {
                report.skipped.append("\(name) (already in this folder)")
                continue
            }
            // S1: the existing item goes only after the new one is in place (under a "name 2") and verified.
            var replacePermanently: String? = nil
            if Sys.exists(target) {
                switch choose(name) {
                case .cancel:
                    report.cancelled = true
                case .skip:
                    report.skipped.append(name)
                    continue
                case .keepBoth:
                    target = Paths.join(destDir, FileOperations.uniqueName(for: name, in: destDir))
                case .replace where !hasTrash(target):
                    var te: Int32 = 0
                    let isFolder = Sys.lstatInfo(target, &te)?.isDirectory ?? true
                    if !replaceWithoutTrash || isFolder || FileOperations.deleteRefusal(target) != nil {
                        let why = isFolder ? "a folder is never replaced where there is no Trash - use Keep Both"
                                           : "this volume has no Trash and permanent replacing was not confirmed"
                        report.failed.append((src, .refused("\"\(name)\" was not replaced: \(why). Nothing was changed.")))
                        log("REPLACE REFUSED (no Trash) \(target): \(why)")
                        continue
                    }
                    replacePermanently = target
                    target = Paths.join(destDir, FileOperations.uniqueName(for: name, in: destDir))
                case .replace:
                    // Replace = move the existing item to the Trash first. Never overwrite.
                    do {
                        let t = try toTrash(target)
                        replacedTrash.append((target, t))
                        report.notes.append("The existing \"\(name)\" was moved to the Trash before being replaced.")
                        log("REPLACE: existing \(target) -> Trash \(t)")
                    } catch {
                        report.failed.append((src, .trashUnavailable(target, "\(error)")))
                        continue
                    }
                }
                if report.cancelled { break }
            }
            let sameVolume = !forceCrossVolume && srcInfo.device == destInfo.device
            if isMove && sameVolume {
                do {
                    try platform.exclusiveRename(src, target)
                    if let old = replacePermanently {
                        // Not undoable: the moved item is not offered for Undo either (Undo would move it away).
                        report.done.append((src, finishPermanentReplace(old, placed: target, report: &report)))
                        continue
                    }
                    moved.append((src, target))
                    report.done.append((src, target))
                    log("MOVE \(src) -> \(target)")
                } catch let e as FileOpError {
                    report.failed.append((src, e))
                } catch {
                    report.failed.append((src, .refused("\(error)")))
                }
                continue
            }
            // Copy path (copy, or move across volumes): temp name, verify, exclusive rename.
            // S2: what the original looked like before the copy (a share without a Trash).
            let deleteOriginal = isMove && deleteOriginalsWithoutTrash && !hasTrash(src)
            let before = deleteOriginal ? snapshot(src) : nil
            do {
                var finalPath = try copyVerified(src, to: target, progress: progress)
                if let old = replacePermanently { finalPath = finishPermanentReplace(old, placed: finalPath, report: &report) }
                if deleteOriginal {
                    // Deleted only if it is exactly as it was when the copy started (no Undo).
                    if before != nil, FileOperations.sameSnapshot(before, snapshot(src)), FileOperations.deleteRefusal(src) == nil {
                        do {
                            try platform.deletePermanently(src)
                            report.done.append((src, finalPath))
                            log("MOVE (across volumes, no Trash) \(src) -> \(finalPath); verified original deleted")
                        } catch {
                            report.done.append((src, finalPath))
                            report.notes.append("\"\(name)\" was copied and verified, but the original could not be deleted (\(error)). Both copies now exist.")
                            log("MOVE (across volumes, no Trash) copy ok, original kept: \(src): \(error)")
                        }
                    } else {
                        report.done.append((src, finalPath))
                        report.notes.append("\"\(name)\" was copied and verified, but the original changed while it was copied, so it was kept. Both copies now exist.")
                        log("W-OP-1 MOVE (across volumes, no Trash) original changed during the copy, kept: \(src)")
                    }
                    continue
                }
                if isMove {
                    // Originals go to the Trash only after the copy is verified.
                    do {
                        let t = try toTrash(src)
                        crossMoved.append((src, finalPath, t))
                        report.done.append((src, finalPath))
                        log("MOVE (across volumes) \(src) -> \(finalPath); original -> Trash \(t)")
                    } catch {
                        copied.append(finalPath)
                        report.done.append((src, finalPath))
                        report.notes.append("\"\(name)\" was copied and verified, but the original could not be moved to the Trash (\(error)). Both copies now exist.")
                        log("MOVE (across volumes) copy ok but original kept: \(src): \(error)")
                    }
                } else {
                    if replacePermanently == nil { copied.append(finalPath) }   // a permanent replace has no Undo
                    report.done.append((src, finalPath))
                    log("COPY \(src) -> \(finalPath)")
                }
            } catch FileOpError.cancelled {
                report.cancelled = true
                log("COPY STOPPED by user in \(src); unfinished copy moved to the Trash")
                break
            } catch let e as FileOpError {
                report.failed.append((src, e))
                log("COPY FAILED \(src): \(e.description)")
            } catch {
                report.failed.append((src, .refused("\(error)")))
            }
        }

        if !moved.isEmpty { report.undo = .moved(moved) }
        if !crossMoved.isEmpty { report.undo = .movedAcrossVolumes(crossMoved) }
        if !copied.isEmpty && moved.isEmpty && crossMoved.isEmpty { report.undo = .copied(copied) }
        if !replacedTrash.isEmpty {
            report.notes.append("Items replaced: \(replacedTrash.count). They are in the Trash and can be put back from there.")
        }
        return report
    }

    /// S1: the new item is in place at `placed` ("name 2"); delete the old FILE `old` permanently and give
    /// the new one its name. If that fails, the new item stays as "name 2" (nothing is lost). Returns
    /// where the new item ends up.
    private func finishPermanentReplace(_ old: String, placed: String, report: inout BatchReport) -> String {
        let name = Paths.lastComponent(old)
        do {
            try platform.deletePermanently(old)
        } catch {
            report.notes.append("\"\(name)\" could not be replaced (\(error)); the new one is kept as \"\(Paths.lastComponent(placed))\".")
            log("REPLACE (no Trash) old item kept, new one at \(placed): \(error)")
            return placed
        }
        do {
            try platform.exclusiveRename(placed, old)
        } catch {
            report.notes.append("The new \"\(name)\" is in place as \"\(Paths.lastComponent(placed))\": renaming it failed (\(error)).")
            log("REPLACE (no Trash) rename back failed, new one at \(placed): \(error)")
            return placed
        }
        report.notes.append("The existing \"\(name)\" was deleted permanently (this volume has no Trash) after the new one was in place.")
        log("REPLACE (no Trash): existing \(old) deleted after the new one was verified")
        return old
    }

    /// Copy `src` to `target` via a hidden temporary name, verify, then rename into place without overwriting.
    /// If the final name became taken meanwhile, a "name 2" variant is used. Returns the final path.
    /// Room kept free on the destination beyond the copy itself.
    static let spaceMargin: Int64 = 64 * 1024 * 1024

    static func sizeWords(_ b: Int64) -> String {
        let gb = Double(b) / 1_073_741_824
        return gb >= 1 ? String(format: "%.1f GB", gb) : String(format: "%.0f MB", Double(b) / 1_048_576)
    }

    /// alpha.141 (Elvis downloads): a file Elvis sent - in macOS's own temporary file, which macOS removes
    /// afterwards - goes into `dir` as `name` through copyVerified (a hidden partial name, compared, renamed into
    /// place, journaled). Never over another file: a name taken meanwhile gets a number ("name 2.jpg"). Refused
    /// unless the received file is exactly `expectedSize` bytes.
    func receiveDownload(_ received: String, into dir: String, name: String, expectedSize: Int64) throws -> String {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        if let why = FileOperations.nameProblem(name) { throw FileOpError.invalidName(name, why) }
        var e: Int32 = 0
        guard let info = Sys.lstatInfo(received, &e), info.isRegular, info.size == expectedSize else {
            throw FileOpError.verifyFailed(name, "the download is not the size Elvis gives for it")
        }
        var de: Int32 = 0
        guard let dinfo = Sys.statInfo(dir, &de), dinfo.isDirectory else { throw FileOpError.notFound(dir) }
        let target = Paths.join(dir, FileOperations.uniqueName(for: name, in: dir))
        let placed = try copyVerified(received, to: target)
        log("ELVIS DOWNLOAD \(placed) (\(expectedSize) bytes, size checked, copy verified)")
        return placed
    }

    func copyVerified(_ src: String, to target: String, progress: TransferProgress? = nil) throws -> String {
        // 0.18: every copy goes into the network / disk I/O logs (size, time, rate, error code).
        let t0 = Date()
        var e: Int32 = 0
        let known: Int64? = progress?.plannedBytes(src) ?? Sys.lstatInfo(src, &e).flatMap { $0.isRegular ? $0.size : nil }
        func size(_ final: String?) -> Int64 {
            if let k = known { return k }
            // A folder nobody measured: measure the side on this Mac (never walk a share just for the log).
            if !IOLog.isNetworkPath(src) { return TransferProgress.measure(src).bytes }
            if let f = final, !IOLog.isNetworkPath(f) { return TransferProgress.measure(f).bytes }
            return -1
        }
        do {
            let final = try copyVerifiedInner(src, to: target, progress: progress)
            if IOLog.network != nil || IOLog.disk != nil {
                IOLog.copy("COPY", src: src, dst: final, bytes: size(final), seconds: Date().timeIntervalSince(t0))
            }
            return final
        } catch {
            if IOLog.network != nil || IOLog.disk != nil {
                let code = (error as? FileOpError)?.code ?? "E-COPY"
                var stopped = false
                if case FileOpError.cancelled? = error as? FileOpError { stopped = true }
                IOLog.copy(stopped ? "COPY-STOPPED" : "COPY-FAILED", src: src, dst: target,
                           bytes: known ?? -1, seconds: Date().timeIntervalSince(t0), error: code)
            }
            throw error
        }
    }

    private func copyVerifiedInner(_ src: String, to target: String, progress: TransferProgress? = nil) throws -> String {
        let dir = Paths.parent(target)
        // 0.17.3: not started at all when it can't fit (rather than filling the disk and failing late).
        var e: Int32 = 0
        let need: Int64? = progress?.plannedBytes(src) ?? Sys.lstatInfo(src, &e).flatMap { $0.isRegular ? $0.size : nil }
        if let n = need, let free = platform.freeBytes(dir), n + FileOperations.spaceMargin > free {
            throw FileOpError.refused("Not enough free space for \"\(Paths.lastComponent(src))\": it needs \(FileOperations.sizeWords(n)), the destination has \(FileOperations.sizeWords(max(0, free))) free. Nothing was copied.")
        }
        let temp = Paths.join(dir, ".find-partial-\(UUID().uuidString)-\(Paths.lastComponent(target))")
        progress?.partial(temp)
        let note = noteBegin(["PARTIAL " + temp])
        defer { noteEnd(note) }
        do {
            // 0.17.1: each file inside is reported (the Copies window's second bar) and Stop is checked
            // before each one - a folder stops between files, not only after the whole folder.
            try platform.copyItem(src, temp, onFile: progress == nil ? nil : { s, d, size in
                guard let pr = progress else { return true }
                if pr.stopRequested { return false }
                if size >= 0 { pr.innerFile(source: s, copy: d, size: size) }   // -1: only "go on?"
                return true
            })
        } catch {
            discardPartial(temp)
            if case FileOpError.cancelled = error { progress?.note("Stopped in \(Paths.lastComponent(src)): its unfinished copy went to the Trash") }
            if let fe = error as? FileOpError { throw fe }
            throw FileOpError.refused("Copy of \"\(Paths.lastComponent(src))\" failed: \(error)")
        }
        progress?.note("Checking \(Paths.lastComponent(src))")
        if let why = FileOperations.compareTrees(src, temp) {
            discardPartial(temp)
            throw FileOpError.verifyFailed(src, why)
        }
        var finalPath = target
        do {
            try platform.exclusiveRename(temp, finalPath)
        } catch {
            finalPath = Paths.join(dir, FileOperations.uniqueName(for: Paths.lastComponent(target), in: dir))
            do {
                try platform.exclusiveRename(temp, finalPath)
            } catch {
                discardPartial(temp)
                throw FileOpError.refused("The copy of \"\(Paths.lastComponent(src))\" could not be given its final name.")
            }
        }
        return finalPath
    }

    /// A failed partial copy is moved to the Trash (never deleted), so nothing is lost even then.
    private func discardPartial(_ temp: String) {
        guard Sys.exists(temp) else { return }
        do {
            let t = try toTrash(temp)
            log("PARTIAL COPY moved to Trash: \(t)")
        } catch {
            log("PARTIAL COPY left in place (could not trash): \(temp)")
        }
    }

    /// nil when `b` matches `a`: same relative paths, kinds, file sizes and link targets.
    static func compareTrees(_ a: String, _ b: String) -> String? {
        var ea: Int32 = 0, eb: Int32 = 0
        guard let ia = Sys.lstatInfo(a, &ea) else { return "source unreadable (\(Sys.errorText(ea)))" }
        guard let ib = Sys.lstatInfo(b, &eb) else { return "copy missing (\(Sys.errorText(eb)))" }
        if ia.isDirectory != ib.isDirectory || ia.isSymlink != ib.isSymlink || ia.isRegular != ib.isRegular {
            return "item type differs at \(a)"
        }
        if ia.isRegular && ia.size != ib.size {
            return "size differs at \(Paths.lastComponent(a)) (\(ia.size) vs \(ib.size) bytes)"
        }
        if ia.isSymlink {
            if Sys.readLink(a) != Sys.readLink(b) { return "link target differs at \(a)" }
            return nil
        }
        if ia.isDirectory {
            guard let na = try? FileManager.default.contentsOfDirectory(atPath: a) else { return "source folder unreadable: \(a)" }
            guard let nb = try? FileManager.default.contentsOfDirectory(atPath: b) else { return "copied folder unreadable: \(b)" }
            if Set(na) != Set(nb) {
                let missing = Set(na).subtracting(Set(nb))
                return "folder contents differ in \(Paths.lastComponent(a)) (\(missing.count) missing)"
            }
            for n in na {
                if let why = compareTrees(Paths.join(a, n), Paths.join(b, n)) { return why }
            }
        }
        return nil
    }

    // MARK: - Colour labels (Finder tags)

    func tagNames(_ path: String) -> [String] {
        return platform.tagNames(path)
    }

    /// Replace an item's tags (metadata only). Returns an undo record.
    func setTagNames(_ path: String, _ names: [String]) throws -> UndoRecord {
        let old = platform.tagNames(path)
        try platform.setTagNames(path, names)
        log("TAGS \(path): \(old) -> \(names)")
        return .tagsChanged([(path, old)])
    }

    /// Finder behaviour: if every item already has this colour, remove it from all; otherwise add it to all.
    /// Other tags on the items are kept.
    func toggleColorLabel(_ paths: [String], colorIndex: Int) -> BatchReport {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        var report = BatchReport()
        guard colorIndex >= 0 && colorIndex < ColorLabel.names.count else { return report }
        let name = ColorLabel.names[colorIndex]
        let current = paths.map { (p: $0, names: platform.tagNames($0)) }
        let allHave = !current.isEmpty && current.allSatisfyCompat { $0.names.contains(name) }
        var undo: [(path: String, names: [String])] = []
        for c in current {
            var newNames = c.names.filter { $0 != name }
            if !allHave { newNames.append(name) }
            if newNames == c.names { continue }
            do {
                try platform.setTagNames(c.p, newNames)
                undo.append((c.p, c.names))
                report.done.append((c.p, c.p))
                log("LABEL \(allHave ? "removed" : "added") \(name): \(c.p)")
            } catch let e as FileOpError {
                report.failed.append((c.p, e))
            } catch {
                report.failed.append((c.p, .refused("\(error)")))
            }
        }
        if !undo.isEmpty { report.undo = .tagsChanged(undo) }
        return report
    }

    // MARK: - Compress and alias

    /// Zip items that share one folder. One item: "<name>.zip" made with ditto (keeps Mac metadata, like Finder);
    /// several: "Archive.zip". Written under a temporary name, then renamed without overwriting.
    func compress(_ paths: [String]) throws -> (String, UndoRecord) {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        guard let first = paths.first else { throw FileOpError.refused("Nothing to compress.") }
        let dir = Paths.parent(first)
        for p in paths where Paths.parent(p) != dir {
            throw FileOpError.refused("Items from different folders can't be compressed together.")
        }
        let base = paths.count == 1 ? Paths.lastComponent(first) + ".zip" : "Archive.zip"
        let temp = Paths.join(dir, ".find-partial-\(UUID().uuidString).zip")
        let note = noteBegin(["PARTIAL " + temp])
        defer { noteEnd(note) }
        let task = Process()
        task.currentDirectoryPath = dir
        let ditto = "/usr/bin/ditto"
        if paths.count == 1 && Sys.exists(ditto) {
            task.launchPath = ditto
            task.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", Paths.lastComponent(first), temp]
        } else {
            task.launchPath = "/usr/bin/zip"
            task.arguments = ["-q", "-r", "-y", temp] + paths.map { Paths.lastComponent($0) }
        }
        task.launch()
        task.waitUntilExit()
        var e: Int32 = 0
        guard task.terminationStatus == 0, let info = Sys.lstatInfo(temp, &e), info.size > 0 else {
            discardPartial(temp)
            throw FileOpError.refused("Compressing failed (\(task.launchPath ?? "") exit code \(task.terminationStatus)). Nothing was changed.")
        }
        var final = Paths.join(dir, FileOperations.uniqueName(for: base, in: dir))
        do {
            try platform.exclusiveRename(temp, final)
        } catch {
            final = Paths.join(dir, FileOperations.uniqueName(for: base, in: dir))
            do {
                try platform.exclusiveRename(temp, final)
            } catch {
                discardPartial(temp)
                throw error
            }
        }
        log("COMPRESS \(paths.count) item(s) -> \(final)")
        return (final, .createdItems([final], label: "Compress"))
    }

    /// Save new content (e.g. a contact sheet PDF) as a new file in `dir`. Never overwrites: a taken name
    /// becomes "name 2.pdf". Written under a hidden temporary name with O_EXCL, read back and compared,
    /// then renamed into place with the no-overwrite rename. Undo moves the new file to the Trash.
    func writeNewFile(_ data: Data, in dir: String, name: String) throws -> (String, UndoRecord) {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        if let why = FileOperations.nameProblem(name) { throw FileOpError.invalidName(name, why) }
        var di: Int32 = 0
        guard let dinfo = Sys.statInfo(dir, &di), dinfo.isDirectory else { throw FileOpError.notFound(dir) }
        try FileFence.shared.check([Paths.join(dir, name)])
        let temp = Paths.join(dir, ".find-partial-\(UUID().uuidString)-\(name)")
        let note = noteBegin(["PARTIAL " + temp])
        defer { noteEnd(note) }
        let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        if fd < 0 { throw FileOpError.system("Save", errno, temp) }
        var written = 0
        var writeError: Int32 = 0
        data.withUnsafeBytes { (raw: UnsafePointer<UInt8>) -> Void in
            while written < data.count {
                let n = write(fd, raw.advanced(by: written), data.count - written)
                if n <= 0 { writeError = errno; break }
                written += n
            }
        }
        let syncOK = fsync(fd) == 0
        close(fd)
        if written != data.count || !syncOK {
            discardPartial(temp)
            throw FileOpError.refused("Saving \"\(name)\" failed (\(Sys.errorText(writeError)), code \(writeError)). Nothing was changed.")
        }
        guard let back = FileManager.default.contents(atPath: temp), back == data else {
            discardPartial(temp)
            throw FileOpError.verifyFailed(temp, "the saved file did not read back identical")
        }
        var final = Paths.join(dir, FileOperations.uniqueName(for: name, in: dir))
        do {
            try platform.exclusiveRename(temp, final)
        } catch {
            final = Paths.join(dir, FileOperations.uniqueName(for: name, in: dir))
            do {
                try platform.exclusiveRename(temp, final)
            } catch {
                discardPartial(temp)
                throw error
            }
        }
        log("SAVE NEW FILE \(final) (\(data.count) bytes, verified)")
        return (final, .createdItems([final], label: "Save"))
    }

    /// alpha.110 (InstaBinder, plugin protocol 4): a plugin's own working file (an .instabinder binder,
    /// saved a moment after every change) replaced as a whole. The new content is written under a hidden
    /// name beside it, read back and compared, then swapped in as writeMetadata does it (one replacing
    /// rename where the volume can; else the old one aside under a hidden name, noted, then removed): no
    /// Trash copy per save, and either the old or the new file is there at every moment. Only an existing
    /// plain file whose extension is in `allowedExtensions`; never a folder, a link or anything else.
    /// The first save of a working file is writeNewFile (a free name, never over another file).
    @discardableResult
    func writeWorkingFile(_ data: Data, replacing path: String, allowedExtensions: Set<String>) throws -> String {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        let name = Paths.lastComponent(path), dir = Paths.parent(path)
        if let why = FileOperations.nameProblem(name) { throw FileOpError.invalidName(name, why) }
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, allowedExtensions.contains(ext) else {
            throw FileOpError.refused("\"\(name)\" is not a working file PhotoLab saves for a plugin. Nothing was changed.")
        }
        var e: Int32 = 0
        guard let info = Sys.lstatInfo(path, &e) else { throw FileOpError.notFound(path) }
        guard info.isRegular else { throw FileOpError.refused("\"\(name)\" is not a plain file. Nothing was changed.") }
        try FileFence.shared.check([path])
        let temp = Paths.join(dir, ".find-partial-\(UUID().uuidString)-\(name)")
        let note = noteBegin(["PARTIAL " + temp])
        defer { noteEnd(note) }
        let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        if fd < 0 { throw FileOpError.system("Save", errno, temp) }
        var written = 0
        var writeError: Int32 = 0
        data.withUnsafeBytes { (raw: UnsafePointer<UInt8>) -> Void in
            while written < data.count {
                let n = write(fd, raw.advanced(by: written), data.count - written)
                if n <= 0 { writeError = errno; break }
                written += n
            }
        }
        let syncOK = fsync(fd) == 0
        close(fd)
        if written != data.count || !syncOK {
            discardPartial(temp)
            throw FileOpError.refused("Saving \"\(name)\" failed (\(Sys.errorText(writeError)), code \(writeError)). The earlier version is unchanged.")
        }
        guard let back = FileManager.default.contents(atPath: temp), back == data else {
            discardPartial(temp)
            throw FileOpError.verifyFailed(temp, "the saved file did not read back identical")
        }
        let (err, swapNote) = swapInVerified(temp, path, isRaw: false)
        if let err = err {
            discardPartial(temp)
            throw err
        }
        if let n = swapNote { log("NOTE \(n)") }
        log("SAVE WORKING FILE \(path) (\(data.count) bytes, verified)")
        return path
    }

    /// Make a Finder alias next to the item ("<name> alias").
    func makeAlias(_ path: String) throws -> (String, UndoRecord) {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        guard Sys.exists(path) else { throw FileOpError.notFound(path) }
        let dir = Paths.parent(path)
        let temp = Paths.join(dir, ".find-partial-\(UUID().uuidString)")
        let note = noteBegin(["PARTIAL " + temp])
        defer { noteEnd(note) }
        do {
            try platform.makeAlias(target: path, at: temp)
        } catch {
            discardPartial(temp)
            throw error
        }
        let final = Paths.join(dir, FileOperations.uniqueName(for: Paths.lastComponent(path) + " alias", in: dir))
        do {
            try platform.exclusiveRename(temp, final)
        } catch {
            discardPartial(temp)
            throw error
        }
        log("ALIAS \(final) -> \(path)")
        return (final, .createdItems([final], label: "Make Alias"))
    }

    // MARK: - Ratings and metadata (Photography mode) - see MetadataEdit.swift

    /// Write a rating / metadata change to pictures, the way Photo Mechanic reads it (RAW: 0.18 - the RAW's
    /// own IPTC/XMP fields and its sidecar, with the same complete set; JPEG/TIFF: embedded XMP + IPTC;
    /// PNG/HEIC: embedded XMP). Only metadata fields are written - never the picture data. For every file:
    ///  1. a copy is made next to it under a hidden temporary name (noted for crash recovery);
    ///  2. ExifTool changes the COPY (Finder tags, labels and creation date kept);
    ///  3. the copy is read back: every value must be what was asked, and the picture data must be
    ///     bit-for-bit the same as the original's (ExifTool's image-data fingerprint) - for a RAW type
    ///     ExifTool can't fingerprint, this check is not possible and is noted in the report;
    ///  4. only then does the copy take the original's name. The previous version is removed (PhotoLab S4:
    ///     RAWs too - no copy in the Trash). Find 0.18 put a RAW's previous version in the Trash as
    ///     "<name> (before metadata edit).<ext>".
    /// Any failure leaves the original exactly as it was. Groups of 50.
    func writeMetadata(_ images: [String], change: MetaChange, progress: ((Int, Int) -> Void)? = nil) -> BatchReport {
        return writeMetadata(images.map { ($0, change) }, progress: progress)
    }

    /// Each picture with its own change (Find & Replace in metadata; Undo).
    /// `transfer` (0.18.2): the Copies window's progress (pictures and bytes done, notes as they come);
    /// `isCancelled`: checked before each group - pictures already done stay done (each is complete).
    /// alpha.51: called after a picture's metadata was rewritten (its size / date changed, its pixels did
    /// not), so cached thumbnails can follow it instead of being made again from the file.
    /// alpha.94: metadata groups written side by side (each its own read / write / check / swap).
    static var metadataWorkers = 3
    /// alpha.126: big pictures written in a lane of their own (MetaLanes). Set from Settings > Photography.
    static var metadataLanes = true
    static var metadataRewritten: ((String, (Int64, Double), (Int64, Double)) -> Void)?
    /// alpha.73: called with a picture whose orientation was written (Rotate, or its Undo): its saved and shown
    /// thumbnails are out of date even where the picture file itself did not change (a RAW's sidecar).
    static var pictureTurned: ((String) -> Void)?

    /// alpha.165 (user): `working(worker, files)` - the files a worker starts on (their names; [] when it is done
    /// with them), for the progress sheet's list. Called from the workers' threads.
    func writeMetadata(_ items: [(image: String, change: MetaChange)], progress: ((Int, Int) -> Void)? = nil,
                       transfer: TransferProgress? = nil, isCancelled: () -> Bool = { false },
                       working: ((Int, [String]) -> Void)? = nil) -> BatchReport {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        var report = BatchReport()
        guard let tool = metadataTool else {
            report.notes.append("ExifTool is not available, so nothing was written.")
            return report
        }
        // 0.18.14: one picture is written once per run, whatever the list says (a share's folder listing
        // taken during renames can name a file twice; 0.18.13 then changed one NEF twice in one group).
        // The same picture listed twice gets its changes merged, in order; paths are compared as the files
        // they are (device + file number), so other spellings of one file count as one.
        var seenFile: [String: Int] = [:]
        var uniq: [(image: String, change: MetaChange)] = []
        for it in items where !it.change.isEmpty {
            var e: Int32 = 0
            let k = Sys.statInfo(it.image, &e).map { "\($0.device):\($0.inode)" } ?? Paths.normalize(it.image, home: "/").precomposedStringWithCanonicalMapping
            if let i = seenFile[k] {
                uniq[i].change = uniq[i].change.then(it.change)
                log("METADATA listed twice, written once: \(it.image)")
            } else {
                seenFile[k] = uniq.count
                uniq.append(it)
            }
        }
        var items = uniq
        if items.isEmpty { return report }
        // alpha.73 (Rotate Left / Right): each picture's orientation now (as Photo Mechanic shows it: the XMP one,
        // else the EXIF one), turned by the asked quarter turns, is what gets written.
        var orientationBefore: [String: Int] = [:]
        let turning = items.indices.filter { items[$0].change.rotate != nil && items[$0].change.orientation == nil }
        if !turning.isEmpty {
            var fileOf: [String: String] = [:]
            for i in turning { fileOf[items[i].image] = PhotoFormats.isRaw(items[i].image) ? MetaPlan.currentFile(for: items[i].image).file : items[i].image }
            let recs = tool.read(["-XMP-tiff:Orientation#", "-EXIF:Orientation#"], files: Array(Set(fileOf.values)))
            for i in turning {
                let img = items[i].image
                let now = MetaPlan.orientation(in: recs[fileOf[img] ?? img] ?? [:])
                orientationBefore[img] = now
                items[i].change.orientation = MetaPlan.rotated(now, items[i].change.rotate ?? 0)
                items[i].change.rotate = nil
            }
        }
        for i in items.indices { items[i].change.rotate = nil }
        let readTags = MetaPlan.readTags(for: MetaTarget(image: "", file: "", kind: .embedded(iptc: true)))
        // 0.18.11: Find's own reader for the files it can read (sidecars, JPEG, TIFF-type RAWs); ExifTool
        // for the rest (and for anything Find's reader isn't sure of).
        var nativeReads = 0, exifToolReads = 0
        // 0.18.13: where the time goes, by step (one TIMING line in the log per run).
        var tm: [String: Double] = [:]
        var tmCount: [String: Int] = [:]
        let tStart = Date()
        let tmLock = NSLock()                   // alpha.94: groups run side by side
        func addTime(_ k: String, _ secs: Double, _ n: Int) {
            tmLock.lock(); tm[k, default: 0] += secs; tmCount[k, default: 0] += n; tmLock.unlock()
        }
        func timed<T>(_ k: String, _ n: Int = 1, _ f: () -> T) -> T {
            let t0 = Date()
            let r = f()
            addTime(k, Date().timeIntervalSince(t0), n)
            return r
        }
        // 0.18.13: what was read for a RAW's full set is reused for Undo (same file, same run, not yet written).
        var readCache: [String: [String: Any]] = [:]
        let rcLock = NSLock()
        var exifWhy: [String: Int] = [:]
        func readValues(_ files: [String]) -> [String: [String: Any]] {
            var out: [String: [String: Any]] = [:]
            var rest: [String] = []
            var native = 0
            var why: [String] = []
            for f in files {
                rcLock.lock(); let cached = readCache[f]; rcLock.unlock()
                if let r = cached { out[f] = r; continue }
                if MetaPlan.nativeRead, NativeMeta.canRead(f), Sys.exists(f) {
                    if let r = NativeMeta.read(f) { out[f] = r; native += 1; continue }
                    why.append(NativeMeta.whyNot(f))
                } else {
                    why.append(NativeMeta.canRead(f) ? "off" : "format " + Paths.fileExtension(f).lowercased())
                }
                rest.append(f)
            }
            if !rest.isEmpty {
                // alpha.97b (user's timing: old values took most of the time): -fast2 - ExifTool skips the
                // maker notes (slow to decode in raws), which hold none of the fields read here
                for (k, v) in tool.read(["-fast2"] + readTags, files: rest) { out[k] = v }
            }
            rcLock.lock()
            for w in why { exifWhy[w, default: 0] += 1 }
            nativeReads += native; exifToolReads += rest.count
            for (k, v) in out { readCache[k] = v }
            rcLock.unlock()
            return out
        }
        // RAW pictures: the current set (the newer of the RAW's own and its sidecar's) is read first, so
        // the RAW and its sidecar can both be written with the same complete values.
        var changeFor: [String: MetaChange] = [:]
        var undoFor: [String: MetaChange] = [:]
        for it in items { changeFor[it.image] = it.change }
        let raws = items.map { $0.image }.filter { PhotoFormats.isRaw($0) }
        var currentFileOf: [String: String] = [:]
        for r in raws { currentFileOf[r] = MetaPlan.currentFile(for: r).file }
        var start0 = 0
        while start0 < raws.count {
            let chunk = Array(raws[start0..<min(raws.count, start0 + 50)])
            start0 += 50
            let recs = timed("RAW pre-read", chunk.count) { readValues(chunk.compactMap { currentFileOf[$0] }) }
            for r in chunk {
                let rec = recs[currentFileOf[r] ?? r] ?? [:]
                if let c = changeFor[r] {
                    changeFor[r] = MetaPlan.complete(c, current: rec)
                    undoFor[r] = MetaPlan.complete(MetaChange(), current: rec)   // Undo: the full set as it was
                    if c.orientation != nil { undoFor[r]?.orientation = orientationBefore[r] ?? MetaPlan.orientation(in: rec) }
                }
            }
        }
        let targets = MetaPlan.targets(items.map { $0.image })
        var work: [(t: MetaTarget, change: MetaChange)] = []
        for t in targets {
            if case .unsupported(let why) = t.kind {
                report.skipped.append("\(Paths.lastComponent(t.image)): \(why)")
            } else if let c = changeFor[t.image], MetaPlan.hasEffect(c, for: t) {
                work.append((t, c))
            }
        }
        // 0.18.14: and never two jobs on one file (two of them changing it in place in one group, each
        // checking against the other's bytes, was the 0.18.13 E-OP-VERIFY on a share).
        var seenTargets = Set<String>()
        var sizeOf: [String: Int64] = [:]           // alpha.126: for the lanes (MetaLanes), from the same look
        work = work.filter { w in
            var e: Int32 = 0
            let st = Sys.statInfo(w.t.file, &e)
            if let st = st { sizeOf[w.t.file] = st.size }
            let k = st.map { "\($0.device):\($0.inode)" } ?? Paths.normalize(w.t.file, home: "/")
            if seenTargets.contains(k) {
                if w.t.kind == .sidecarNew { report.skipped.append("\(Paths.lastComponent(w.t.image)): another picture's new sidecar has the same name (\(Paths.lastComponent(w.t.file)))") }
                log("METADATA written once, not twice: \(w.t.file)")
                return false
            }
            seenTargets.insert(k)
            return true
        }
        log("METADATA \(items.count == 1 ? items[0].change.describe : "\(items.count) pictures") - \(work.count) file(s) to write")
        if let tp = transfer {
            var e: Int32 = 0
            tp.plan(files: work.count, bytes: work.reduce(Int64(0)) { $0 + (Sys.lstatInfo($1.t.file, &e)?.size ?? 0) })
        }
        var undoItems: [(image: String, change: MetaChange)] = []
        var undoDone = Set<String>()
        var rawFailed: [String: Bool] = [:]     // RAW image -> its own file was not written
        var finished = 0
        let total = work.count
        var fallbackImages = Set<String>()
        // alpha.94 (user: "metadata writes move in chunks, Photo Mechanic's is one sustained write"): small
        // groups (6) go through all the steps on their own, several at a time (metadataWorkers), each worker
        // taking the next group as soon as its own is done - so reading, writing, checking and swapping
        // overlap and the progress moves file by file. Before, one group of 24 went step by step and every
        // step waited for the slowest file of the group. Never two jobs on one file (made sure above).
        let shared = NSLock()
        func tick() {
            shared.lock(); defer { shared.unlock() }      // in order, one at a time
            finished += 1
            progress?(finished, max(total, finished))
        }
        func claimUndo(_ img: String) -> Bool { shared.lock(); defer { shared.unlock() }; return undoDone.insert(img).inserted }
        func runGroup(_ groupIn: [(t: MetaTarget, change: MetaChange)]) -> (report: BatchReport, undo: [(image: String, change: MetaChange)], rawFailed: [String: Bool]) {
            var group = groupIn
            var report = BatchReport()
            var undoItems: [(image: String, change: MetaChange)] = []
            var rawFailed: [String: Bool] = [:]
                // 1. Old values (for Undo) and picture fingerprints of the originals (as the setting asks).
                let mode = MetaPlan.writeMode
                func needsPrint(_ file: String) -> Bool {
                    // alpha.60: a PSD (layered work) is always checked, whatever the speed setting. alpha.132: a PDF too.
                    if PSDImageCheck.isPSD(file) || PDFUpdateCheck.isPDF(file) { return true }
                    switch mode {
                    case .workingCopy, .fingerprint: return true
                    case .fingerprintLocal: return !IOLog.isNetworkPath(file)
                    case .fast: return false
                    }
                }
                let existing = group.filter { $0.t.kind != .sidecarNew }.map { $0.t.file }
                // Review #5 (alpha.123): each file as it was when its values were read (file number, size, date);
                // a file found different just before it is changed or replaced was saved by someone else
                // meanwhile, and is left alone.
                var identity: [String: StatInfo] = [:]
                for f in existing { var e: Int32 = 0; if let st = Sys.statInfo(f, &e) { identity[f] = st } }
                func refreshIdentity(_ f: String) { var e: Int32 = 0; identity[f] = Sys.statInfo(f, &e) }
                let before = existing.isEmpty ? [:] : timed("old values", existing.count) { readValues(existing) }
                // alpha.51 (user): a file that already has these values (red on a red picture) is not written,
                // copied, read back or checked - its values were just read above, fresh from the disk (the
                // screen can be out of date: other people change files on the share).
                group = group.filter { w in
                    guard w.t.kind != .sidecarNew, let rec = before[w.t.file], MetaPlan.unchanged(w.change, current: rec, target: w.t) else { return true }
                    report.unchanged.append(w.t.file)
                    tick()
                    log("METADATA already so, not written: \(w.t.file)")
                    return false
                }
                if group.isEmpty { return (report, undoItems, rawFailed) }
                // The pictures' own size and date before they are changed (their cached thumbnails follow them).
                var stampBefore: [String: (Int64, Double)] = [:]
                if FileOperations.metadataRewritten != nil {
                    for w in group where w.t.kind != .sidecarNew && w.t.kind != .sidecarExisting {
                        if let st = identity[w.t.file] { stampBefore[w.t.file] = (st.size, st.modified) }
                    }
                }
                // alpha.73: a turned picture's saved thumbnails don't follow it (they show it the old way up).
                let turnedFiles = Set(group.filter { $0.change.orientation != nil }.map { $0.t.file })
                let turnedImages = Set(group.filter { $0.change.orientation != nil }.map { $0.t.image })
                defer {
                    let doneFiles = Set(report.done.map { $0.to } + report.done.map { $0.from })
                    for img in turnedImages where group.contains(where: { $0.t.image == img && doneFiles.contains($0.t.file) }) {
                        FileOperations.pictureTurned?(img)
                    }
                    let written = stampBefore.isEmpty ? [] : Set(report.done.map { $0.to })
                    for (f, old) in stampBefore where written.contains(f) && !turnedFiles.contains(f) {
                        var e: Int32 = 0
                        if let st = Sys.lstatInfo(f, &e), st.size != old.0 || st.modified != old.1 {
                            FileOperations.metadataRewritten?(f, old, (st.size, st.modified))
                        }
                    }
                }
                // 0.18.8 "Faster: change the metadata in place" (Settings): only the metadata part of the file is
                // written. What can't be done that way (or doesn't check out) goes the normal way below.
                if MetaPlan.inPlace {
                    var patched: [(w: (t: MetaTarget, change: MetaChange), plan: InPlacePlan, note: String?)] = []
                    var notRestored = Set<String>()
                    for w in group {
                        let isFile: Bool
                        switch w.t.kind { case .embedded, .embeddedRaw: isFile = true; default: isFile = false }
                        // alpha.73: an orientation change goes the normal way (ExifTool), not in place.
                        guard isFile, w.change.orientation == nil, InPlaceMeta.canTry(w.t.file) else { continue }
                        let pl = MetaPlan.places(for: w.t)
                        let vals = InPlaceValues(w.change, current: before[w.t.file] ?? [:])
                        // A RAW type's IPTC is written only where the file already has the IPTC entry or is a TIFF/NEF/DNG.
                        guard let plan = timed("in place: plan", 1, { InPlaceMeta.plan(path: w.t.file, values: vals, xmp: pl.xmp, iptc: pl.iptc) }) else { continue }
                        let tPatch = Date()
                        defer { addTime("in place: write", Date().timeIntervalSince(tPatch), 1) }
                        // Review #5: not over a file someone else saved since its values were read.
                        if changedSince(w.t.file, identity[w.t.file]) { continue }
                        let note = noteBegin(patchNote(w.t.file, plan))
                        do {
                            try platform.patchFile(w.t.file, writes: plan.blocks)
                            if !plan.pointers.isEmpty { try platform.patchFile(w.t.file, writes: plan.pointers) }
                            patched.append((w, plan, note))
                            log("METADATA IN PLACE \(plan.summary): \(w.t.file)")
                            IOLog.onFile("METADATA in place", path: w.t.file, read: 0,
                                         written: Int64(plan.blocks.reduce(0) { $0 + $1.data.count } + plan.pointers.reduce(0) { $0 + $1.data.count }), seconds: 0)
                        } catch {
                            if restoreInPlace(w.t.file, plan) {
                                noteEnd(note)
                                refreshIdentity(w.t.file)
                                log("METADATA IN PLACE refused (\(error)), the normal way instead: \(w.t.file)")
                            } else {
                                // Review #2: the note stays (the next start puts the old bytes back); nothing more here.
                                notRestored.insert(w.t.file)
                                report.failed.append((w.t.image, FileOperations.notPutBack(w.t.file)))
                                if w.t.kind == .embeddedRaw { rawFailed[w.t.image] = true }
                            }
                        }
                    }
                    if !patched.isEmpty {
                        // 0.18.10: ExifTool reads every value back (default), or the fast check of the bytes written.
                        let tCheck = Date()
                        defer { addTime("in place: check", Date().timeIntervalSince(tCheck), patched.count) }
                        let back: [String: [String: Any]] = MetaPlan.inPlaceExifToolCheck ? tool.read(readTags, files: patched.map { $0.w.t.file }) : [:]
                        var done = Set<String>()
                        for p in patched {
                            let rec = back[p.w.t.file] ?? [:]
                            // 0.18.11: the fast check also reads every value back with Find's own reader.
                            let ok = MetaPlan.inPlaceExifToolCheck
                                ? (back[p.w.t.file] != nil && MetaPlan.verify(p.w.change, readBack: rec, target: p.w.t) == nil)
                                : (InPlaceMeta.readsBack(p.w.t.file, p.plan) &&
                                   (NativeMeta.read(p.w.t.file).map { MetaPlan.verify(p.w.change, readBack: $0, target: p.w.t) == nil } ?? false))
                            if !ok {
                                // Not as asked: the old bytes go back, and the normal way is used.
                                guard restoreInPlace(p.w.t.file, p.plan) else {
                                    // Review #2: the note stays (the next start puts the old bytes back).
                                    notRestored.insert(p.w.t.file)
                                    report.failed.append((p.w.t.image, FileOperations.notPutBack(p.w.t.file)))
                                    if p.w.t.kind == .embeddedRaw { rawFailed[p.w.t.image] = true }
                                    continue
                                }
                                noteEnd(p.note)
                                refreshIdentity(p.w.t.file)
                                log("METADATA IN PLACE did not check out (\(MetaPlan.inPlaceExifToolCheck ? (MetaPlan.verify(p.w.change, readBack: rec, target: p.w.t) ?? "unreadable") : "bytes / structure")), put back; the normal way instead: \(p.w.t.file)")
                                continue
                            }
                            noteEnd(p.note)
                            done.insert(p.w.t.file)
                            report.done.append((p.w.t.image, p.w.t.file))
                            if claimUndo(p.w.t.image) {
                                var u = undoFor[p.w.t.image] ?? MetaPlan.undoChange(for: p.w.change, before: before[p.w.t.file] ?? [:])
                                if p.w.change.orientation != nil, let ob = orientationBefore[p.w.t.image] { u.orientation = ob }
                                undoItems.append((p.w.t.image, u))
                            }
                            tick()
                        }
                        group = group.filter { !done.contains($0.t.file) }
                    }
                    if !notRestored.isEmpty { group = group.filter { !notRestored.contains($0.t.file) } }
                }
                // 0.18.7: JPEGs are checked natively after writing (JPEGImageCheck), not with ExifTool's slow hash.
                let picFiles = group.filter { if case .embedded = $0.t.kind { return true }; return $0.t.kind == .embeddedRaw }
                    .map { $0.t.file }.filter { needsPrint($0) && !NativePictureCheck.handles($0) }
                let hashBefore = picFiles.isEmpty ? [:] : timed("picture fingerprints before", picFiles.count) { tool.imageHashes(picFiles) }
                // 2. The working copies (0.18.5: only in the "working copy" mode; otherwise ExifTool writes the new
                //    version straight beside the original in step 3, under the same kind of hidden name).
                var jobs: [(t: MetaTarget, change: MetaChange, temp: String, note: String?)] = []
                var beside = Set<String>()          // temps ExifTool makes itself from the original
                var nativeAfter: [String: [String: Any]] = [:]   // 0.18.11: sidecars Find wrote itself, as read back
                let groupPrefix = ".find-partial-\(UUID().uuidString.prefix(12))-"
                for w in group {
                    let t = w.t
                    let dir = Paths.parent(t.file)
                    let temp = Paths.join(dir, groupPrefix + Paths.lastComponent(t.file))
                    if case .embedded = t.kind, needsPrint(t.file), !NativePictureCheck.handles(t.file), hashBefore[t.file] == nil {
                        report.failed.append((t.image, .refused("\(Paths.lastComponent(t.image)): its picture data could not be fingerprinted, so a change could not be verified. Nothing was written.")))
                        continue
                    }
                    if t.kind == .sidecarNew {
                        if Sys.exists(t.file) {
                            report.failed.append((t.image, .targetExists(t.file)))
                            continue
                        }
                        let note = noteBegin(["PARTIAL " + temp])
                        if MetaPlan.nativeSidecar && w.change.orientation == nil, let rec = timed("sidecars by PhotoLab", 1, { writeSidecarNatively(t, w.change, current: [:], temp: temp) }) {
                            nativeAfter[temp] = rec
                        }
                        jobs.append((t, w.change, temp, note))
                        continue
                    }
                    if t.kind == .sidecarExisting && MetaPlan.nativeSidecar && w.change.orientation == nil {
                        // 0.18.11: Find writes the new version of the sidecar itself, beside the old one.
                        let note = noteBegin(["PARTIAL " + temp])
                        if Sys.exists(temp) {
                            report.failed.append((t.image, .targetExists(temp)))
                            noteEnd(note)
                            continue
                        }
                        if let rec = timed("sidecars by PhotoLab", 1, { writeSidecarNatively(t, w.change, current: before[t.file] ?? [:], temp: temp) }) {
                            nativeAfter[temp] = rec
                            jobs.append((t, w.change, temp, note))
                            continue
                        }
                        noteEnd(note)       // not one Find can write itself: ExifTool, below
                    }
                    var e: Int32 = 0
                    guard let info = Sys.statInfo(t.file, &e) else {
                        report.failed.append((t.image, .notFound(t.file)))
                        if t.kind == .embeddedRaw { rawFailed[t.image] = true }
                        continue
                    }
                    if let free = platform.freeBytes(dir), info.size + FileOperations.spaceMargin > free {
                        report.failed.append((t.image, .refused("Not enough free space next to \"\(Paths.lastComponent(t.file))\" for its working copy. Nothing was written.")))
                        if t.kind == .embeddedRaw { rawFailed[t.image] = true }
                        continue
                    }
                    let note = noteBegin(["PARTIAL " + temp])
                    if mode != .workingCopy {
                        if Sys.exists(temp) {
                            report.failed.append((t.image, .targetExists(temp)))
                            noteEnd(note)
                            continue
                        }
                        beside.insert(temp)
                        IOLog.onFile("METADATA new version beside the original", path: t.file, read: info.size, written: info.size, seconds: 0)
                        jobs.append((t, w.change, temp, note))
                        continue
                    }
                    let tCopy = Date()
                    do {
                        try platform.copyItem(t.file, temp)
                        // I/O logs: the working copy, and ExifTool reading and rewriting it (about the same again).
                        IOLog.onFile("METADATA working copy + ExifTool rewrite (approx.)", path: t.file, read: info.size * 2, written: info.size * 2,
                                     seconds: Date().timeIntervalSince(tCopy))
                    } catch {
                        IOLog.onFile("METADATA working copy", path: t.file, read: -1, written: -1, seconds: Date().timeIntervalSince(tCopy),
                                     error: (error as? FileOpError)?.code ?? "E-OP-SYS")
                        report.failed.append((t.image, (error as? FileOpError) ?? .system("Copy", EIO, t.file)))
                        discardPartial(temp)
                        noteEnd(note)
                        if t.kind == .embeddedRaw { rawFailed[t.image] = true }
                        continue
                    }
                    if Sys.statInfo(temp, &e)?.size != info.size {
                        report.failed.append((t.image, .verifyFailed(t.file, "the working copy is not the same size")))
                        discardPartial(temp)
                        noteEnd(note)
                        if t.kind == .embeddedRaw { rawFailed[t.image] = true }
                        continue
                    }
                    jobs.append((t, w.change, temp, note))
                }
                if jobs.isEmpty { return (report, undoItems, rawFailed) }
                // 3. Change the copies (one ExifTool run per distinct set of arguments).
                var kinds: [(args: [String], temps: [String])] = []
                var besideKinds: [(args: [String], originals: [String])] = []
                for j in jobs where nativeAfter[j.temp] == nil {
                    // alpha.90: Photo Mechanic's combined field kept in step where the file has it.
                    let hasPMPrefs = PMPrefs.parse(MetaPlan.values(before[j.t.file]?[PMPrefs.key]).first ?? "") != nil
                    let a = MetaPlan.writeArgs(j.change, for: j.t, pmPrefs: hasPMPrefs)
                    if beside.contains(j.temp) {
                        if let i = besideKinds.index(where: { $0.args == a }) { besideKinds[i].originals.append(j.t.file) } else { besideKinds.append((a, [j.t.file])) }
                    } else if let i = kinds.index(where: { $0.args == a }) { kinds[i].temps.append(j.temp) } else { kinds.append((a, [j.temp])) }
                }
                let tWrite = Date()
                for k in kinds {
                    if let err = tool.write(k.args, files: k.temps) { log("METADATA ExifTool reported: \(err)") }
                }
                for k in besideKinds {
                    if let err = tool.writeBeside(k.args, files: k.originals, prefix: groupPrefix) { log("METADATA ExifTool reported: \(err)") }
                }
                let nWrite = kinds.reduce(0) { $0 + $1.temps.count } + besideKinds.reduce(0) { $0 + $1.originals.count }
                if nWrite > 0 { addTime("ExifTool writes", Date().timeIntervalSince(tWrite), nWrite) }
                // The new versions get the originals' Finder tags, labels, comments, permissions, creation date.
                for j in jobs where beside.contains(j.temp) && Sys.exists(j.temp) {
                    platform.carryAttributes(from: j.t.file, to: j.temp)
                }
                // 4. Read the copies back.
                // 0.18.11: what Find wrote itself was read back already (and by ExifTool too if Settings ask).
                let temps = jobs.filter { Sys.exists($0.temp) && (nativeAfter[$0.temp] == nil || MetaPlan.nativeExifToolDoubleCheck) }.map { $0.temp }
                var after = temps.isEmpty ? [:] : timed("ExifTool read-back", temps.count) { tool.read(readTags, files: temps) }
                for (k, v) in nativeAfter where after[k] == nil && !MetaPlan.nativeExifToolDoubleCheck { after[k] = v }
                let picTemps = jobs.filter { if case .embedded = $0.t.kind { return true }; return $0.t.kind == .embeddedRaw }
                    .filter { needsPrint($0.t.file) && !NativePictureCheck.handles($0.t.file) }.map { $0.temp }.filter { Sys.exists($0) }
                let hashAfter = picTemps.isEmpty ? [:] : timed("picture fingerprints after", picTemps.count) { tool.imageHashes(picTemps) }
                let tSwap = Date()
                defer { addTime("check + swap in", Date().timeIntervalSince(tSwap), jobs.count) }
                // 5. Verified copies take the originals' place.
                for j in jobs {
                    let name = Paths.lastComponent(j.t.image)
                    let isRaw = j.t.kind == .embeddedRaw
                    func fail(_ why: String) {
                        report.failed.append((j.t.image, .verifyFailed(j.t.file, why)))
                        discardPartial(j.temp)
                        noteEnd(j.note)
                        if isRaw { rawFailed[j.t.image] = true }
                    }
                    guard Sys.exists(j.temp), let rec = after[j.temp] else {
                        fail(isRaw ? "ExifTool could not write this RAW type" : "ExifTool did not write the metadata")
                        continue
                    }
                    if let problem = MetaPlan.verify(j.change, readBack: rec, target: j.t) {
                        fail(isRaw ? "this RAW type did not keep the values (\(problem))" : "after writing, \(problem)")
                        continue
                    }
                    if case .embedded = j.t.kind, needsPrint(j.t.file) {
                        var same: Bool
                        if JPEGImageCheck.isJPEG(j.t.file), let native = timed("JPEG picture check", 1, { JPEGImageCheck.samePicture(j.t.file, j.temp) }) {
                            same = native     // the original is still untouched, so it can be compared now
                        } else if PDFUpdateCheck.isPDF(j.t.file) {
                            // alpha.132: the original must be an unchanged prefix of the written PDF (incremental update).
                            guard let diff = timed("PDF update check", 1, { PDFUpdateCheck.difference(j.t.file, j.temp) }) else {
                                fail("it could not be read as a PDF, so it could not be checked (nothing was written)")
                                continue
                            }
                            if !diff.isEmpty {
                                fail("the PDF would have changed (\(diff))")
                                continue
                            }
                            same = true
                        } else if PSDImageCheck.isPSD(j.t.file) {
                            // alpha.60: PSDs are only ever checked natively (ExifTool can't fingerprint them).
                            guard let diff = timed("PSD picture check", 1, { PSDImageCheck.difference(j.t.file, j.temp) }) else {
                                fail("its PSD structure could not be read, so its picture could not be checked (nothing was written)")
                                continue
                            }
                            if !diff.isEmpty {
                                fail("the picture data would have changed (PSD: \(diff))")
                                continue
                            }
                            same = true
                        } else if let h0 = hashBefore[j.t.file], let h1 = hashAfter[j.temp] {
                            same = h0 == h1
                        } else {
                            // A JPEG the native check can't read: ExifTool's hash of both, now.
                            let h = tool.imageHashes([j.t.file, j.temp])
                            same = h[j.t.file] != nil && h[j.t.file] == h[j.temp]
                        }
                        if !same {
                            fail("the picture data would have changed")
                            continue
                        }
                    }
                    if isRaw && needsPrint(j.t.file) {
                        if let h0 = hashBefore[j.t.file] {
                            guard let h1 = hashAfter[j.temp], h0 == h1 else {
                                fail("the picture data would have changed")
                                continue
                            }
                        } else {
                            report.notes.append("\(name): ExifTool can't fingerprint this RAW type's picture data, so only the metadata could be checked.")
                        }
                    }
                    if j.t.kind != .sidecarNew && changedSince(j.t.file, identity[j.t.file]) {
                        // Review #5: someone else saved it while its new version was made: theirs stays.
                        report.failed.append((j.t.image, FileOperations.changedMeanwhile(j.t.file)))
                        discardPartial(j.temp)
                        noteEnd(j.note)
                        if isRaw { rawFailed[j.t.image] = true }
                        continue
                    }
                    if j.t.kind == .sidecarNew {
                        do {
                            try platform.exclusiveRename(j.temp, j.t.file)
                        } catch {
                            report.failed.append((j.t.image, .targetExists(j.t.file)))
                            discardPartial(j.temp)
                            noteEnd(j.note)
                            continue
                        }
                    } else if !isRaw && (try? platform.replaceWithVerified(j.temp, j.t.file)) != nil {
                        // 0.18.14: one rename (on a share: one request instead of four); the old version was to be removed anyway.
                    } else {
                        let dir = Paths.parent(j.t.file)
                        let old = Paths.join(dir, ".find-rename-\(UUID().uuidString.prefix(8))-0")
                        // If Find stops between the two renames, the next start puts the original back.
                        let note2 = noteBegin(["RENAME \(old)\t\(j.t.file)\t\(j.t.file)"])
                        do {
                            try platform.exclusiveRename(j.t.file, old)
                        } catch {
                            report.failed.append((j.t.image, .system("Rename", EIO, j.t.file)))
                            discardPartial(j.temp)
                            noteEnd(note2)
                            noteEnd(j.note)
                            if isRaw { rawFailed[j.t.image] = true }
                            continue
                        }
                        do {
                            try platform.exclusiveRename(j.temp, j.t.file)
                        } catch {
                            if (try? platform.exclusiveRename(old, j.t.file)) != nil {
                                noteEnd(note2)
                            } else {
                                report.notes.append("\(name): the original is safe under the hidden name \(old); PhotoLab puts it back at its next start.")
                            }
                            report.failed.append((j.t.image, .system("Rename", EIO, j.t.file)))
                            discardPartial(j.temp)
                            noteEnd(j.note)
                            if isRaw { rawFailed[j.t.image] = true }
                            continue
                        }
                        // PhotoLab S4 (decided 2026-11-27): no "(before metadata edit)" copy, for RAWs either - the
                        // new version was read back and checked, so the previous one is removed as for a JPEG.
                        do {
                            try platform.removeReplacedOriginal(old)
                        } catch {
                            report.notes.append("\(name): the previous version could not be removed and is kept hidden as \(Paths.lastComponent(old)).")
                        }
                        noteEnd(note2)
                    }
                    noteEnd(j.note)
                    log("METADATA \(j.change.describe): \(j.t.file)")
                    report.done.append((j.t.image, j.t.file))
                    if let tp = transfer {
                        var e: Int32 = 0
                        tp.countDone(name: Paths.lastComponent(j.t.file), bytes: Sys.lstatInfo(j.t.file, &e)?.size ?? 0)
                    }
                    if j.t.kind == .sidecarNew && fallbackImages.contains(j.t.image) {
                        report.notes.append("\(name): its own file could not be written, so the values went into a new sidecar, \"\(Paths.lastComponent(j.t.file))\".")
                    }
                    if claimUndo(j.t.image) {
                        var u = undoFor[j.t.image] ?? MetaPlan.undoChange(for: j.change, before: before[j.t.file] ?? [:])
                        if j.change.orientation != nil, let ob = orientationBefore[j.t.image] { u.orientation = ob }
                        undoItems.append((j.t.image, u))
                    }
                    tick()
                }
            return (report, undoItems, rawFailed)
        }
        withoutActuallyEscaping(isCancelled) { cancelled in
            func runAll(_ list: [(t: MetaTarget, change: MetaChange)]) {
                // alpha.126 (user): big pictures (100 MB+) in a lane of their own, so the rest never waits behind
                // them (MetaLanes; Settings > Photography). Off: groups of 6 in order, as before.
                let lanes = MetaLanes(sizes: list.map { sizeOf[$0.t.file] ?? -1 }, sidecar: list.map { $0.t.isSidecar },
                                      lanes: FileOperations.metadataLanes)
                if !lanes.big.isEmpty {
                    log("METADATA lanes: \(lanes.big.count) big file(s) one at a time in their own lane, \(lanes.small.count) group(s) of the others")
                }
                var nextSmall = 0, nextBig = 0
                DispatchQueue.concurrentPerform(iterations: lanes.workers(usual: FileOperations.metadataWorkers)) { worker in
                    while true {
                        shared.lock()
                        if report.cancelled { shared.unlock(); return }
                        guard let job = lanes.next(worker: worker, nextSmall: &nextSmall, nextBig: &nextBig) else { shared.unlock(); return }
                        shared.unlock()
                        if cancelled() {
                            shared.lock()
                            if !report.cancelled {
                                report.cancelled = true
                                transfer?.note("Stopped: the pictures already written keep their new values (each one is complete)")
                            }
                            shared.unlock()
                            return
                        }
                        working?(worker, job.map { Paths.lastComponent(list[$0].t.file) })
                        let r = runGroup(job.map { list[$0] })
                        working?(worker, [])
                        shared.lock()
                        report.done += r.report.done; report.unchanged += r.report.unchanged; report.skipped += r.report.skipped
                        report.failed += r.report.failed; report.notes += r.report.notes
                        undoItems += r.undo
                        for (k, v) in r.rawFailed where v { rawFailed[k] = true }
                        shared.unlock()
                    }
                }
            }
            runAll(work)
            // RAWs whose own file couldn't be written and that have no sidecar: a new sidecar instead (once).
            // 1.0.0-alpha.6: never for a DNG (no sidecars): its failure is reported, nothing else is made.
            if !report.cancelled {
                var more: [(t: MetaTarget, change: MetaChange)] = []
                for (img, failed) in rawFailed where failed && !Sidecars.isDNG(img) && Sidecars.find(for: img) == nil {
                    if let c = changeFor[img] {
                        more.append((MetaPlan.newSidecar(for: img), c))
                        fallbackImages.insert(img)
                    }
                }
                if !more.isEmpty { runAll(more) }
            }
        }
        if !undoItems.isEmpty { report.undo = .metadata(undoItems) }
        if nativeReads + exifToolReads > 0 {
            log("METADATA old values read: \(nativeReads) by PhotoLab itself, \(exifToolReads) by ExifTool")
        }
        // 0.18.13: one line, short enough to retype: total, then each step's seconds and file count.
        let steps = ["RAW pre-read", "old values", "in place: plan", "in place: write", "in place: check", "picture fingerprints before",
                     "sidecars by PhotoLab", "ExifTool writes", "ExifTool read-back", "picture fingerprints after", "JPEG picture check", "check + swap in"]
        let parts = steps.filter { tm[$0] != nil }.map { "\($0) " + String(format: "%.1fs/%d", tm[$0] ?? 0, tmCount[$0] ?? 0) }
        // 0.18.15: with the settings that decide the speed, so a line says what it measured.
        let flushName = ["thorough flush", "normal flush", "no flush"][MetaPlan.flush.rawValue]
        let setup = "[\(flushName), in place \(MetaPlan.inPlace ? "on" : "off"), check \(MetaPlan.inPlaceExifToolCheck ? "ExifTool" : "fast"), mode \(MetaPlan.writeMode)]"
        // alpha.97b: and who read the old values (and why ExifTool had to), so one line says it all
        let who = " | old values: \(nativeReads) by PhotoLab, \(exifToolReads) by ExifTool"
            + (exifWhy.isEmpty ? "" : " (" + exifWhy.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + ")")
        log(String(format: "METADATA TIMING %.1fs for %d files ", Date().timeIntervalSince(tStart), total) + setup + ": " + parts.joined(separator: ", ") + who)
        return report
    }

    /// 0.18.13: current values of several files for the editor: Find's own reader where it can, ExifTool
    /// for the rest (keyed by path; a file neither could read is missing).
    func readMetadataValues(_ files: [String]) -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        var rest: [String] = []
        for f in files {
            if MetaPlan.nativeRead, NativeMeta.canRead(f), Sys.exists(f), let r = NativeMeta.read(f) { out[f] = r } else { rest.append(f) }
        }
        if !rest.isEmpty, let tool = metadataTool {
            let tags = MetaPlan.readTags(for: MetaTarget(image: "", file: "", kind: .embedded(iptc: true)))
            for (k, v) in tool.read(tags, files: rest) { out[k] = v }
        }
        return out
    }

    /// 0.18.11: a sidecar's new version written by Find itself (no ExifTool): the old text with only our
    /// fields changed (XMPEditor), written under the hidden temporary name (O_EXCL: never over anything),
    /// flushed, then read back byte for byte and value for value. It takes the old one's place in step 5
    /// like ExifTool's would. nil = not done, nothing left behind (ExifTool writes it instead).
    private func writeSidecarNatively(_ t: MetaTarget, _ c: MetaChange, current: [String: Any], temp: String) -> [String: Any]? {
        var old: String? = nil
        if t.kind == .sidecarExisting {
            guard let d = FileManager.default.contents(atPath: t.file), let s = String(data: d, encoding: .utf8) else { return nil }
            if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { old = s }
        }
        guard let data = XMPEditor.edit(old, InPlaceValues(c, current: current).xmpChanges()) else { return nil }
        let t0 = Date()
        if let err = writeExclusive(temp, data) {
            if err != EEXIST { discardPartial(temp) }
            log("METADATA PhotoLab could not write the sidecar itself (\(Sys.errorText(err)), code \(err)), ExifTool instead: \(t.file)")
            return nil
        }
        if t.kind == .sidecarExisting { platform.carryAttributes(from: t.file, to: temp) }
        // Read back once (0.18.14: the values come from the same bytes - on a share one read instead of two).
        guard let back = FileManager.default.contents(atPath: temp), back == data,
            let text = String(data: back, encoding: .utf8), let rec = XMPEditor.read(text),
            MetaPlan.verify(c, readBack: rec, target: t) == nil else {
            discardPartial(temp)
            log("METADATA the sidecar PhotoLab wrote itself did not read back as asked, ExifTool instead: \(t.file)")
            return nil
        }
        IOLog.onFile("METADATA sidecar written by PhotoLab", path: t.file, read: Int64(back.count), written: Int64(data.count),
                     seconds: Date().timeIntervalSince(t0))
        return rec
    }

    /// Write `data` as a new file at `path` (which must not exist), then flush it to the disk (the full
    /// flush if Settings ask). nil = done; else the error number (EEXIST: something was already there).
    private func writeExclusive(_ path: String, _ data: Data) -> Int32? {
        if !FileFence.shared.allows(path) { return EACCES }      // alpha.168: the tutorial's fence
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        if fd < 0 { return errno }
        var written = 0
        var writeError: Int32 = 0
        data.withUnsafeBytes { (raw: UnsafePointer<UInt8>) -> Void in
            while written < data.count {
                let n = write(fd, raw.advanced(by: written), data.count - written)
                if n <= 0 { writeError = errno; break }
                written += n
            }
        }
        var synced = MetaPlan.flush == .none        // 0.18.14: no flush asked for
        #if os(macOS)
        if !synced && MetaPlan.flush == .full && fcntl(fd, F_FULLFSYNC) == 0 { synced = true }
        #endif
        if !synced { synced = fsync(fd) == 0 }
        close(fd)
        if written != data.count { return writeError == 0 ? EIO : writeError }
        if !synced { return EIO }
        return nil
    }

    /// 0.18.8: put a file changed in place back as it was (its saved bytes, its old length).
    /// Review #2: true only when it is back as it was; false = the caller keeps its PATCH note (the next
    /// start tries again) and does not go on with that file.
    @discardableResult
    private func restoreInPlace(_ path: String, _ plan: InPlacePlan) -> Bool {
        do {
            if !plan.saved.isEmpty { try platform.patchFile(path, writes: plan.saved) }
            var e: Int32 = 0
            guard let st = Sys.lstatInfo(path, &e) else { throw FileOpError.notFound(path) }
            if st.size > plan.originalLength { try platform.truncateFile(path, to: plan.originalLength) }
            return true
        } catch {
            log("METADATA IN PLACE E-INPLACE-1 could not put back \(path): \(error) - the note stays for the next start")
            return false
        }
    }

    /// Review #5 (alpha.123): the same file as before - same volume, file number, size and date.
    static func sameFile(_ a: StatInfo, _ b: StatInfo) -> Bool {
        return a.device == b.device && a.inode == b.inode && a.size == b.size && a.modified == b.modified
    }

    /// Review #5: true when `path` is no longer the file `was` describes (saved by someone else, replaced,
    /// gone). Nil `was` (not known): false.
    private func changedSince(_ path: String, _ was: StatInfo?) -> Bool {
        guard let was = was else { return false }
        var e: Int32 = 0
        guard let now = Sys.statInfo(path, &e) else { return true }
        return !FileOperations.sameFile(was, now)
    }

    /// Review #5: what a file someone else saved while its metadata was being written reports.
    static func changedMeanwhile(_ file: String) -> FileOpError {
        return .refused("\(Paths.lastComponent(file)) was changed by someone else while its metadata was being written, so their version was kept and nothing was written. Try again.")
    }

    /// Review #4: a batch rename that failed and could not put every item back.
    static let renameNotPutBack = "The rename stopped, and some items could not be given their names back yet. They are safe under hidden names; PhotoLab gives them their names back the next time it starts."

    /// Review #2: what a file whose in-place change could not be undone reports (its note stays).
    private static func notPutBack(_ file: String) -> FileOpError {
        return .refused("\(Paths.lastComponent(file)): its metadata could not be changed in place, and its old bytes could not be put back yet. Nothing else was written to it; PhotoLab puts them back at its next start.")
    }

    /// Review #3: the PATCH note line - the file, its old length and the bytes to put back, then (new) its
    /// length after the change and what the same places hold after it, so a recovery puts the old bytes
    /// back only over this change, never over a file someone changed since.
    private func patchNote(_ path: String, _ plan: InPlacePlan) -> [String] {
        func enc(_ l: [(offset: Int64, data: Data)]) -> String { return l.map { "\($0.offset):" + Hex.lower($0.data) }.joined(separator: ",") }
        let after = plan.afterBytes()
        var post: [(offset: Int64, data: Data)] = []
        for (i, s) in plan.saved.enumerated() { post.append((s.offset, after[i])) }
        return ["PATCH " + path + "\t\(plan.originalLength)\t" + enc(plan.saved) + "\t\(plan.newLength)\t" + enc(post)]
    }

    /// Review #3: `count` bytes at `offset` (nil if the file is shorter or can't be read).
    static func readRange(_ path: String, _ offset: Int64, _ count: Int) -> Data? {
        if count <= 0 { return Data() }
        let fd = open(path, O_RDONLY)
        if fd < 0 { return nil }
        defer { close(fd) }
        var buf = [UInt8](repeating: 0, count: count)
        var have = 0
        while have < count {
            let n = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + have, count - have, off_t(offset) + off_t(have)) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            have += n
        }
        return have == count ? Data(buf) : nil
    }

    /// Review #3: every byte of each region is either the old byte or the one this change wrote (a write
    /// that stopped halfway included) - so the file still holds this change and nobody else's.
    static func holdsOnlyThisChange(_ path: String, saved: [(offset: Int64, data: Data)], after: [(offset: Int64, data: Data)]) -> Bool {
        guard saved.count == after.count else { return false }
        for (i, s) in saved.enumerated() {
            let old = [UInt8](s.data), new = [UInt8](after[i].data)
            guard after[i].offset == s.offset, old.count == new.count, let cur = readRange(path, s.offset, old.count).map({ [UInt8]($0) }) else { return false }
            for k in 0..<old.count where cur[k] != old[k] && cur[k] != new[k] { return false }
        }
        return true
    }

    // MARK: - Recovery after an interrupted operation (called once at launch, before anything else runs)

    /// Finish what an interrupted operation left in user folders, from the operation notes:
    /// - an item still under a batch-rename temporary name (".find-rename-...") gets its original name
    ///   back (or its intended new name, or "name 2" if both are taken) - nothing is hidden or lost;
    /// - a partial copy / save (".find-partial-...") goes to the Trash (never deleted).
    /// Only items whose names have Find's temporary prefix, in the folder the note names, are touched.
    /// Notes of another Find that is still running are left alone. Returns one line per action.
    func recoverInterrupted(_ journal: OperationJournal) -> [String] {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        var out: [String] = []
        for lo in journal.leftovers() {
            if journal.belongsToRunningProcess(lo.token) {
                out.append("RECOVERY skipped note \(lo.token): another PhotoLab is running")
                continue
            }
            var keep = false
            // 0.18.8: a picture whose metadata was being changed in place: its old bytes and length back.
            for p in lo.patches {
                var e: Int32 = 0
                guard p.path.hasPrefix("/"), let st = Sys.lstatInfo(p.path, &e), st.isRegular, st.size >= p.length else {
                    out.append("RECOVERY E-RECOVER-3 in-place change not put back (file missing or changed since): \(p.path)")
                    continue
                }
                // Review #3: a note that says what the change wrote: the old bytes go back only if the file still
                // holds that change (or part of it) and nothing else - another Mac may have saved it since.
                if let after = p.after {
                    guard st.size <= max(p.length, p.newLength),
                        FileOperations.holdsOnlyThisChange(p.path, saved: p.saved, after: after) else {
                        out.append("RECOVERY E-RECOVER-5 in-place change not put back: the file was changed since (another Mac or app?), so it is left as it is: \(p.path)")
                        continue
                    }
                }
                do {
                    if !p.saved.isEmpty { try platform.patchFile(p.path, writes: p.saved) }
                    if st.size > p.length { try platform.truncateFile(p.path, to: p.length) }
                    out.append("RECOVERY metadata change put back as it was: \(p.path)")
                    log("RECOVERY PATCH \(p.path)")
                } catch {
                    keep = true
                    out.append("RECOVERY E-RECOVER-4 could not put back (tried again next start): \(p.path)")
                }
            }
            for r in lo.renames {
                let temp = r.temp, dir = Paths.parent(r.temp)
                guard Paths.lastComponent(temp).hasPrefix(".find-rename-"), Paths.parent(r.original) == dir,
                    FileOperations.nameProblem(Paths.lastComponent(r.original)) == nil else {
                    out.append("RECOVERY E-RECOVER-1 ignored a note line that does not look like PhotoLab's: \(temp)")
                    continue
                }
                var e: Int32 = 0
                if Sys.lstatInfo(temp, &e) == nil { continue }   // that item was already finished or put back
                var targets = [r.original]
                if let f = r.final, Paths.parent(f) == dir, FileOperations.nameProblem(Paths.lastComponent(f)) == nil { targets.append(f) }
                var done = false
                for t in targets where !Sys.exists(t) {
                    if (try? platform.exclusiveRename(temp, t)) != nil {
                        out.append("RECOVERY renamed back: \(temp) -> \(t)")
                        log("RECOVERY RENAME \(temp) -> \(t)")
                        done = true
                        break
                    }
                }
                if !done {
                    let t = Paths.join(dir, FileOperations.uniqueName(for: Paths.lastComponent(r.original), in: dir))
                    if (try? platform.exclusiveRename(temp, t)) != nil {
                        out.append("RECOVERY renamed back under a free name: \(temp) -> \(t)")
                        log("RECOVERY RENAME \(temp) -> \(t)")
                    } else {
                        keep = true
                        out.append("RECOVERY E-RECOVER-2 could not rename back (tried again next start): \(temp)")
                    }
                }
            }
            for p in lo.partials {
                guard Paths.lastComponent(p).hasPrefix(".find-partial-") else {
                    out.append("RECOVERY E-RECOVER-1 ignored a note line that does not look like PhotoLab's: \(p)")
                    continue
                }
                var e: Int32 = 0
                if Sys.lstatInfo(p, &e) == nil { continue }
                do {
                    let t = try toTrash(p)
                    out.append("RECOVERY unfinished copy moved to the Trash: \(p)" + (t.isEmpty ? "" : " -> \(t)"))
                    log("RECOVERY PARTIAL to Trash \(p)")
                } catch {
                    if !hasTrash(p) {
                        // Review #20: a volume without a Trash (most shares): the unfinished copy (hidden, PhotoLab's
                        // own temporary name) stays where it is - said once, not tried again at every start.
                        out.append("RECOVERY W-RECOVER-6 an unfinished copy stays hidden where it is (that volume has no Trash): \(p)")
                        log("RECOVERY PARTIAL left (no Trash) \(p)")
                        continue
                    }
                    keep = true
                    out.append("RECOVERY E-RECOVER-3 could not move an unfinished copy to the Trash (tried again next start): \(p)")
                }
            }
            if !keep { journal.end(lo.token) }
        }
        return out
    }

    /// Self-check only: move an item this instance put in the Trash back into a scratch folder.
    func reclaimFromTrash(_ trashed: String, into dir: String) -> Bool {
        guard trashHistory.contains(trashed) else { return false }
        let back = Paths.join(dir, "returned-\(UUID().uuidString)")
        return (try? platform.exclusiveRename(trashed, back)) != nil
    }

    // MARK: - Raw primitives (only used from this file)

    /// mkdir: fails with EEXIST if the name is taken; never replaces anything.
    static func makeDirectory(_ path: String, _ err: inout Int32) -> Bool {
        if !FileFence.shared.allows(path) { err = EACCES; return false }    // alpha.168: the tutorial's fence
        if mkdir(path, 0o755) != 0 {
            err = errno
            return false
        }
        return true
    }

    /// Plain rename(2). Only used for case-only renames, after confirming source and target are the same file.
    static func plainRename(_ src: String, _ dst: String, _ err: inout Int32) -> Bool {
        if !FileFence.shared.allows(src) || !FileFence.shared.allows(dst) { err = EACCES; return false }
        #if os(Linux)
        let rc = Glibc.rename(src, dst)
        #else
        let rc = Darwin.rename(src, dst)
        #endif
        if rc != 0 {
            err = errno
            return false
        }
        return true
    }

    // MARK: - Undo

    /// Reverse a change. Returns the record that would redo it.
    func undo(_ record: UndoRecord) throws -> UndoRecord? {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        switch record {
        case .renamedMany(let pairs):
            if pairs.isEmpty { return nil }
            let back = pairs.map { (path: $0.to, newName: Paths.lastComponent($0.from)) }
            let (done, _) = try renameNested(back)
            return .renamedMany(done)

        case .renamed(let from, let to):
            if from == to { return nil }
            guard Sys.exists(to) else { throw FileOpError.notFound(to) }
            let (back, _) = try rename(to, to: Paths.lastComponent(from))
            // Redo = rename `back` to the name it had after the original change.
            return .renamed(from: to, to: back)

        case .createdFolder(let path):
            guard Sys.exists(path) else { throw FileOpError.notFound(path) }
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            if !contents.isEmpty {
                throw FileOpError.refused("\"\(Paths.lastComponent(path))\" is no longer empty, so it was not removed.")
            }
            let r = trash([path])
            if let f = r.failed.first { throw f.error }
            return nil

        case .trashed(let items):
            var restored: [(from: String, to: String)] = []
            var problems: [String] = []
            for it in items {
                if Sys.exists(it.original) {
                    problems.append("\"\(Paths.lastComponent(it.original))\": something with that name is already back in its folder")
                    continue
                }
                do {
                    try platform.exclusiveRename(it.trashed, it.original)
                    restored.append((it.trashed, it.original))
                    log("PUT BACK \(it.trashed) -> \(it.original)")
                } catch {
                    problems.append("\"\(Paths.lastComponent(it.original))\": \(error)")
                }
            }
            if !problems.isEmpty {
                throw FileOpError.refused("Some items could not be put back:\n" + problems.joined(separator: "\n"))
            }
            return .moved(restored)

        case .moved(let pairs):
            var back: [(from: String, to: String)] = []
            var problems: [String] = []
            for p in pairs.reversed() {
                if Sys.exists(p.from) {
                    problems.append("\"\(Paths.lastComponent(p.from))\" already exists in its original folder")
                    continue
                }
                do {
                    try platform.exclusiveRename(p.to, p.from)
                    back.append((p.to, p.from))
                    log("UNDO MOVE \(p.to) -> \(p.from)")
                } catch {
                    problems.append("\"\(Paths.lastComponent(p.to))\": \(error)")
                }
            }
            if !problems.isEmpty {
                throw FileOpError.refused("Some items could not be moved back:\n" + problems.joined(separator: "\n"))
            }
            return .moved(back)

        case .movedAcrossVolumes(let items):
            // Put the original back from the Trash, then send the copy to the Trash.
            var problems: [String] = []
            for it in items {
                if Sys.exists(it.original) {
                    problems.append("\"\(Paths.lastComponent(it.original))\" already exists in its original folder")
                    continue
                }
                do {
                    try platform.exclusiveRename(it.trashedOriginal, it.original)
                    log("UNDO CROSS-MOVE: original restored \(it.original)")
                } catch {
                    problems.append("\"\(Paths.lastComponent(it.original))\" could not be put back from the Trash: \(error)")
                    continue
                }
                let r = trash([it.copy])
                if let f = r.failed.first {
                    problems.append("The copy \"\(it.copy)\" was kept: \(f.error.description)")
                }
            }
            if !problems.isEmpty {
                throw FileOpError.refused("Undo was only partly possible:\n" + problems.joined(separator: "\n"))
            }
            return nil

        case .group(let parts, let label):
            // Last change first. If one part can't be undone, the parts already undone are redone, so
            // nothing is left half way, and the error is passed on.
            var redos: [UndoRecord] = []
            for part in parts.reversed() {
                do {
                    if let r = try undo(part) { redos.append(r) }
                } catch {
                    for r in redos.reversed() { _ = try? undo(r) }
                    throw error
                }
            }
            return redos.isEmpty ? nil : .group(redos, label: label)
        case .metadata(let items):
            // Write the old values back (same safe procedure).
            var redo: [(image: String, change: MetaChange)] = []
            var problems: [String] = []
            let r = writeMetadata(items)
            if case .metadata(let back)? = r.undo { redo += back }
            for f in r.failed { problems.append(f.error.description) }
            if !problems.isEmpty { throw FileOpError.refused("Some metadata could not be put back:\n" + problems.joined(separator: "\n")) }
            return redo.isEmpty ? nil : .metadata(redo)
        case .captureTimes(let items):
            // alpha.97: the old dates and times written back the same checked way; Redo = the ones now.
            let r = writeCaptureValues(items, previous: currentCaptureValues(items))
            if !r.failed.isEmpty {
                throw FileOpError.refused("Some dates and times could not be put back:\n" + r.failed.map { $0.error.description }.joined(separator: "\n"))
            }
            if case .captureTimes(let back)? = r.undo { return .captureTimes(back) }
            return nil
        case .tagsChanged(let items):
            var redo: [(path: String, names: [String])] = []
            var problems: [String] = []
            for it in items {
                let now = platform.tagNames(it.path)
                do {
                    try platform.setTagNames(it.path, it.names)
                    redo.append((it.path, now))
                } catch {
                    problems.append("\(Paths.lastComponent(it.path)): \(error)")
                }
            }
            if !problems.isEmpty { throw FileOpError.refused("Some labels could not be restored:\n" + problems.joined(separator: "\n")) }
            return .tagsChanged(redo)

        case .copied(let paths), .createdItems(let paths, _):
            let r = trash(paths)
            if !r.failed.isEmpty {
                throw FileOpError.refused(r.summaryLines.joined(separator: "\n"))
            }
            return nil
        }
    }
}

// MARK: - alpha.97: Adjust Camera Dates and Times; Delete Metadata (Photo Mechanic's tools)
// alpha.99 (user): they follow every metadata setting, as every metadata write does - the write mode
// (working copy / fingerprint / fingerprint on this Mac's disks / fast), change in place and its check,
// PhotoLab's own sidecar writer (and its ExifTool double check), the flush, and where metadata goes.

/// One file rewritten with its own values (FileOperations.rewriteTags).
struct TagRewrite {
    /// The picture it belongs to (for the report): the file itself, or the RAW whose sidecar it is.
    var image: String
    var file: String
    /// What ExifTool is given (the normal way).
    var args: [String]
    /// Read back (ExifTool, -G1) and given to `check`.
    var readTags: [String]
    /// nil = the file reads as it should; else why not (nothing is changed then).
    var check: ([String: Any]) -> String?
    /// A creation date for the new version (seconds since 1970); nil keeps the original's.
    var created: Double? = nil
    /// alpha.99: the same change as XMP properties: a sidecar is written by PhotoLab itself when Settings
    /// say so ("Speed: PhotoLab's own reader and writer").
    var xmp: [(XMPEditor.Prop, [String])]? = nil
    /// alpha.99: the same change for "change the metadata in place" (Settings); nil = never in place.
    var inPlace: InPlaceDates? = nil
    /// alpha.99: no file there yet - a new sidecar is made (never over anything).
    var isNew = false
}

extension FileOperations {
    /// Files rewritten with their own values, the way Settings > Contact Sheet say metadata is written, as
    /// writeMetadata does:
    ///  - "change in place" on: JPEG and TIFF-type files are changed where their metadata is (journaled,
    ///    then checked - ExifTool reads every value back, or the fast check of the bytes written - and put
    ///    back if anything is not as asked); what can't be done in place goes the normal way;
    ///  - the normal way: a new version beside the original under a hidden name (journaled; "working copy"
    ///    mode: a copy of the original, changed by ExifTool), given the original's Finder tags and dates,
    ///    read back and checked, its picture proven unchanged where the write mode asks for it (PSDs always),
    ///    then put in the original's place; sidecars by PhotoLab itself when Settings say so;
    ///  - a new sidecar is never put over anything.
    /// The original is untouched until its new version checked out; a failure leaves it as it was. One file
    /// is never written twice in a run.
    func rewriteTags(_ jobsIn: [TagRewrite], progress: ((Int, Int) -> Void)? = nil, isCancelled: () -> Bool = { false }) -> BatchReport {
        Activity.shared.begin(.fileOperation)
        defer { Activity.shared.end(.fileOperation) }
        var report = BatchReport()
        guard let tool = metadataTool else {
            report.notes.append("ExifTool is not available, so nothing was written.")
            return report
        }
        var seen = Set<String>()
        var jobs: [TagRewrite] = []
        for j in jobsIn where !j.args.isEmpty {
            var e: Int32 = 0
            var k = Paths.normalize(j.file, home: "/")
            if !j.isNew, let st = Sys.statInfo(j.file, &e) { k = "\(st.device):\(st.inode)" }
            if seen.insert(k).inserted { jobs.append(j) } else { log("TAGS written once, not twice: \(j.file)") }
        }
        let mode = MetaPlan.writeMode
        func needsPrint(_ f: String) -> Bool {
            if PhotoFormats.isSidecar(Paths.lastComponent(f)) { return false }
            if PSDImageCheck.isPSD(f) || PDFUpdateCheck.isPDF(f) { return true }        // alpha.60: a PSD is always checked (alpha.132: a PDF too)
            switch mode {
            case .workingCopy, .fingerprint: return true
            case .fingerprintLocal: return !IOLog.isNetworkPath(f)
            case .fast: return false
            }
        }
        let total = jobs.count
        var finished = 0
        func tick() {
            finished += 1
            progress?(finished, max(total, finished))
        }
        func finish(_ j: TagRewrite, _ stamp: (Int64, Double)?, how: String) {
            log("TAGS \(how) \(j.args.joined(separator: " ")): \(j.file)")
            report.done.append((j.image, j.file))
            if let old = stamp, !PhotoFormats.isSidecar(Paths.lastComponent(j.file)) {
                var e: Int32 = 0
                if let st = Sys.lstatInfo(j.file, &e), st.size != old.0 || st.modified != old.1 {
                    FileOperations.metadataRewritten?(j.file, old, (st.size, st.modified))
                }
            }
            tick()
        }
        var start = 0
        while start < jobs.count {
            if isCancelled() {
                report.cancelled = true
                break
            }
            var group = Array(jobs[start..<min(jobs.count, start + 8)])
            start += 8

            // 1. In place (Settings), where the file can take it all.
            if MetaPlan.inPlace {
                var patched: [(j: TagRewrite, plan: InPlacePlan, note: String?, stamp: (Int64, Double))] = []
                var notRestored = Set<String>()
                for j in group {
                    // A creation date belongs to a new version: those files go the normal way.
                    guard !j.isNew, j.created == nil, let d = j.inPlace, InPlaceMeta.canTry(j.file) else { continue }
                    var e: Int32 = 0
                    guard let info = Sys.statInfo(j.file, &e), let plan = InPlaceMeta.planDates(path: j.file, d) else { continue }
                    let note = noteBegin(patchNote(j.file, plan))
                    do {
                        try platform.patchFile(j.file, writes: plan.blocks)
                        if !plan.pointers.isEmpty { try platform.patchFile(j.file, writes: plan.pointers) }
                        patched.append((j, plan, note, (info.size, info.modified)))
                        IOLog.onFile("TAGS in place", path: j.file, read: 0,
                                     written: Int64(plan.blocks.reduce(0) { $0 + $1.data.count } + plan.pointers.reduce(0) { $0 + $1.data.count }), seconds: 0)
                    } catch {
                        if restoreInPlace(j.file, plan) {
                            noteEnd(note)
                            log("TAGS IN PLACE refused (\(error)), the normal way instead: \(j.file)")
                        } else {
                            // Review #2: the note stays (the next start puts the old bytes back); nothing more here.
                            notRestored.insert(j.file)
                            report.failed.append((j.image, FileOperations.notPutBack(j.file)))
                            tick()
                        }
                    }
                }
                if !patched.isEmpty {
                    var tags: [String] = []
                    for p in patched { for t in p.j.readTags where !tags.contains(t) { tags.append(t) } }
                    let back: [String: [String: Any]] = MetaPlan.inPlaceExifToolCheck ? tool.read(tags, files: patched.map { $0.j.file }) : [:]
                    var inPlaceDone = Set<String>()
                    for p in patched {
                        var problem: String? = nil
                        if MetaPlan.inPlaceExifToolCheck {
                            if let rec = back[p.j.file] { problem = p.j.check(rec) } else { problem = "unreadable" }
                        } else if !InPlaceMeta.readsBack(p.j.file, p.plan) {
                            problem = "bytes / structure"
                        }
                        if let why = problem {
                            guard restoreInPlace(p.j.file, p.plan) else {
                                // Review #2: the note stays (the next start puts the old bytes back).
                                notRestored.insert(p.j.file)
                                report.failed.append((p.j.image, FileOperations.notPutBack(p.j.file)))
                                tick()
                                continue
                            }
                            noteEnd(p.note)
                            log("TAGS IN PLACE did not check out (\(why)), put back; the normal way instead: \(p.j.file)")
                            continue
                        }
                        noteEnd(p.note)
                        inPlaceDone.insert(p.j.file)
                        finish(p.j, p.stamp, how: "IN PLACE (\(p.plan.summary))")
                    }
                    group = group.filter { !inPlaceDone.contains($0.file) }
                }
                if !notRestored.isEmpty { group = group.filter { !notRestored.contains($0.file) } }
            }
            if group.isEmpty { continue }

            // 2. The normal way: new versions (or working copies; new sidecars), PhotoLab's own sidecars.
            let printed = group.filter { !$0.isNew && needsPrint($0.file) && !NativePictureCheck.handles($0.file) }.map { $0.file }
            let hashBefore = printed.isEmpty ? [:] : tool.imageHashes(printed)
            let prefix = ".find-partial-\(UUID().uuidString.prefix(12))-"
            var ready: [(j: TagRewrite, temp: String, note: String?, stamp: (Int64, Double)?, native: Bool)] = []
            var identity: [String: StatInfo] = [:]       // Review #5: each file as it was before its new version
            for j in group {
                let name = Paths.lastComponent(j.file)
                let dir = Paths.parent(j.file)
                let temp = Paths.join(dir, prefix + name)
                if Sys.exists(temp) {
                    report.failed.append((j.image, .targetExists(temp)))
                    tick()
                    continue
                }
                let ownSidecar = MetaPlan.nativeSidecar && PhotoFormats.isSidecar(name) ? j.xmp : nil
                if j.isNew {
                    if Sys.exists(j.file) {
                        report.failed.append((j.image, .targetExists(j.file)))
                        tick()
                        continue
                    }
                    let note = noteBegin(["PARTIAL " + temp])
                    var native = false
                    if let x = ownSidecar, let data = XMPEditor.edit(nil, x) {
                        if let err = writeExclusive(temp, data) { if err != EEXIST { discardPartial(temp) } } else { native = true }
                    }
                    ready.append((j, temp, note, nil, native))
                    continue
                }
                var e: Int32 = 0
                guard let info = Sys.statInfo(j.file, &e) else {
                    report.failed.append((j.image, .notFound(j.file)))
                    tick()
                    continue
                }
                if needsPrint(j.file) && !NativePictureCheck.handles(j.file) && !PhotoFormats.isRaw(j.file) && hashBefore[j.file] == nil {
                    report.failed.append((j.image, .refused("\(name): its picture data could not be fingerprinted, so a change could not be verified. Nothing was written.")))
                    tick()
                    continue
                }
                if let free = platform.freeBytes(dir), info.size + FileOperations.spaceMargin > free {
                    report.failed.append((j.image, .refused("Not enough free space next to \"\(name)\" for its new version. Nothing was written.")))
                    tick()
                    continue
                }
                let note = noteBegin(["PARTIAL " + temp])
                let stamp = (info.size, info.modified)
                identity[j.file] = info
                if let x = ownSidecar, let d = FileManager.default.contents(atPath: j.file), let text = String(data: d, encoding: .utf8),
                   let data = XMPEditor.edit(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text, x) {
                    if let err = writeExclusive(temp, data) {
                        if err != EEXIST { discardPartial(temp) }
                        log("TAGS PhotoLab could not write the sidecar itself (\(Sys.errorText(err))), ExifTool instead: \(j.file)")
                    } else {
                        platform.carryAttributes(from: j.file, to: temp)
                        ready.append((j, temp, note, stamp, true))
                        continue
                    }
                }
                if mode == .workingCopy {
                    do {
                        try platform.copyItem(j.file, temp)
                    } catch {
                        report.failed.append((j.image, (error as? FileOpError) ?? .system("Copy", EIO, j.file)))
                        discardPartial(temp)
                        noteEnd(note)
                        tick()
                        continue
                    }
                    if Sys.statInfo(temp, &e)?.size != info.size {
                        report.failed.append((j.image, .verifyFailed(j.file, "the working copy is not the same size")))
                        discardPartial(temp)
                        noteEnd(note)
                        tick()
                        continue
                    }
                }
                ready.append((j, temp, note, stamp, false))
            }
            // ExifTool: one run per distinct set of arguments - beside the originals, or on the working
            // copies and new sidecars.
            var beside: [(args: [String], files: [String])] = []
            var onTemps: [(args: [String], files: [String])] = []
            for r in ready where !r.native {
                if r.j.isNew || mode == .workingCopy {
                    if let i = onTemps.index(where: { $0.args == r.j.args }) { onTemps[i].files.append(r.temp) } else { onTemps.append((r.j.args, [r.temp])) }
                } else {
                    if let i = beside.index(where: { $0.args == r.j.args }) { beside[i].files.append(r.j.file) } else { beside.append((r.j.args, [r.j.file])) }
                }
            }
            for k in beside {
                if let err = tool.writeBeside(k.args, files: k.files, prefix: prefix) { log("TAGS ExifTool reported: \(err)") }
            }
            for k in onTemps {
                if let err = tool.write(k.args, files: k.files) { log("TAGS ExifTool reported: \(err)") }
            }
            for r in ready where Sys.exists(r.temp) {
                if !r.native && !r.j.isNew && mode != .workingCopy { platform.carryAttributes(from: r.j.file, to: r.temp) }
                if let c = r.j.created {
                    do { try platform.setCreationDate(r.temp, Date(timeIntervalSince1970: c)) } catch {
                        report.notes.append("\(Paths.lastComponent(r.j.file)): its creation date could not be set (\(error)).")
                    }
                }
            }
            // Read back: ExifTool (and PhotoLab's own sidecars too when Settings ask for the double check).
            let byExifTool = ready.filter { Sys.exists($0.temp) && (!$0.native || MetaPlan.nativeExifToolDoubleCheck) }
            var tags: [String] = []
            for r in byExifTool { for t in r.j.readTags where !tags.contains(t) { tags.append(t) } }
            let after = byExifTool.isEmpty ? [:] : tool.read(tags, files: byExifTool.map { $0.temp })
            let printedTemps = ready.filter { hashBefore[$0.j.file] != nil && Sys.exists($0.temp) }.map { $0.temp }
            let hashAfter = printedTemps.isEmpty ? [:] : tool.imageHashes(printedTemps)
            for r in ready {
                let j = r.j
                let name = Paths.lastComponent(j.file)
                let isRaw = PhotoFormats.isRaw(j.file)
                func fail(_ why: String) {
                    report.failed.append((j.image, .verifyFailed(j.file, why)))
                    discardPartial(r.temp)
                    noteEnd(r.note)
                    tick()
                }
                guard Sys.exists(r.temp) else {
                    fail(isRaw ? "ExifTool could not write this RAW type" : "ExifTool did not write it")
                    continue
                }
                if r.native {
                    // PhotoLab wrote it: read back once, every new value in it.
                    guard let back = FileManager.default.contents(atPath: r.temp), let text = String(data: back, encoding: .utf8),
                          (j.xmp ?? []).allSatisfyCompat({ p in p.1.allSatisfyCompat({ text.contains(MiniXML.escape($0)) }) }) else {
                        fail("the sidecar PhotoLab wrote did not read back as asked")
                        continue
                    }
                }
                if !r.native || MetaPlan.nativeExifToolDoubleCheck {
                    guard let rec = after[r.temp] else {
                        fail(isRaw ? "ExifTool could not write this RAW type" : "ExifTool did not write it")
                        continue
                    }
                    if let problem = j.check(rec) {
                        fail("after writing, \(problem)")
                        continue
                    }
                }
                if !j.isNew && needsPrint(j.file) {
                    if PDFUpdateCheck.isPDF(j.file) {
                        guard let diff = PDFUpdateCheck.difference(j.file, r.temp) else {
                            fail("it could not be read as a PDF, so it could not be checked (nothing was written)")
                            continue
                        }
                        if !diff.isEmpty {
                            fail("the PDF would have changed (\(diff))")
                            continue
                        }
                    } else if PSDImageCheck.isPSD(j.file) {
                        guard let diff = PSDImageCheck.difference(j.file, r.temp) else {
                            fail("its PSD structure could not be read, so its picture could not be checked (nothing was written)")
                            continue
                        }
                        if !diff.isEmpty {
                            fail("the picture data would have changed (PSD: \(diff))")
                            continue
                        }
                    } else if JPEGImageCheck.isJPEG(j.file) {
                        var same = JPEGImageCheck.samePicture(j.file, r.temp)
                        if same == nil {
                            let h = tool.imageHashes([j.file, r.temp])
                            same = h[j.file] != nil && h[j.file] == h[r.temp]
                        }
                        if same != true {
                            fail("the picture data would have changed")
                            continue
                        }
                    } else if let h0 = hashBefore[j.file] {
                        if hashAfter[r.temp] != h0 {
                            fail("the picture data would have changed")
                            continue
                        }
                    } else if isRaw {
                        report.notes.append("\(name): ExifTool can't fingerprint this RAW type's picture data, so only the metadata could be checked.")
                    } else {
                        fail("its picture data could not be fingerprinted")
                        continue
                    }
                }
                if j.isNew {
                    do {
                        try platform.exclusiveRename(r.temp, j.file)
                    } catch {
                        report.failed.append((j.image, .targetExists(j.file)))
                        discardPartial(r.temp)
                        noteEnd(r.note)
                        tick()
                        continue
                    }
                } else {
                    let swap = swapInVerified(r.temp, j.file, isRaw: isRaw, expect: identity[j.file])
                    if let n = swap.note { report.notes.append(n) }
                    if let err = swap.error {
                        report.failed.append((j.image, err))
                        discardPartial(r.temp)
                        noteEnd(r.note)
                        tick()
                        continue
                    }
                }
                noteEnd(r.note)
                finish(j, r.stamp, how: j.isNew ? "new sidecar" : (r.native ? "sidecar by PhotoLab" : (mode == .workingCopy ? "working copy" : "new version")))
            }
        }
        return report
    }

    /// A checked new version takes the original's place (as writeMetadata does it): one replacing rename
    /// where the volume can (never for a RAW), else the original goes aside under a hidden name (noted:
    /// the next start puts it back if PhotoLab stops in between), the new version takes the name, and the
    /// previous version is removed (PhotoLab S4).
    private func swapInVerified(_ temp: String, _ file: String, isRaw: Bool, expect: StatInfo? = nil) -> (error: FileOpError?, note: String?) {
        // Review #5: someone else saved the file while its new version was made: theirs stays.
        if changedSince(file, expect) { return (FileOperations.changedMeanwhile(file), nil) }
        if !isRaw && (try? platform.replaceWithVerified(temp, file)) != nil { return (nil, nil) }
        let name = Paths.lastComponent(file)
        let old = Paths.join(Paths.parent(file), ".find-rename-\(UUID().uuidString.prefix(8))-0")
        let note2 = noteBegin(["RENAME \(old)\t\(file)\t\(file)"])
        do {
            try platform.exclusiveRename(file, old)
        } catch {
            noteEnd(note2)
            return (.system("Rename", EIO, file), nil)
        }
        do {
            try platform.exclusiveRename(temp, file)
        } catch {
            if (try? platform.exclusiveRename(old, file)) != nil {
                noteEnd(note2)
                return (.system("Rename", EIO, file), nil)
            }
            return (.system("Rename", EIO, file), "\(name): the original is safe under the hidden name \(old); PhotoLab puts it back at its next start.")
        }
        var note: String? = nil
        do {
            try platform.removeReplacedOriginal(old)
        } catch {
            note = "\(name): the previous version could not be removed and is kept hidden as \(Paths.lastComponent(old))."
        }
        noteEnd(note2)
        return (nil, note)
    }

    /// The files a picture's capture time is read from: the picture and a RAW's XMP sidecar (a DNG has none).
    static func captureFiles(_ images: [String]) -> [(image: String, file: String)] {
        var out: [(image: String, file: String)] = []
        var seen = Set<String>()
        for img in images where !PhotoFormats.isSidecar(Paths.lastComponent(img)) {
            if seen.insert(img).inserted { out.append((img, img)) }
            if PhotoFormats.isRaw(img), let s = Sidecars.find(for: img), seen.insert(s).inserted { out.append((img, s)) }
        }
        return out
    }

    /// Metadata > Adjust Camera Dates and Times: the capture date/time fields are moved or set
    /// (CaptureTimes.plan) where Settings say metadata is written (alpha.99):
    ///  - JPEG, TIFF, PSD, PNG, HEIC: Exif and XMP in the file, IPTC when IPTC is written inside;
    ///  - a DNG: inside (always - a DNG has no sidecar);
    ///  - a camera RAW: inside only when RAWs are written inside (XMP / IPTC as set; Exif with them), and its
    ///    sidecar; a sidecar without a capture time (or none at all) gets XMP exif:DateTimeOriginal, from the
    ///    RAW's own time, when the RAW itself is not written - so the adjusted time is held somewhere.
    /// Only fields a file has are changed otherwise. `setCreationDate`: the pictures' creation date becomes
    /// the new capture time (this Mac's local time - the camera's clock has no time zone). Undo writes the
    /// old values back (and sends sidecars it made to the Trash).
    func adjustCaptureTimes(_ images: [String], _ adjust: CaptureAdjust, setCreationDate: Bool,
                            progress: ((Int, Int) -> Void)? = nil, isCancelled: () -> Bool = { false }) -> BatchReport {
        guard let tool = metadataTool else {
            var r = BatchReport()
            r.notes.append("ExifTool is not available, so nothing was written.")
            return r
        }
        let files = FileOperations.captureFiles(images)
        var recs: [String: [String: Any]] = [:]
        let list = files.map { $0.file }
        var i = 0
        while i < list.count {
            for (k, v) in tool.read(CaptureTimes.readArgs, files: Array(list[i..<min(list.count, i + 200)])) { recs[k] = v }
            i += 200
        }
        func apply(_ s: CaptureStamp) -> CaptureStamp {
            switch adjust {
            case .shift(let n): return s.shifted(by: n)
            case .setAll(let t): return s.set(to: t)
            }
        }
        var items: [CaptureValues] = []
        var previous: [CaptureValues] = []
        var skipped: [String] = []
        var seen = Set<String>()
        for img in images where !PhotoFormats.isSidecar(Paths.lastComponent(img)) && seen.insert(img).inserted {
            let name = Paths.lastComponent(img)
            let raw = PhotoFormats.isRaw(name), dng = Sidecars.isDNG(name)
            let rec = recs[img] ?? [:]
            var wrote = false
            // The picture itself, as far as Settings let PhotoLab write inside it.
            let inside = !raw || dng || MetaPlan.writeInsideRaw
            if inside {
                let xmpInside = !raw || dng || MetaPlan.writeEmbeddedXMP
                var new = CaptureTimes.plan(rec, adjust)
                new = new.filter { e in
                    if e.key.hasPrefix("XMP-") { return xmpInside }
                    if e.key.hasPrefix("IPTC:") { return MetaPlan.writeEmbeddedIPTC }
                    return true
                }
                if !new.isEmpty {
                    var created: Double? = nil, oldCreated: Double? = nil
                    if setCreationDate, let t = CaptureTimes.original(new) ?? CaptureTimes.original(rec).map(apply) {
                        var dc = DateComponents()
                        dc.year = t.year; dc.month = t.month; dc.day = t.day
                        dc.hour = t.hour; dc.minute = t.minute; dc.second = t.second
                        var cal = Calendar(identifier: .gregorian)
                        cal.timeZone = TimeZone.current
                        created = cal.date(from: dc)?.timeIntervalSince1970
                        oldCreated = FileOperations.creationDate(img)
                    }
                    items.append(CaptureValues(image: img, file: img, values: new, created: created))
                    var old: [String: String] = [:]
                    for k in new.keys { old[k] = CaptureTimes.stamp(rec[k])?.text ?? "" }
                    previous.append(CaptureValues(image: img, file: img, values: old, created: oldCreated))
                    wrote = true
                }
            }
            // A RAW's sidecar (a DNG's only when it owns one - alpha.131).
            if raw {
                if let s = Sidecars.find(for: img) {
                    let srec = recs[s] ?? [:]
                    var new = CaptureTimes.plan(srec, adjust)
                    if new.isEmpty && !inside && CaptureTimes.original(srec) == nil, let t = CaptureTimes.original(rec) {
                        new["XMP-exif:DateTimeOriginal"] = apply(t).text
                    }
                    if !new.isEmpty && !items.contains(where: { $0.file == s }) {
                        items.append(CaptureValues(image: img, file: s, values: new, created: nil))
                        var old: [String: String] = [:]
                        for k in new.keys { old[k] = CaptureTimes.stamp(srec[k])?.text ?? "" }
                        previous.append(CaptureValues(image: img, file: s, values: old, created: nil))
                        wrote = true
                    }
                } else if !inside, let t = CaptureTimes.original(rec) {
                    let side = MetaPlan.newSidecar(for: img).file
                    if !items.contains(where: { $0.file == side }) {
                        items.append(CaptureValues(image: img, file: side, values: ["XMP-exif:DateTimeOriginal": apply(t).text], created: nil, isNew: true))
                        wrote = true
                    }
                }
            }
            if !wrote {
                let why: String
                if CaptureTimes.original(rec) == nil { why = "no camera date or time in it" }
                else if !inside && raw { why = "its sidecar has these dates and times already" }
                else { why = "its dates and times are so already" }
                skipped.append("\(name): \(why)")
            }
        }
        var r = writeCaptureValues(items, previous: previous, progress: progress, isCancelled: isCancelled)
        r.skipped = skipped + r.skipped
        // Sidecars made here go to the Trash on Undo.
        let made = items.filter { $0.isNew }.map { $0.file }
        let madeDone = r.done.map { $0.to }.filter { made.contains($0) }
        if !madeDone.isEmpty {
            let label = UndoRecord.captureTimes([]).actionName
            if let u = r.undo { r.undo = .group([.createdItems(madeDone, label: label), u], label: label) } else { r.undo = .createdItems(madeDone, label: label) }
        }
        return r
    }

    /// A file's creation date (seconds since 1970), if the system says.
    static func creationDate(_ path: String) -> Double? {
        return ((try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date)?.timeIntervalSince1970
    }

    /// The capture values these files have now, for the same fields (Undo's Redo).
    func currentCaptureValues(_ items: [CaptureValues]) -> [CaptureValues] {
        guard let tool = metadataTool else { return [] }
        let recs = tool.read(CaptureTimes.readArgs, files: items.map { $0.file })
        return items.map { it in
            var v: [String: String] = [:]
            for k in it.values.keys { v[k] = CaptureTimes.stamp(recs[it.file]?[k])?.text ?? "" }
            return CaptureValues(image: it.image, file: it.file, values: v, created: it.created == nil ? nil : FileOperations.creationDate(it.file))
        }
    }

    /// Writes capture values (rewriteTags; an empty value removes the field); Undo = `previous` for the
    /// files done.
    func writeCaptureValues(_ items: [CaptureValues], previous: [CaptureValues], progress: ((Int, Int) -> Void)? = nil,
                            isCancelled: () -> Bool = { false }) -> BatchReport {
        var jobs: [TagRewrite] = []
        for it in items {
            let want = it.values.filter { !$0.value.isEmpty }
            let cleared = it.values.filter { $0.value.isEmpty }.map { $0.key }.sorted()
            let args = CaptureTimes.writeArgs(want) + cleared.map { "-\($0)=" }
            let own = CaptureTimes.ownForm(it.values)
            let sidecar = PhotoFormats.isSidecar(Paths.lastComponent(it.file))
            jobs.append(TagRewrite(image: it.image, file: it.file, args: args, readTags: CaptureTimes.readArgs, check: { rec in
                if let p = CaptureTimes.check(want, readBack: rec) { return p }
                if let k = cleared.first(where: { rec[$0] != nil }) { return "\(k) is still there" }
                return nil
            }, created: it.created, xmp: sidecar ? own?.xmp : nil, inPlace: sidecar ? nil : own, isNew: it.isNew))
        }
        var r = rewriteTags(jobs, progress: progress, isCancelled: isCancelled)
        let doneFiles = Set(r.done.map { $0.to })
        let back = previous.filter { doneFiles.contains($0.file) }
        if !back.isEmpty { r.undo = .captureTimes(back) }
        return r
    }

    /// Metadata > Delete Metadata: what was chosen is taken out of each picture (MetaStrip.plan: not Exif
    /// from RAW files, not the colour profile of RAW and Photoshop files, and - alpha.99 - not RAW files at
    /// all when Settings write RAW metadata to sidecars only); with XMP chosen, a RAW's XMP sidecar goes to
    /// the Trash (where there is none - a share - it is kept and the report says so). Taking blocks out
    /// changes a file's layout, so this is never done in place; the write mode (checks) is followed. Not undoable.
    func deleteMetadata(_ images: [String], _ choice: StripChoice, progress: ((Int, Int) -> Void)? = nil,
                        isCancelled: () -> Bool = { false }) -> BatchReport {
        var jobs: [TagRewrite] = []
        var skipped: [String] = []
        var sidecars: [String] = []
        var exifKept = 0, iccKept = 0
        var seen = Set<String>()
        for img in images where seen.insert(img).inserted {
            let p = MetaStrip.plan(img, choice, rawInside: MetaPlan.writeInsideRaw)
            if p.exifKeptRaw { exifKept += 1 }
            if p.iccKept { iccKept += 1 }
            if let why = p.skip {
                skipped.append("\(Paths.lastComponent(img)): \(why)")
            } else {
                jobs.append(TagRewrite(image: img, file: img, args: p.args, readTags: p.readTags, check: { rec in
                    MetaStrip.check(p, file: img, readBack: rec)
                }))
            }
            if choice.xmp && PhotoFormats.isRaw(img), let s = Sidecars.find(for: img), !sidecars.contains(s) { sidecars.append(s) }
        }
        var r = rewriteTags(jobs, progress: progress, isCancelled: isCancelled)
        r.skipped = skipped + r.skipped
        if exifKept > 0 { r.notes.append("Exif was kept in \(exifKept) RAW file\(exifKept == 1 ? "" : "s"): Exif metadata cannot be deleted from RAW files.") }
        if iccKept > 0 { r.notes.append("The colour profile was kept in \(iccKept) RAW or Photoshop file\(iccKept == 1 ? "" : "s").") }
        if !r.cancelled && !sidecars.isEmpty {
            let t = trash(sidecars)
            r.done += t.done
            r.failed += t.failed
            r.notes += t.notes
            if !t.done.isEmpty { r.notes.append("\(t.done.count) XMP sidecar\(t.done.count == 1 ? "" : "s") moved to the Trash.") }
        }
        r.undo = nil
        log("DELETE METADATA \(r.done.count) done, \(r.failed.count) failed, \(r.skipped.count) skipped")
        return r
    }
}

extension Array {
    /// `allSatisfy` arrived in Swift 4.2; this works in Swift 4.1.
    func allSatisfyCompat(_ test: (Element) -> Bool) -> Bool {
        for e in self where !test(e) { return false }
        return true
    }
}

/// 0.18.15: bytes as lower-case hex, fast (0.18.8-14 formatted each byte with String(format:), about
/// 10 ms for a JPEG's 60 KB metadata area - most of "in place: write" in the TIMING line).
enum Hex {
    private static let digits: [UInt8] = Array("0123456789abcdef".utf8)
    static func lower(_ d: Data) -> String {
        var out = [UInt8](repeating: 0, count: d.count * 2)
        var k = 0
        for b in d {
            out[k] = digits[Int(b >> 4)]
            out[k + 1] = digits[Int(b & 0x0F)]
            k += 2
        }
        return String(decoding: out, as: UTF8.self)
    }
}
