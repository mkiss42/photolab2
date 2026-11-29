// ArchiveIndex.swift
// 1.0.0-alpha.22 Archives: one Find Anything index (a drive or folder indexed by Find Anything 2.x /
// 1.x), read-only. The queries are Find Anything 2.1.0's own (FolderIndex.search / browse / photoFor /
// ThumbStore.get), ported line for line, so a search gives the same rows as in Find Anything.
//
// Index format (Find Anything INDEX_VERSION 1, unchanged since 1.x):
//   <id>.sqlite3         meta(key,value JSON) - dirs(id,parent,relpath,mtime,listed) -
//                        files(id,dir_id,name,ext,size,mtime,kind: 0 file / 2 folder) -
//                        photo(id,capture,camera,lens,width,height,rating,keywords,status) -
//                        pfts (fts5 trigram over "relpath/name", contentless) - cfts (fts5 trigram, document text)
//   <id>.thumbs.sqlite3  thumbs(id,size,mtime,status ok|pair|none,src,w,h,data JPEG,at)
//   *.saindex (export)   the index plus meta "export_info" and, optionally, thumbs_export (= thumbs)
// Nothing here writes: see ArchiveDB.

import Foundation

let ARCHIVE_FOLDER_EXT = ":folder"
private let ARCH_CAP = 10000          // candidates handled exactly; broader queries walk the sort order
private let ARCH_SUBSET_CAP = 30000   // a type/photo filter smaller than this is fetched whole and sorted

struct ArchiveFileRow {
    let id: Int
    let dirId: Int
    let name: String
    let ext: String
    let size: Int64
    let mtime: Double
    let kind: Int
    let dir: String          // relative path of the containing folder ("" = top level)
    var isFolder: Bool { return kind == 2 }
    var relPath: String { return Arch.joinRel(dir, name) }
}

struct ArchivePhotoInfo {
    let capture: Double?
    let camera: String?
    let lens: String?
    let w: Int?
    let h: Int?
    let rating: Int?
    let keywords: String?
}

struct ArchiveMetaFilter {
    var camera: String?
    var cameraLike: String?
    var lens: String?
    var lensLike: String?
    var ratingMin: Int?
    var ratingEq: Int?
    var dateFrom: Double?
    var dateTo: Double?
    var keywords: [String] = []
    var isEmpty: Bool {
        return camera == nil && cameraLike == nil && lens == nil && lensLike == nil && ratingMin == nil &&
            ratingEq == nil && dateFrom == nil && dateTo == nil && keywords.isEmpty
    }
}

struct ArchiveSearchResult {
    var rows: [ArchiveFileRow]
    var total: Int?
    var more: Bool
    var mode: String
    var contentIds: Set<Int>
}

struct ArchiveBrowseChild { let rel: String; let items: Int; let listed: Bool }
struct ArchiveBrowseResult {
    let rows: [ArchiveFileRow]
    let total: Int
    let dirs: Int
    let child: [String: ArchiveBrowseChild]
}

/// Small helpers with Find Anything's exact behaviour (matching and name order).
enum Arch {
    static func nfc(_ s: String) -> String { return s.precomposedStringWithCanonicalMapping }

    /// Lower-case + NFC, the form used for matching terms against names and paths.
    static func lowerNFC(_ s: String) -> String {
        var ascii = true
        for u in s.utf8 where u >= 0x80 { ascii = false; break }
        return ascii ? s.lowercased() : nfc(s).lowercased()
    }

    static func cleanSpace(_ s: String) -> String {
        let ws: Set<Character> = [" ", "\t", "\n", "\r"]
        return s.split(whereSeparator: { ws.contains($0) }).joined(separator: " ")
    }

    static func joinRel(_ rel: String, _ name: String) -> String { return rel.isEmpty ? name : rel + "/" + name }

    static func jsonString(_ obj: Any) -> String {
        guard JSONSerialization.isValidJSONObject(obj),
            let d = try? JSONSerialization.data(withJSONObject: obj, options: []),
            let s = String(data: d, encoding: .utf8) else { return "null" }
        return s
    }

    /// A JSON value stored as text in the meta table (numbers, strings, objects).
    static func parseJSONValue(_ s: String) -> Any? {
        guard let d = ("[" + s + "]").data(using: .utf8),
            let arr = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [Any], arr.count == 1 else { return nil }
        return arr[0] is NSNull ? nil : arr[0]
    }

    static func str(_ v: Any?, _ d: String = "") -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return d
    }

    static func num(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    static func ftsQuote(_ t: String) -> String { return "\"" + t.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    static func extOf(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }
}

/// Sort key matching Find Anything's name order (code point by code point, lower-cased).
struct ArchiveNameKey: Comparable {
    let v: [UInt32]
    init(_ s: String) { v = s.lowercased().unicodeScalars.map { $0.value } }
    static func < (a: ArchiveNameKey, b: ArchiveNameKey) -> Bool { return a.v.lexicographicallyPrecedes(b.v) }
    static func == (a: ArchiveNameKey, b: ArchiveNameKey) -> Bool { return a.v == b.v }
}

/// One index, opened lazily, read-only. All methods may be called from any thread (one lock per index).
final class ArchiveIndex {
    /// PhotoLab's id for it: "fa:<Find Anything id>" (library) or "file:<path>" (an added file).
    let id: String
    let name: String
    /// Where the indexed folder was when it was indexed (may be offline now).
    let rootPath: String
    /// "network", "external", "local" or "" (unknown), as Find Anything recorded it.
    let kind: String
    let dbPath: String
    /// Separate thumbnail store, or nil (then thumbnails, if any, are in the index file's thumbs_export).
    let thumbsPath: String?
    /// "Find Anything" (its library) or "File" (an added .saindex / .sqlite3).
    let sourceLabel: String

    private let lock = NSRecursiveLock()
    private var db_: ArchiveDB?
    private var tdb_: ArchiveDB?
    private var thumbTable_: String?          // "thumbs" in the store, or "thumbs_export" in the index
    private var thumbsChecked = false
    private var extCounts_: [String: Int]?
    private(set) var openError: String?

    init(id: String, name: String, rootPath: String, kind: String, dbPath: String, thumbsPath: String?, sourceLabel: String) {
        self.id = id
        self.name = name
        var r = rootPath
        while r.count > 1 && r.hasSuffix("/") { r = String(r.dropLast()) }
        self.rootPath = r
        self.kind = kind
        self.dbPath = dbPath
        self.thumbsPath = thumbsPath
        self.sourceLabel = sourceLabel
    }

    deinit { close() }

    func close() {
        lock.lock(); defer { lock.unlock() }
        db_?.close(); db_ = nil
        tdb_?.close(); tdb_ = nil
        thumbsChecked = false
        thumbTable_ = nil
    }

    /// Runs `fn` with the index's read-only connection.
    func read<T>(_ fn: (ArchiveDB) throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        if db_ == nil {
            do {
                db_ = try ArchiveDB(path: dbPath)
                openError = nil
            } catch {
                openError = "\(error)"
                throw error
            }
        }
        return try fn(db_!)
    }

    /// True when the file opens and has Find Anything's tables.
    func isValid() -> Bool {
        let t = (try? read { $0.tableNames() }) ?? []
        return ["meta", "dirs", "files", "pfts"].allSatisfy { t.contains($0) }
    }

    // MARK: Status

    func meta(_ key: String) -> Any? {
        return (try? read { c -> Any? in
            guard let s = try c.first("SELECT value FROM meta WHERE key=?", [key], { $0.optString(0) }) ?? nil else { return nil }
            return Arch.parseJSONValue(s)
        }) ?? nil
    }

    /// When Find Anything last finished scanning it (seconds since 1970), if known.
    var lastScan: Double? {
        return Arch.num(meta("last_scan_end")) ?? Arch.num(meta("last_scan"))
    }

    func counts() -> (files: Int, folders: Int) {
        return (try? read { c in
            (try c.scalarInt("SELECT COUNT(*) FROM files WHERE kind!=2"), try c.scalarInt("SELECT COUNT(*) FROM files WHERE kind=2"))
        }) ?? (0, 0)
    }

    func extCounts() -> [String: Int] {
        lock.lock(); defer { lock.unlock() }
        if let e = extCounts_ { return e }
        var m = [String: Int]()
        _ = try? read { c in try c.each("SELECT ext, COUNT(*) FROM files GROUP BY ext") { r in m[r.string(0)] = r.int(1); return true } }
        extCounts_ = m
        return m
    }

    // MARK: Search (Find Anything 2.1.0 FolderIndex.search)

    private func metaSQL(_ m: ArchiveMetaFilter) -> ([String], [ArchiveBindable]) {
        var w = [String](), a = [ArchiveBindable]()
        if let v = m.camera { w.append("p.camera = ?"); a.append(v) }
        if let v = m.cameraLike { w.append("REPLACE(p.camera, ' ', '') LIKE ?"); a.append("%" + v.replacingOccurrences(of: " ", with: "") + "%") }
        if let v = m.lens { w.append("p.lens = ?"); a.append(v) }
        if let v = m.lensLike { w.append("REPLACE(p.lens, ' ', '') LIKE ?"); a.append("%" + v.replacingOccurrences(of: " ", with: "") + "%") }
        if let v = m.ratingMin { w.append("p.rating >= ?"); a.append(v) }
        if let v = m.ratingEq { w.append("p.rating = ?"); a.append(v) }
        if let v = m.dateFrom { w.append("p.capture >= ?"); a.append(v) }
        if let v = m.dateTo { w.append("p.capture < ?"); a.append(v) }
        for kw in m.keywords { w.append("p.keywords LIKE ?"); a.append("%" + kw + "%") }
        return (w, a)
    }

    private static let SEL = "SELECT f.id, f.dir_id, f.name, f.ext, f.size, f.mtime, f.kind, d.relpath FROM "

    private static func fileRow(_ r: ArchiveRow) -> ArchiveFileRow {
        return ArchiveFileRow(id: r.int(0), dirId: r.int(1), name: r.string(2), ext: r.string(3), size: r.int64(4),
                              mtime: r.double(5), kind: r.int(6), dir: r.isNull(7) ? "" : r.string(7))
    }

    /// Lower-case NFC folder paths, cached per query.
    private final class DirLower {
        var m = [Int: String]()
        func get(_ r: ArchiveFileRow) -> String {
            if let s = m[r.dirId] { return s }
            let s = Arch.lowerNFC(r.dir)
            if m.count < 200000 { m[r.dirId] = s }
            return s
        }
    }

    private static func pathHas(_ dl: DirLower, _ r: ArchiveFileRow, _ terms: [String]) -> Bool {
        let nl = Arch.lowerNFC(r.name)
        let d = dl.get(r)
        for t in terms {
            if nl.contains(t) || (!d.isEmpty && d.contains(t)) { continue }
            if t.contains("/") && !d.isEmpty && (d + "/" + nl).contains(t) { continue }
            return false
        }
        return true
    }

    static func sortRows(_ rows: inout [ArchiveFileRow], _ sort: String, _ desc: Bool) {
        switch sort {
        case "date": rows.sort { a, b in desc ? (a.mtime, a.id) > (b.mtime, b.id) : (a.mtime, a.id) < (b.mtime, b.id) }
        case "size": rows.sort { a, b in desc ? (a.size, a.id) > (b.size, b.id) : (a.size, a.id) < (b.size, b.id) }
        default:
            var keyed = rows.map { (ArchiveNameKey($0.name), $0) }
            keyed.sort { a, b in
                if a.0 != b.0 { return desc ? a.0 > b.0 : a.0 < b.0 }
                return desc ? a.1.id > b.1.id : a.1.id < b.1.id
            }
            rows = keyed.map { $0.1 }
        }
    }

    func search(longs: [String], shorts: [String], exts: Set<String>, meta: ArchiveMetaFilter, content: Bool,
                sort: String, desc: Bool, want: Int, deadline: Double) throws -> ArchiveSearchResult {
        let (mwhere, margs) = metaSQL(meta)
        let needPhoto = !mwhere.isEmpty
        let dl = DirLower()
        let ecounts = exts.isEmpty ? [:] : extCounts()
        let tables = (try? read { $0.tableNames() }) ?? []
        let useContent = content && tables.contains("cfts")
        return try read { c in
            var contentIds = Set<Int>()
            var cand: Set<Int>? = nil
            if !longs.isEmpty {
                let expr = longs.map(Arch.ftsQuote).joined(separator: " AND ")
                var pathExpr = expr
                let realExts = exts.filter { $0 != ARCHIVE_FOLDER_EXT && $0.count >= 2 }
                if !realExts.isEmpty && realExts.count == exts.count {
                    pathExpr = "(\(expr)) AND (" + realExts.sorted().map { Arch.ftsQuote("." + $0) }.joined(separator: " OR ") + ")"
                }
                let ids = try c.rows("SELECT rowid FROM pfts WHERE pfts MATCH ? LIMIT ?", [pathExpr, ARCH_CAP + 1]) { $0.int(0) }
                var broad = ids.count > ARCH_CAP
                if useContent {
                    let cids = try c.rows("SELECT rowid FROM cfts WHERE cfts MATCH ? LIMIT ?", [expr, ARCH_CAP + 1]) { $0.int(0) }
                    contentIds = Set(cids)
                    if cids.count > ARCH_CAP { broad = true }
                }
                if !broad { cand = Set(ids).union(contentIds) }
            }
            if let cand = cand {
                // exact mode: fetch every candidate, filter, sort in memory
                var q = ArchiveIndex.SEL + "json_each(?) j JOIN files f ON f.id = j.value LEFT JOIN dirs d ON d.id = f.dir_id"
                var args: [ArchiveBindable] = [Arch.jsonString(Array(cand))]
                if needPhoto {
                    q += " JOIN photo p ON p.id = f.id WHERE " + mwhere.joined(separator: " AND ")
                    args += margs
                }
                var rows = try c.rows(q, args, ArchiveIndex.fileRow)
                if !exts.isEmpty { rows = rows.filter { exts.contains($0.ext) } }
                if !shorts.isEmpty { rows = rows.filter { contentIds.contains($0.id) || ArchiveIndex.pathHas(dl, $0, shorts) } }
                ArchiveIndex.sortRows(&rows, sort, desc)
                return ArchiveSearchResult(rows: Array(rows.prefix(want)), total: rows.count, more: rows.count > want,
                                           mode: "exact", contentIds: contentIds)
            }
            // broad, short-only or no text
            let terms = (longs + shorts).map { $0.lowercased() }
            var w = [String](), args = [ArchiveBindable]()
            if !exts.isEmpty {
                w.append("f.ext IN (\(archivePlaceholders(exts.count)))")
                args += exts.sorted().map { $0 as ArchiveBindable }
            }
            w += mwhere
            args += margs
            let join = needPhoto ? " JOIN photo p ON p.id = f.id" : ""
            let wsql = w.isEmpty ? "" : " WHERE " + w.joined(separator: " AND ")
            var subsetN: Int? = nil
            if !exts.isEmpty { subsetN = exts.reduce(0) { $0 + (ecounts[$1] ?? 0) } }
            if needPhoto {
                let pn = try c.scalarInt("SELECT COUNT(*) FROM photo p WHERE " + mwhere.joined(separator: " AND "), margs)
                subsetN = subsetN == nil ? pn : min(subsetN!, pn)
            }
            let dj = " LEFT JOIN dirs d ON d.id = f.dir_id"
            if let n = subsetN, n <= ARCH_SUBSET_CAP {
                var rows = try c.rows(ArchiveIndex.SEL + "files f" + join + dj + wsql, args, ArchiveIndex.fileRow)
                if !terms.isEmpty { rows = rows.filter { contentIds.contains($0.id) || ArchiveIndex.pathHas(dl, $0, terms) } }
                ArchiveIndex.sortRows(&rows, sort, desc)
                return ArchiveSearchResult(rows: Array(rows.prefix(want)), total: rows.count, more: rows.count > want,
                                           mode: "subset", contentIds: contentIds)
            }
            // large set: walk the sort index in order and keep the first matches
            let idx = ["name": "files_name", "date": "files_mtime", "size": "files_size"][sort] ?? "files_name"
            let col = ["name": "f.name COLLATE NOCASE", "date": "f.mtime", "size": "f.size"][sort] ?? "f.name COLLATE NOCASE"
            let dirw = desc ? "DESC" : "ASC"
            let q = ArchiveIndex.SEL + "files f INDEXED BY \(idx)" + join + dj + wsql + " ORDER BY \(col) \(dirw), f.id \(dirw)"
            if terms.isEmpty {
                let total = try c.scalarInt("SELECT COUNT(*) FROM files f" + join + wsql, args)
                let rows = try c.rows(q + " LIMIT ?", args + [want], ArchiveIndex.fileRow)
                return ArchiveSearchResult(rows: rows, total: total, more: total > want, mode: "list", contentIds: [])
            }
            var out = [ArchiveFileRow]()
            var timedOut = false
            var n = 0
            try c.each(q, args) { r in
                let fr = ArchiveIndex.fileRow(r)
                if contentIds.contains(fr.id) || ArchiveIndex.pathHas(dl, fr, terms) {
                    out.append(fr)
                    if out.count >= want { return false }
                }
                n += 1
                if n % 1000 == 0 && ArchiveIndex.mono() > deadline { timedOut = true; return false }
                return true
            }
            let exhausted = !timedOut && out.count < want
            return ArchiveSearchResult(rows: out, total: exhausted ? out.count : nil, more: !exhausted,
                                       mode: "walk" + (timedOut ? "-partial" : ""), contentIds: contentIds)
        }
    }

    /// Exact number of matches for a broad query (asked for after the first rows are shown).
    func count(longs: [String], exts: Set<String>, meta: ArchiveMetaFilter, content: Bool) throws -> Int? {
        if longs.isEmpty { return nil }
        let expr = longs.map(Arch.ftsQuote).joined(separator: " AND ")
        let (mwhere, margs) = metaSQL(meta)
        return try read { c in
            if exts.isEmpty && mwhere.isEmpty && !content {
                return try c.scalarInt("SELECT COUNT(*) FROM pfts WHERE pfts MATCH ?", [expr])
            }
            var sub = "SELECT rowid FROM pfts WHERE pfts MATCH ?"
            var args: [ArchiveBindable] = [expr]
            if content {
                sub += " UNION SELECT rowid FROM cfts WHERE cfts MATCH ?"
                args.append(expr)
            }
            var q = "SELECT COUNT(*) FROM files f"
            var w = ["f.id IN (\(sub))"]
            if !mwhere.isEmpty { q += " JOIN photo p ON p.id = f.id" }
            if !exts.isEmpty {
                w.append("f.ext IN (\(archivePlaceholders(exts.count)))")
                args += exts.sorted().map { $0 as ArchiveBindable }
            }
            w += mwhere
            args += margs
            return try c.scalarInt(q + " WHERE " + w.joined(separator: " AND "), args)
        }
    }

    // MARK: Browse (Find Anything 2.1.0 FolderIndex.browse)

    /// One folder of the index, like a Finder window: sub-folders first, then files.
    func browse(_ rel: String, sort: String = "name", desc: Bool = false, offset: Int = 0, limit: Int = 5000) throws -> ArchiveBrowseResult? {
        let col = ["date": "mtime", "size": "size"][sort] ?? "name COLLATE NOCASE"
        let order = desc ? "DESC" : "ASC"
        return try read { c in
            guard let did = try c.first("SELECT id FROM dirs WHERE relpath=?", [rel], { $0.int(0) }) else { return nil }
            let total = try c.scalarInt("SELECT COUNT(*) FROM files WHERE dir_id=?", [did])
            let ndirs = try c.scalarInt("SELECT COUNT(*) FROM files WHERE dir_id=? AND kind=2", [did])
            let rows = try c.rows("SELECT id, dir_id, name, ext, size, mtime, kind, ? FROM files WHERE dir_id=? " +
                                  "ORDER BY (kind=2) DESC, \(col) \(order), name COLLATE NOCASE LIMIT ? OFFSET ?",
                                  [rel, did, limit, offset], ArchiveIndex.fileRow)
            let names = rows.filter { $0.kind == 2 }.map { $0.name }
            var child = [String: ArchiveBrowseChild]()
            if !names.isEmpty {
                let rels = names.map { Arch.joinRel(rel, $0) }
                var ids = [String: Int]()
                // In chunks: SQLite allows a limited number of ? per statement.
                var i = 0
                while i < rels.count {
                    let chunk = Array(rels[i..<min(i + 500, rels.count)])
                    try c.each("SELECT relpath, id FROM dirs WHERE relpath IN (\(archivePlaceholders(chunk.count)))", chunk.map { $0 as ArchiveBindable }) { r in
                        ids[r.string(0)] = r.int(1); return true
                    }
                    i += 500
                }
                var counts = [Int: Int]()
                let vals = Array(ids.values)
                i = 0
                while i < vals.count {
                    let chunk = Array(vals[i..<min(i + 500, vals.count)])
                    try c.each("SELECT dir_id, COUNT(*) FROM files WHERE dir_id IN (\(archivePlaceholders(chunk.count))) GROUP BY dir_id", chunk.map { $0 as ArchiveBindable }) { r in
                        counts[r.int(0)] = r.int(1); return true
                    }
                    i += 500
                }
                for (n, rp) in zip(names, rels) {
                    let id = ids[rp]
                    child[n] = ArchiveBrowseChild(rel: rp, items: id != nil ? (counts[id!] ?? 0) : 0, listed: id != nil)
                }
            }
            return ArchiveBrowseResult(rows: rows, total: total, dirs: ndirs, child: child)
        }
    }

    /// The top folder's item count (for the list of indexes).
    func topCount() -> Int {
        return ((try? browse("", limit: 1)) ?? nil)?.total ?? 0
    }

    func photoFor(_ ids: [Int]) -> [Int: ArchivePhotoInfo] {
        if ids.isEmpty { return [:] }
        var out = [Int: ArchivePhotoInfo]()
        _ = try? read { c in
            var i = 0
            while i < ids.count {
                let chunk = Array(ids[i..<min(i + 500, ids.count)])
                try c.each("SELECT id, capture, camera, lens, width, height, rating, keywords FROM photo WHERE status='ok' AND id IN (\(archivePlaceholders(chunk.count)))", chunk.map { $0 as ArchiveBindable }) { r in
                    out[r.int(0)] = ArchivePhotoInfo(capture: r.optDouble(1), camera: r.optString(2), lens: r.optString(3), w: r.optInt(4),
                                                     h: r.optInt(5), rating: r.optInt(6), keywords: r.optString(7))
                    return true
                }
                i += 500
            }
        }
        return out
    }

    func bodiesFor(_ ids: [Int]) -> [Int: String] {
        if ids.isEmpty { return [:] }
        var out = [Int: String]()
        _ = try? read { c in
            try c.each("SELECT rowid, body FROM cfts WHERE rowid IN (\(archivePlaceholders(ids.count)))", ids.map { $0 as ArchiveBindable }) { r in
                out[r.int(0)] = r.string(1); return true
            }
        }
        return out
    }

    // MARK: Thumbnails (Find Anything 2.1.0 ThumbStore.get / have), read-only

    /// The connection and table holding the thumbnails, or nil when there are none.
    private func thumbStore() -> (ArchiveDB, String)? {
        lock.lock(); defer { lock.unlock() }
        if !thumbsChecked {
            thumbsChecked = true
            if let tp = thumbsPath, let t = try? ArchiveDB(path: tp), t.tableNames().contains("thumbs") {
                tdb_ = t
                thumbTable_ = "thumbs"
            } else if (try? read({ $0.tableNames() }))?.contains("thumbs_export") == true {
                thumbTable_ = "thumbs_export"
            }
        }
        guard let table = thumbTable_ else { return nil }
        if table == "thumbs", let t = tdb_ { return (t, table) }
        if table == "thumbs_export", let d = try? read({ $0 }) { return (d, table) }
        return nil
    }

    var hasThumbnails: Bool { return thumbStore() != nil }

    /// JPEG bytes of a file's stored thumbnail (following RAW+JPEG pairs), or nil. The thumbnail counts
    /// only if it was made from the file as it is in the index (same size and date).
    func thumbnail(_ fileId: Int, size: Int64, mtime: Double) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard let (c, table) = thumbStore() else { return nil }
        typealias T = (Int64, Double, String, Int, Data?)
        guard let r = (try? c.first("SELECT size, mtime, status, src, data FROM \(table) WHERE id=?", [fileId], { r -> T in
            (r.int64(0), r.double(1), r.string(2), r.int(3), r.data(4))
        })) ?? nil else { return nil }
        if r.0 != size || abs(r.1 - mtime) > 0.001 { return nil }
        if r.2 == "pair" && r.3 != 0 {
            return ((try? c.first("SELECT data FROM \(table) WHERE id=? AND status='ok'", [r.3]) { $0.data(0) }) ?? nil) ?? nil
        }
        return r.2 == "ok" ? r.4 : nil
    }

    /// Which of these files have a thumbnail to show.
    func haveThumbnails(_ ids: [Int]) -> Set<Int> {
        if ids.isEmpty { return [] }
        lock.lock(); defer { lock.unlock() }
        guard let (c, table) = thumbStore() else { return [] }
        var out = Set<Int>()
        var i = 0
        while i < ids.count {
            let chunk = Array(ids[i..<min(i + 500, ids.count)])
            let q = "SELECT t.id FROM \(table) t LEFT JOIN \(table) p ON p.id=t.src WHERE t.id IN (\(archivePlaceholders(chunk.count))) AND (t.status='ok' OR (t.status='pair' AND p.status='ok'))"
            for v in (try? c.rows(q, chunk.map { $0 as ArchiveBindable }) { $0.int(0) }) ?? [] { out.insert(v) }
            i += 500
        }
        return out
    }

    // MARK: Numbers for Manage Indexes (alpha.24: counted once in the background, kept until the index changes)

    struct Stats { let items: Int; let thumbnails: Bool }
    private var stats_: (stamp: Double, stats: Stats)?

    private func fileStamp() -> Double {
        var e: Int32 = 0
        let a = Sys.lstatInfo(dbPath, &e)?.modified ?? 0
        let w = Sys.lstatInfo(dbPath + "-wal", &e)?.modified ?? 0
        return max(a, w)
    }

    /// The numbers, if counted since the index last changed (instant).
    func knownStats() -> Stats? {
        lock.lock(); defer { lock.unlock() }
        guard let s = stats_, s.stamp == fileStamp() else { return nil }
        return s.stats
    }

    /// Counts the items (one COUNT on the index) and checks for saved thumbnails (one row, not a count
    /// of thousands of pictures). Call off the main thread.
    func stats() -> Stats {
        if let s = knownStats() { return s }
        let stamp = fileStamp()
        let items = (try? read { try $0.scalarInt("SELECT COUNT(*) FROM files") }) ?? 0
        var thumbs = false
        lock.lock()
        if let (c, table) = thumbStore() {
            thumbs = ((try? c.first("SELECT 1 FROM \(table) WHERE status='ok' LIMIT 1") { $0.int(0) }) ?? nil) != nil
        }
        let s = Stats(items: items, thumbnails: thumbs)
        stats_ = (stamp, s)
        lock.unlock()
        return s
    }

    static func mono() -> Double { return ProcessInfo.processInfo.systemUptime }
}
