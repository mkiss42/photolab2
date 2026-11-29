// ArchiveCatalog.swift
// 1.0.0-alpha.22 Archives: the Find Anything indexes PhotoLab shows, as a read-only virtual place.
//
// Where the indexes come from (Manage Indexes):
//  - "library": a Find Anything data folder (default ~/Library/Application Support/Find Anything):
//    its settings.json lists the indexed folders/drives, indexes/<id>.sqlite3 (+ <id>.thumbs.sqlite3).
//    Read where they are: Find Anything keeps scanning and Archives always shows its latest index.
//  - "file": one exported index (.saindex, thumbnails inside) or a copied <id>.sqlite3.
// Nothing is copied, imported or changed: removing a source only takes it off PhotoLab's list.
//
// The virtual place: /.photolab-archives (does not exist on disk, so nothing in PhotoLab can read or
// change a real file through it, and an offline drive costs nothing):
//   /.photolab-archives                    the indexes (one folder each)
//   /.photolab-archives/<key>/<relpath>    a folder or file inside one index
// PhotoLab's list, thumbnails and preview show these from the index (ArchiveThumbs supplies the
// thumbnails Find Anything stored). Opening a file goes to its real place when its drive is connected.

import Foundation

struct ArchiveSource: Equatable {
    let kind: String     // "library" | "file"
    let path: String

    var encoded: String { return kind + "|" + path }
    static func decode(_ s: String) -> ArchiveSource? {
        guard let bar = s.firstIndex(of: "|") else { return nil }
        let k = String(s[..<bar]), p = String(s[s.index(after: bar)...])
        guard (k == "library" || k == "file"), p.hasPrefix("/") else { return nil }
        return ArchiveSource(kind: k, path: p)
    }
}

/// Thumbnails for virtual archive paths (filled as listings are made; read by ImageMeta).
enum ArchiveThumbs {
    /// `server`: the shared Mac's key ("@..."), or "" for this Mac's own indexes.
    private struct Ref { let server: String; let key: String; let id: Int; let size: Int64; let mtime: Double }
    private static let lock = NSLock()
    private static var refs: [String: Ref] = [:]

    static func register(_ path: String, server: String = "", key: String, id: Int, size: Int64, mtime: Double) {
        lock.lock(); defer { lock.unlock() }
        if refs.count > 300_000 { refs.removeAll() }
        refs[path] = Ref(server: server, key: key, id: id, size: size, mtime: mtime)
    }

    /// The stored JPEG for a virtual archive path, or nil (any other path: nil at once).
    static func data(_ path: String) -> Data? {
        guard ArchiveCatalog.isArchive(path) else { return nil }
        lock.lock()
        let r = refs[path]
        lock.unlock()
        guard let ref = r else { return nil }
        if !ref.server.isEmpty {
            // alpha.25: from the Mac that shares the index (a few KB, kept in memory).
            // Never waits on the network on the main thread: there, only what is already here.
            return ArchiveCatalog.shared.remote(ref.server)?.thumbnail(ref.key, id: ref.id, size: ref.size, mtime: ref.mtime,
                                                                      fetch: !Thread.isMainThread)
        }
        guard let ix = ArchiveCatalog.shared.index(key: ref.key) else { return nil }
        return ix.thumbnail(ref.id, size: ref.size, mtime: ref.mtime)
    }
}

final class ArchiveCatalog {
    static let shared = ArchiveCatalog()
    static let root = "/.photolab-archives"
    static let title = "Archives"

    static func isArchive(_ p: String) -> Bool { return p == root || p.hasPrefix(root + "/") }

    static var defaultLibrary: String {
        return Paths.join(NSHomeDirectory(), "Library/Application Support/Find Anything")
    }

    /// Is the drive / share holding `path` connected? Set by the app (from the volume list, no waiting).
    var isConnected: (String) -> Bool = { p in var e: Int32 = 0; return Sys.lstatInfo(p, &e) != nil }

    private let lock = NSRecursiveLock()
    private var sources_: [ArchiveSource] = [ArchiveSource(kind: "library", path: ArchiveCatalog.defaultLibrary)]
    private var hidden_ = Set<String>()
    private var indexes_: [ArchiveIndex] = []
    private var byKey: [String: ArchiveIndex] = [:]
    private var problems_: [String] = []
    private var loaded = false
    private var stamp = ""                    // settings.json dates of the libraries when loaded
    private var remotes_: [String: ArchiveRemote] = [:]     // alpha.25: other Macs sharing their Archives

    // MARK: Shared Archives of other Macs (alpha.25)

    /// The other Macs found on the network (or typed in). Existing ones keep their caches.
    func setRemotes(_ list: [(host: String, port: Int, name: String)]) {
        lock.lock(); defer { lock.unlock() }
        var next: [String: ArchiveRemote] = [:]
        for r in list {
            let probe = ArchiveRemote(host: r.host, port: r.port, name: r.name)
            next[probe.key] = remotes_[probe.key] ?? probe
        }
        remotes_ = next
    }

    func remote(_ key: String) -> ArchiveRemote? {
        lock.lock(); defer { lock.unlock() }
        return remotes_[key]
    }

    var remotes: [ArchiveRemote] {
        lock.lock(); defer { lock.unlock() }
        return remotes_.values.sorted { $0.key < $1.key }
    }

    /// This Mac's own share id (its own share is never listed as another Mac's).
    var ownServerId = ""

    /// Asks every known Mac for its list (in parallel, a few seconds at most); returns the ones that
    /// answered and are not this Mac. Off the main thread.
    func reachableRemotes() -> [ArchiveRemote] {
        let all = remotes
        var ok = [Bool](repeating: false, count: all.count)
        let l = NSLock()
        DispatchQueue.concurrentPerform(iterations: all.count) { i in
            let r = all[i].refresh()
            l.lock(); ok[i] = r; l.unlock()
        }
        var seen = Set<String>()
        return all.enumerated().compactMap { i, r in
            guard ok[i], r.serverId != ownServerId || ownServerId.isEmpty else { return nil }
            // The same Mac found twice (two addresses): once.
            let id = r.serverId.isEmpty ? r.key : r.serverId
            return seen.insert(id).inserted ? r : nil
        }
    }

    /// (Mac, index key or "", folder) of a path inside another Mac's shared Archives.
    func resolveRemote(_ path: String) -> (ArchiveRemote, String, String)? {
        guard path.hasPrefix(ArchiveCatalog.root + "/@") else { return nil }
        let rest = String(path.dropFirst(ArchiveCatalog.root.count + 1))
        let parts = rest.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard let r = remote(parts[0]) else { return nil }
        return (r, parts.count > 1 ? parts[1] : "", parts.count > 2 ? parts[2] : "")
    }

    func remotePath(_ r: ArchiveRemote, _ ikey: String = "", _ rel: String = "") -> String {
        var p = ArchiveCatalog.root + "/" + r.key
        if !ikey.isEmpty { p += "/" + ikey }
        if !rel.isEmpty { p += "/" + rel }
        return p
    }

    static func remoteTitle(_ r: ArchiveRemote) -> String { return "On " + r.name }

    var sources: [ArchiveSource] { lock.lock(); defer { lock.unlock() }; return sources_ }
    var hidden: Set<String> { lock.lock(); defer { lock.unlock() }; return hidden_ }
    /// Short path-free notes on sources that could not be read (for the Manage Indexes window).
    var problems: [String] { lock.lock(); defer { lock.unlock() }; return problems_ }

    func configure(sources: [ArchiveSource], hidden: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        if sources != sources_ { loaded = false }
        sources_ = sources
        hidden_ = hidden
    }

    /// Every index of every source (hidden ones too). Reads the sources' lists the first time and
    /// again when a Find Anything library's settings.json changed. Call off the main thread.
    func all() -> [ArchiveIndex] {
        lock.lock(); defer { lock.unlock() }
        let s = currentStamp()
        if !loaded || s != stamp { reload(); stamp = s }
        return indexes_
    }

    func visible() -> [ArchiveIndex] {
        let h = hidden
        return all().filter { !h.contains($0.id) }
    }

    func index(key: String) -> ArchiveIndex? {
        lock.lock(); defer { lock.unlock() }
        if !loaded { _ = all() }
        return byKey[key]
    }

    private func settingsPath(_ lib: String) -> String { return Paths.join(lib, "settings.json") }

    private func currentStamp() -> String {
        var parts: [String] = []
        for s in sources_ where s.kind == "library" {
            var e: Int32 = 0
            let m = Sys.lstatInfo(settingsPath(s.path), &e)?.modified ?? 0
            parts.append("\(m)")
        }
        return parts.joined(separator: ",")
    }

    private func reload() {
        // alpha.24: an index that is still listed keeps its open connection and caches (adding or
        // removing one source no longer reopens all of them).
        var old: [String: ArchiveIndex] = [:]
        for ix in indexes_ { old[ix.id + "|" + ix.dbPath] = ix }
        var list: [ArchiveIndex] = []
        var probs: [String] = []
        for (n, src) in sources_.enumerated() {
            if src.kind == "library" {
                let found = loadLibrary(src.path, tag: src.path == ArchiveCatalog.defaultLibrary ? "" : "\(n)")
                if found.isEmpty {
                    probs.append(src.path == ArchiveCatalog.defaultLibrary ? "Find Anything's data folder: no indexes found" : "Library \(n + 1): no indexes found")
                }
                list += found
            } else if let ix = loadFile(src.path) {
                list.append(ix)
            } else {
                probs.append("Index file \(n + 1): not readable as a Find Anything index")
            }
        }
        // One key per index, even if the same index appears twice.
        var seen = Set<String>()
        list = list.filter { seen.insert($0.id).inserted }
        var kept = Set<String>()
        list = list.map { ix in
            let k = ix.id + "|" + ix.dbPath
            if let o = old[k], o.name == ix.name, o.rootPath == ix.rootPath, o.thumbsPath == ix.thumbsPath { kept.insert(k); return o }
            return ix
        }
        for (k, ix) in old where !kept.contains(k) { ix.close() }
        indexes_ = list
        byKey = [:]
        for ix in indexes_ { byKey[ArchiveCatalog.key(ix.id)] = ix }
        problems_ = probs
        loaded = true
    }

    /// The indexes of one Find Anything data folder (its settings.json "folders" list).
    private func loadLibrary(_ lib: String, tag: String) -> [ArchiveIndex] {
        guard let d = FileManager.default.contents(atPath: settingsPath(lib)),
            let obj = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any],
            let folders = obj["folders"] as? [[String: Any]] else { return [] }
        let dir = Paths.join(lib, "indexes")
        var out: [ArchiveIndex] = []
        for f in folders {
            let fid = Arch.str(f["id"])
            if fid.isEmpty || fid.contains("/") { continue }
            let db = Paths.join(dir, fid + ".sqlite3")
            var e: Int32 = 0
            guard Sys.lstatInfo(db, &e) != nil else { continue }
            let th = Paths.join(dir, fid + ".thumbs.sqlite3")
            let hasThumbs = Sys.lstatInfo(th, &e) != nil
            let path = Arch.str(f["path"])
            let name = Arch.str(f["name"], Paths.lastComponent(path))
            out.append(ArchiveIndex(id: "fa" + tag + "-" + fid, name: name.isEmpty ? fid : name, rootPath: path,
                                    kind: Arch.str(f["kind"]), dbPath: db, thumbsPath: hasThumbs ? th : nil,
                                    sourceLabel: "Find Anything"))
        }
        return out
    }

    /// One exported (.saindex) or copied (.sqlite3) index file.
    private func loadFile(_ path: String) -> ArchiveIndex? {
        let stem = (Paths.lastComponent(path) as NSString).deletingPathExtension
        var th: String? = Paths.join(Paths.parent(path), stem + ".thumbs.sqlite3")
        var e: Int32 = 0
        if Sys.lstatInfo(th!, &e) == nil { th = nil }
        let probe = ArchiveIndex(id: "f-" + ArchiveCatalog.hash(path), name: stem, rootPath: "", kind: "",
                                 dbPath: path, thumbsPath: th, sourceLabel: "File")
        guard probe.isValid() else { probe.close(); return nil }
        let info = probe.meta("export_info") as? [String: Any] ?? [:]
        probe.close()
        let name = Arch.str(info["name"])
        return ArchiveIndex(id: probe.id, name: name.isEmpty ? stem : name, rootPath: Arch.str(info["path"]),
                            kind: Arch.str(info["kind"]), dbPath: path, thumbsPath: th, sourceLabel: "File")
    }

    /// FNV-1a, 10 hex digits: a stable short key for a file path.
    static func hash(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(String(h, radix: 16).suffix(10))
    }

    /// Path-safe folder name for an index id.
    static func key(_ id: String) -> String {
        return String(id.map { $0 == "/" || $0 == ":" ? "-" : $0 })
    }

    // MARK: Virtual paths

    func virtualPath(_ ix: ArchiveIndex, _ rel: String) -> String {
        let base = ArchiveCatalog.root + "/" + ArchiveCatalog.key(ix.id)
        return rel.isEmpty ? base : base + "/" + rel
    }

    /// (index, relative path) of a virtual path below the root; nil for the root itself or unknown keys.
    func resolve(_ path: String) -> (ArchiveIndex, String)? {
        guard ArchiveCatalog.isArchive(path), path != ArchiveCatalog.root else { return nil }
        let rest = String(path.dropFirst(ArchiveCatalog.root.count + 1))
        let key: String, rel: String
        if let s = rest.firstIndex(of: "/") { key = String(rest[..<s]); rel = String(rest[rest.index(after: s)...]) }
        else { key = rest; rel = "" }
        guard let ix = index(key: key) else { return nil }
        return (ix, rel)
    }

    /// The file or folder on its drive (whether or not the drive is connected now).
    /// For another Mac's index: where that Mac indexed it (the same share may be connected here too).
    func realPath(_ path: String) -> String? {
        if let (r, ikey, rel) = resolveRemote(path) {
            guard let ri = r.index(ikey), !ri.root.isEmpty else { return nil }
            return rel.isEmpty ? ri.root : Paths.join(ri.root, rel)
        }
        guard let (ix, rel) = resolve(path), !ix.rootPath.isEmpty else { return nil }
        return rel.isEmpty ? ix.rootPath : Paths.join(ix.rootPath, rel)
    }

    /// The real place, only when its drive / share is connected to this Mac (else nil).
    func connectedRealPath(_ path: String) -> String? {
        if let (r, ikey, _) = resolveRemote(path) {
            guard let ri = r.index(ikey), !ri.root.isEmpty, isConnected(ri.root) else { return nil }
            return realPath(path)
        }
        guard let (ix, _) = resolve(path), isOnline(ix) else { return nil }
        return realPath(path)
    }

    /// The drive's name as indexed (for messages).
    func driveName(_ path: String) -> String {
        if let (r, ikey, _) = resolveRemote(path) { return r.index(ikey)?.name ?? r.name }
        return resolve(path)?.0.name ?? "its drive"
    }

    func isOnline(_ ix: ArchiveIndex) -> Bool {
        return !ix.rootPath.isEmpty && isConnected(ix.rootPath)
    }

    /// "Archives / Drive name / folder / sub" as crumbs for the path bar (each a virtual path).
    func crumbs(_ path: String) -> [(name: String, path: String)] {
        var out: [(name: String, path: String)] = [(ArchiveCatalog.title, ArchiveCatalog.root)]
        if let (r, ikey, rel) = resolveRemote(path) {
            out.append((ArchiveCatalog.remoteTitle(r), remotePath(r)))
            if ikey.isEmpty { return out }
            out.append((r.index(ikey)?.name ?? ikey, remotePath(r, ikey)))
            var acc = ""
            for part in rel.split(separator: "/") where !part.isEmpty {
                acc = Arch.joinRel(acc, String(part))
                out.append((String(part), remotePath(r, ikey, acc)))
            }
            return out
        }
        guard let (ix, rel) = resolve(path) else { return out }
        out.append((ix.name, virtualPath(ix, "")))
        var acc = ""
        for part in rel.split(separator: "/") where !part.isEmpty {
            acc = Arch.joinRel(acc, String(part))
            out.append((String(part), virtualPath(ix, acc)))
        }
        return out
    }

    /// Readable form: "Archives/Drive name/folder".
    func displayPath(_ path: String) -> String {
        return crumbs(path).map { $0.name }.joined(separator: "/")
    }

    /// Window / tab title.
    func title(_ path: String) -> String {
        return crumbs(path).last?.name ?? ArchiveCatalog.title
    }

    // MARK: Listings (call off the main thread)

    private func entry(_ name: String, _ path: String, folder: Bool, size: Int64, mtime: Double) -> FileEntry {
        return FileEntry(name: name, path: path, kind: folder ? .directory : .file, size: folder ? -1 : size,
                         modified: mtime, created: mtime, isHidden: false, linkToDirectory: false,
                         device: 0, inode: 0, permissions: 0o444)
    }

    private func entries(_ ix: ArchiveIndex, _ rows: [ArchiveFileRow]) -> [FileEntry] {
        let key = ArchiveCatalog.key(ix.id)
        var out: [FileEntry] = []
        out.reserveCapacity(rows.count)
        for r in rows {
            let p = virtualPath(ix, r.relPath)
            if !r.isFolder { ArchiveThumbs.register(p, key: key, id: r.id, size: r.size, mtime: r.mtime) }
            out.append(entry(r.name, p, folder: r.isFolder, size: r.size, mtime: r.mtime))
        }
        return out
    }

    static func dateText(_ t: Double?) -> String {
        guard let t = t, t > 0 else { return "not yet" }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    /// The contents of a virtual folder, and a status line for it. nil = not an archive folder.
    func listing(_ path: String) -> (entries: [FileEntry], status: String)? {
        guard ArchiveCatalog.isArchive(path) else { return nil }
        if path == ArchiveCatalog.root {
            let list = visible()
            var es = list.map { ix -> FileEntry in
                entry(ix.name, virtualPath(ix, ""), folder: true, size: -1, mtime: ix.lastScan ?? 0)
            }
            let macs = reachableRemotes()
            for r in macs { es.append(entry(ArchiveCatalog.remoteTitle(r), remotePath(r), folder: true, size: -1, mtime: 0)) }
            let online = list.filter { isOnline($0) }.count
            var parts: [String] = []
            if !list.isEmpty { parts.append("\(list.count) index\(list.count == 1 ? "" : "es") (\(online) connected now)") }
            if !macs.isEmpty { parts.append("\(macs.count) other Mac\(macs.count == 1 ? "" : "s") sharing theirs") }
            let status = parts.isEmpty
                ? "No indexes yet: click Manage Indexes to add Find Anything's indexes"
                : parts.joined(separator: " \u{00B7} ") + " \u{00B7} read-only, from Find Anything"
            return (es, status)
        }
        if let (r, ikey, rel) = resolveRemote(path) { return remoteListing(r, ikey, rel) }
        guard let (ix, rel) = resolve(path) else { return ([], "This index is not in the list any more (Manage Indexes)") }
        guard let b = (try? ix.browse(rel)) ?? nil else {
            if ix.openError != nil { return ([], "\(ix.name): the index could not be opened") }
            return ([], "This folder is not in the index (it may have been added after the last scan)")
        }
        let es = entries(ix, b.rows)
        var status = "\(b.total) item\(b.total == 1 ? "" : "s")"
        if b.total > b.rows.count { status += " (first \(b.rows.count) shown)" }
        status += " \u{00B7} \(ix.name) \(isOnline(ix) ? "is connected" : "is not connected")"
        status += " \u{00B7} indexed \(ArchiveCatalog.dateText(ix.lastScan))"
        return (es, status)
    }

    // MARK: Search (Find Anything 2.1.0 SearchEngine.run, all or one index)

    struct SearchOut {
        var entries: [FileEntry] = []
        var status = ""
    }

    // MARK: Another Mac's folders (alpha.25)

    private func remoteEntries(_ r: ArchiveRemote, _ ikey: String, _ rows: [ArchiveFileRow]) -> [FileEntry] {
        return rows.map { row in
            let p = remotePath(r, ikey, row.relPath)
            if !row.isFolder { ArchiveThumbs.register(p, server: r.key, key: ikey, id: row.id, size: row.size, mtime: row.mtime) }
            return entry(row.name, p, folder: row.isFolder, size: row.size, mtime: row.mtime)
        }
    }

    private func remoteListing(_ r: ArchiveRemote, _ ikey: String, _ rel: String) -> (entries: [FileEntry], status: String) {
        if ikey.isEmpty {
            guard r.refresh(force: true) else { return ([], "\(r.name) is not answering (asleep, PhotoLab closed, or sharing turned off)") }
            let es = r.cachedIndexes.map { entry($0.name, remotePath(r, $0.key), folder: true, size: -1, mtime: $0.scan) }
            return (es, "\(es.count) index\(es.count == 1 ? "" : "es") shared by \(r.name) \u{00B7} searched on that Mac \u{00B7} read-only")
        }
        if r.index(ikey) == nil { r.refresh(force: true) }
        guard let res = r.list(ikey, rel) else { return ([], "\(r.name) is not answering, or this folder is not in its index") }
        let ri = r.index(ikey)
        var status = "\(res.total) item\(res.total == 1 ? "" : "s")"
        if res.total > res.rows.count { status += " (first \(res.rows.count) shown)" }
        status += " \u{00B7} \(ri?.name ?? "index") on \(r.name)"
        if let root = ri?.root, !root.isEmpty { status += isConnected(root) ? " \u{00B7} connected here too" : " \u{00B7} not connected here" }
        status += " \u{00B7} indexed \(ArchiveCatalog.dateText(ri?.scan))"
        return (remoteEntries(r, ikey, res.rows), status)
    }

    // MARK: Search (Find Anything 2.1.0 SearchEngine.run, all or one index)

    /// This Mac's own matches (the shared Mac answers other Macs with these): (index, row) pairs.
    func searchRows(_ query: String, scope: String, content: Bool, localOnly: Bool, limit: Int = 2000)
        -> (rows: [(ArchiveIndex, ArchiveFileRow)], status: String, total: Int, exact: Bool, ms: Int) {
        let t0 = ArchiveIndex.mono()
        let pq = ArchiveQuery.parse(query)
        if pq.isEmpty { return ([], "Nothing to search for", 0, true, 0) }
        var targets = visible()
        var under = ""
        if let (ix, rel) = resolve(scope) { targets = [ix]; under = rel }
        else if scope != ArchiveCatalog.root { targets = [] }
        let want = under.isEmpty ? limit : limit * 5
        let deadline = ArchiveIndex.mono() + 2.0
        var per = [Int: ArchiveSearchResult]()
        let plock = NSLock()
        DispatchQueue.concurrentPerform(iterations: targets.count) { i in
            let r = (try? targets[i].search(longs: pq.longs, shorts: pq.shorts, exts: pq.exts, meta: pq.meta, content: content,
                                            sort: "name", desc: false, want: want, deadline: deadline))
                ?? ArchiveSearchResult(rows: [], total: 0, more: false, mode: "error", contentIds: [])
            plock.lock(); per[i] = r; plock.unlock()
        }
        var merged: [(ArchiveNameKey, ArchiveIndex, ArchiveFileRow)] = []
        var exact = true, total = 0, more = false
        for (i, ix) in targets.enumerated() {
            guard let r = per[i] else { continue }
            var rows = r.rows
            if !under.isEmpty { rows = rows.filter { $0.dir == under || $0.dir.hasPrefix(under + "/") } }
            if under.isEmpty { if let t = r.total { total += t } else { exact = false } } else { exact = false }
            more = more || r.more
            for row in rows { merged.append((ArchiveNameKey(row.name), ix, row)) }
        }
        merged.sort { $0.0 < $1.0 }
        let shown = min(limit, merged.count)
        let ms = Int((ArchiveIndex.mono() - t0) * 1000)
        var status: String
        if exact && !more { status = "\(total) match\(total == 1 ? "" : "es")" }
        else { status = "\(shown)\(more || merged.count > limit ? "+" : "") matches" }
        if shown < merged.count || (exact && total > shown) { status += " (first \(shown) shown)" }
        status += " in \(targets.count == 1 ? targets[0].name : "\(targets.count) indexes")"
        return (Array(merged.prefix(limit).map { ($0.1, $0.2) }), status, exact && !more ? total : shown, exact && !more, ms)
    }

    /// Search `query` (Find Anything's query language) under `scope`: the top of Archives = this Mac's
    /// indexes and every other Mac sharing (each searches its own); inside an index or another Mac's
    /// group = only there. Off the main thread.
    func search(_ query: String, scope: String, content: Bool, limit: Int = 2000) -> SearchOut {
        let t0 = ArchiveIndex.mono()
        var out = SearchOut()
        if ArchiveQuery.parse(query).isEmpty { out.status = "Nothing to search for"; return out }
        var parts: [String] = []
        var merged: [(ArchiveNameKey, FileEntry)] = []
        // Other Macs: the whole top of Archives, or one Mac / one of its indexes.
        var macs: [(ArchiveRemote, String, String)] = []
        if scope == ArchiveCatalog.root { macs = reachableRemotes().map { ($0, "", "") } }
        else if let rr = resolveRemote(scope) { macs = [rr] }
        var answers = [Int: (rows: [(String, ArchiveFileRow)], status: String)?]()
        let alock = NSLock()
        let remoteWork = DispatchGroup()
        for (i, m) in macs.enumerated() {
            remoteWork.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let a = m.0.search(query, ikey: m.1, rel: m.2, content: content)
                alock.lock(); answers[i] = a; alock.unlock()
                remoteWork.leave()
            }
        }
        // This Mac's own indexes meanwhile.
        if resolveRemote(scope) == nil {
            let mine = searchRows(query, scope: scope, content: content, localOnly: true, limit: limit)
            for (ix, row) in mine.rows {
                let e = entries(ix, [row])[0]
                merged.append((ArchiveNameKey(e.name), e))
            }
            if !visible().isEmpty || scope != ArchiveCatalog.root { parts.append(mine.status) }
        }
        _ = remoteWork.wait(timeout: .now() + 25)
        for (i, m) in macs.enumerated() {
            alock.lock(); let a = answers[i] ?? nil; alock.unlock()
            guard let ans = a else { parts.append("\(m.0.name): no answer"); continue }
            for (ikey, row) in ans.rows {
                let e = remoteEntries(m.0, ikey, [row])[0]
                merged.append((ArchiveNameKey(e.name), e))
            }
            parts.append("\(m.0.name): " + ans.status)
        }
        merged.sort { $0.0 < $1.0 }
        out.entries = Array(merged.prefix(limit).map { $0.1 })
        let ms = Int((ArchiveIndex.mono() - t0) * 1000)
        out.status = (macs.isEmpty ? parts.joined() : parts.joined(separator: " \u{00B7} ")) + " \u{00B7} \(ms) ms"
        if merged.count > limit { out.status = "first \(limit) shown \u{00B7} " + out.status }
        return out
    }
}
