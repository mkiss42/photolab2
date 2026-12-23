// ElvisCatalog.swift
// 1.0.0-alpha.134: Elvis as a place in PhotoLab, read-only (PLAN.md Decision Log 2026-12-08 "Elvis").
//
// The virtual place: /.photolab-elvis (does not exist on disk, so nothing in PhotoLab can read or change a
// file through it). Below it, Elvis's own paths:
//   /.photolab-elvis                          Elvis's top level (its zones)
//   /.photolab-elvis/<folder path>            a folder: sub-folders from browse, items from a folderPath search
//   /.photolab-elvis/<path>/<name>.collection a collection: opens like a folder (its members, wherever they live)
//   /.photolab-elvis/<asset path>             an asset
// PhotoLab's own browsing does the rest (list, Contact Sheet, tabs, Back/Up, path bar, tree), as for Archives.
// Thumbnails and the Space preview are Elvis's own renditions (ImageMeta asks ElvisPictures); originals are
// never requested in this release. Lists load 200 at a time as they scroll (alpha.136); Elvis returns at
// most 10,000 hits for one query: past that, a last item says how many more there are.

import Foundation

/// What PhotoLab remembers about one Elvis item it listed (by virtual path).
struct ElvisRef {
    enum Kind { case folder, collection, asset, more }
    let kind: Kind
    let id: String
    let elvisPath: String
    let thumbnailURL: String
    let previewURL: String
    let hasThumbnail: Bool
    let archived: Bool
    let checkedOutBy: String
    /// Collections: up to four members' thumbnails (Elvis's thumbnailHits).
    let memberThumbs: [String]
    /// Elvis's assetModified (seconds): a remembered full record is used only while this is unchanged.
    let modified: Double
}

final class ElvisCatalog {
    static let shared = ElvisCatalog()
    static let root = "/.photolab-elvis"
    static let title = "Elvis"
    /// Elvis (its search engine) returns nothing past this many hits for one query.
    static let window = 10_000
    static let page = 500

    static func isElvis(_ p: String) -> Bool { return p == root || p.hasPrefix(root + "/") }

    /// "/.photolab-elvis/Zone/Job" -> "/Zone/Job"; the top -> "/".
    static func elvisPath(_ virtual: String) -> String {
        guard isElvis(virtual) else { return virtual }
        let rest = String(virtual.dropFirst(root.count))
        return rest.isEmpty ? "/" : rest
    }

    static func virtualPath(_ elvisPath: String) -> String {
        if elvisPath.isEmpty || elvisPath == "/" { return root }
        return root + (elvisPath.hasPrefix("/") ? elvisPath : "/" + elvisPath)
    }

    private let lock = NSLock()
    private var client_: ElvisClient?
    private var refs: [String: ElvisRef] = [:]
    private var fields_: [ElvisField] = []
    private var fieldsByName: [String: ElvisField] = [:]
    private var archivedField_ = ""

    /// The logged-in client (nil: not logged in). Set by the app.
    var client: ElvisClient? {
        get { lock.lock(); defer { lock.unlock() }; return client_ }
        set { lock.lock(); client_ = newValue; lock.unlock() }
    }

    /// The Elvis field that marks an asset archived to tape ("true" = archived). Set in Settings > Elvis;
    /// empty = no archived badges (and, in later releases, no writes at all).
    var archivedField: String {
        get { lock.lock(); defer { lock.unlock() }; return archivedField_ }
        set { lock.lock(); archivedField_ = newValue.trimmingCharacters(in: .whitespacesAndNewlines); lock.unlock() }
    }

    var fields: [ElvisField] {
        get { lock.lock(); defer { lock.unlock() }; return fields_ }
        set {
            lock.lock()
            fields_ = newValue
            var m: [String: ElvisField] = [:]
            for f in newValue { m[f.name] = f }
            fieldsByName = m
            lock.unlock()
        }
    }

    func field(_ name: String) -> ElvisField? { lock.lock(); defer { lock.unlock() }; return fieldsByName[name] }

    func ref(_ path: String) -> ElvisRef? { lock.lock(); defer { lock.unlock() }; return refs[path] }

    private func register(_ path: String, _ r: ElvisRef) {
        lock.lock()
        if refs.count > 300_000 { refs.removeAll() }
        refs[path] = r
        lock.unlock()
    }

    static func isArchivedValue(_ v: Any?) -> Bool {
        return ElvisClient.str(v).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
    }

    // MARK: Names

    func crumbs(_ path: String) -> [(name: String, path: String)] {
        var out: [(name: String, path: String)] = [(ElvisCatalog.title, ElvisCatalog.root)]
        var acc = ""
        for part in ElvisCatalog.elvisPath(path).split(separator: "/") where !part.isEmpty {
            acc += "/" + part
            out.append((String(part), ElvisCatalog.virtualPath(acc)))     // alpha.146: a collection keeps .collection (user)
        }
        return out
    }

    func displayPath(_ path: String) -> String {
        let ep = ElvisCatalog.elvisPath(path)
        return ElvisCatalog.title + (ep == "/" ? "" : ep)
    }

    func title(_ path: String) -> String { return crumbs(path).last?.name ?? ElvisCatalog.title }

    /// Words shown with an item (Contact Sheet badges, list): archived, checked out.
    func badges(_ path: String) -> [String] {
        guard let r = ref(path) else { return [] }
        var b: [String] = []
        if r.archived { b.append("\u{1F4FC} Archived") }
        if !r.checkedOutBy.isEmpty { b.append("\u{1F512} " + r.checkedOutBy) }
        return b
    }

    // MARK: Listings, 200 at a time (call off the main thread)

    /// alpha.136: one page of a listing or search (more as the list or the Contact Sheet scrolls near its end).
    static let pageSize = 200

    /// What to ask Elvis for next: the same query and order, from `start`. nil: everything is loaded (or
    /// Elvis's 10,000 are, and the last item says how many more there are).
    struct Next {
        let query: String
        let sort: String
        let start: Int
        let total: Int
        /// Where the "N more items" item goes (the folder, collection or search scope).
        let scope: String
    }

    struct Listing {
        var entries: [FileEntry]
        var status: String
        var error: ElvisError?
        var next: Next?
        var total: Int
        init(entries: [FileEntry], status: String, error: ElvisError?, next: Next? = nil, total: Int = 0) {
            self.entries = entries; self.status = status; self.error = error; self.next = next; self.total = total
        }
    }

    /// alpha.138 (user): the orders offered in Elvis (the Contact Sheet's Sort menu and Elvis's search bar),
    /// as Elvis's own sort= fields. Imported is assetCreated (when the asset came into Elvis).
    static let sortChoices: [(title: String, field: String)] = [
        ("Imported", "assetCreated"), ("Capture Time", "created"), ("File Created", "fileCreated"), ("Shot Date", "shotDate"),
        ("File Name", "filename"), ("Rating", "rating"), ("Changed in Elvis", "assetModified"), ("File Size", "fileSize"),
    ]
    /// The default everywhere but browsing a folder in the list (alphabetical there): newest import first.
    static let defaultSort = "assetCreated-desc"

    /// "assetCreated-desc" -> ("assetCreated", true); "relevance" -> ("relevance", false).
    static func splitSort(_ s: String) -> (field: String, descending: Bool) {
        if s.hasSuffix("-desc") { return (String(s.dropLast(5)), true) }
        if s.hasSuffix("-asc") { return (String(s.dropLast(4)), false) }
        return (s, false)
    }

    /// The menu title of an order: "Imported \u{2193}".
    static func sortTitle(_ s: String) -> String {
        let p = splitSort(s)
        if p.field == "relevance" { return "Relevance" }
        let t = sortChoices.first { $0.field == p.field }?.title ?? p.field
        return t + (p.descending ? " \u{2193}" : " \u{2191}")
    }

    /// Elvis's order for PhotoLab's sort column (rawValue of SortColumn), so pages arrive in the order shown.
    static func sortParam(_ column: String, ascending: Bool) -> String {
        let f: String
        switch column {
        case "modified": f = "assetModified"
        case "created", "added": f = "assetCreated"
        case "size": f = "fileSize"
        case "kind": f = "extension"
        default: f = "filename"
        }
        return ascending ? f : f + "-desc"
    }

    /// The fields a list asks for (never all of them; never textContent: it makes text-heavy PDFs slow).
    var listFields: [String] {
        var f = ["filename", "name", "extension", "assetPath", "folderPath", "assetDomain", "assetType", "thumbnailState",
                 "previewState", "fileSize", "assetModified", "assetCreated", "checkedOutBy", "rating"]
        let a = archivedField
        if !a.isEmpty && !f.contains(a) { f.append(a) }
        return f
    }

    private func entry(_ name: String, _ path: String, folder: Bool, size: Int64, modified: Double, created: Double) -> FileEntry {
        return FileEntry(name: name, path: path, kind: folder ? .directory : .file, size: folder ? -1 : size,
                         modified: modified, created: created, isHidden: false, linkToDirectory: false,
                         device: 0, inode: 0, permissions: 0o444)
    }

    private static func seconds(_ x: Any?) -> Double {
        guard let ms = ElvisClient.double(x), ms > 0 else { return 0 }
        return ms > 100_000_000_000 ? ms / 1000 : ms       // Elvis dates are milliseconds
    }

    /// A search hit as a list entry (and remembered for thumbnails, previews and badges).
    func entry(hit h: [String: Any]) -> FileEntry? {
        let id = ElvisClient.str(h["id"])
        let md = h["metadata"] as? [String: Any] ?? [:]
        let ap = ElvisClient.str(md["assetPath"])
        guard !id.isEmpty, ap.hasPrefix("/") else { return nil }
        let domain = ElvisClient.str(md["assetDomain"]).lowercased()
        let isCollection = domain == "container" || ap.lowercased().hasSuffix(".collection")
        var name = ElvisClient.str(md[isCollection ? "name" : "filename"])
        if name.isEmpty { name = Paths.lastComponent(ap) }
        if isCollection && !name.lowercased().hasSuffix(".collection") { name += ".collection" }   // alpha.146: shown with it (user)
        let path = ElvisCatalog.virtualPath(ap)
        let a = archivedField
        let thumbs = (h["thumbnailHits"] as? [[String: Any]] ?? []).map { ElvisClient.str($0["thumbnailUrl"]) }.filter { !$0.isEmpty }
        let mod = ElvisCatalog.seconds(md["assetModified"])
        register(path, ElvisRef(kind: isCollection ? .collection : .asset, id: id, elvisPath: ap,
                                thumbnailURL: ElvisClient.str(h["thumbnailUrl"]), previewURL: ElvisClient.str(h["previewUrl"]),
                                hasThumbnail: ElvisClient.str(md["thumbnailState"]).lowercased() == "yes",
                                archived: !a.isEmpty && ElvisCatalog.isArchivedValue(md[a]),
                                checkedOutBy: ElvisClient.str(md["checkedOutBy"]),
                                memberThumbs: Array(thumbs.prefix(4)), modified: mod))
        let size = Int64(ElvisClient.double(md["fileSize"]) ?? 0)
        return entry(name, path, folder: isCollection, size: size, modified: mod, created: ElvisCatalog.seconds(md["assetCreated"]))
    }

    /// The last item when Elvis can't give everything ("N more items can't be shown by Elvis").
    func moreEntry(in folder: String, count: Int) -> FileEntry {
        let path = ElvisCatalog.virtualPath(ElvisCatalog.elvisPath(folder)) + "/.photolab-more"
        register(path, ElvisRef(kind: .more, id: "", elvisPath: "", thumbnailURL: "", previewURL: "", hasThumbnail: false,
                                archived: false, checkedOutBy: "", memberThumbs: [], modified: 0))
        return FileEntry(name: "\(ElvisCatalog.number(count)) more item\(count == 1 ? "" : "s") can't be shown by Elvis", path: path, kind: .other,
                         size: -1, modified: 0, created: 0, isHidden: false, linkToDirectory: false, device: 0, inode: 0, permissions: 0o444)
    }

    static func isMoreEntry(_ path: String) -> Bool { return isElvis(path) && path.hasSuffix("/.photolab-more") }

    static func number(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    /// One page from `start`: its entries and what comes next (nil at the end, or at Elvis's 10,000 - then
    /// with the "N more items" item last).
    private func page(_ c: ElvisClient, query: String, sort: String, start: Int, scope: String) throws -> (entries: [FileEntry], next: Next?, total: Int) {
        let num = min(ElvisCatalog.pageSize, ElvisCatalog.window - start)
        if num <= 0 { return ([], nil, 0) }
        let d = try c.search(query, start: start, num: num, fields: listFields, sort: sort)
        let hits = d["hits"] as? [[String: Any]] ?? []
        let total = max(ElvisClient.int(d["totalHits"]) ?? 0, start + hits.count)
        var out = hits.compactMap { entry(hit: $0) }
        let reached = start + hits.count
        let end = min(total, ElvisCatalog.window)
        if hits.isEmpty || reached >= end {
            if total > reached { out.append(moreEntry(in: scope, count: total - reached)) }
            return (out, nil, total)
        }
        return (out, Next(query: query, sort: sort, start: reached, total: total, scope: scope), total)
    }

    /// The next page of a listing or search (the app asks when its list nears the end of what is loaded).
    func nextPage(_ n: Next) -> Listing {
        guard let c = client else { return Listing(entries: [], status: "Not logged in to Elvis", error: ElvisError(.notLoggedIn, "Not logged in to Elvis.")) }
        do {
            let p = try page(c, query: n.query, sort: n.sort, start: n.start, scope: n.scope)
            return Listing(entries: p.entries, status: "", error: nil, next: p.next, total: p.total)
        } catch let e as ElvisError {
            Log.shared?.warn("W-ELVIS-1 next page failed: \(e.message)")
            return Listing(entries: [], status: e.message, error: e, next: n, total: n.total)
        } catch {
            return Listing(entries: [], status: "\(error)", error: ElvisError(.server, "\(error)"), next: n, total: n.total)
        }
    }

    /// "200 of 3,412 items" while pages are still to come.
    static func loadedStatus(_ loaded: Int, _ total: Int, _ next: Next?, what: String) -> String {
        if next == nil {
            if total > window { return "\(number(window)) of \(number(total)) \(what) (Elvis shows at most \(number(window)); narrow the search)" }
            return "\(number(total)) \(what)"
        }
        return "\(number(loaded)) of \(number(total)) \(what) loaded (more as you scroll)"
    }

    /// A folder (sub-folders, then its items 200 at a time) or a collection (its members, 200 at a time).
    /// alpha.154: `filter` (ElvisFilter.query) narrows the items; folders always show (they are the way around).
    func listing(_ path: String, sort: String = "filename", filter: String = "", collections: Bool = true) -> Listing {
        guard let c = client else { return Listing(entries: [], status: "Not logged in to Elvis", error: ElvisError(.notLoggedIn, "Not logged in to Elvis.")) }
        let ep = ElvisCatalog.elvisPath(path)
        do {
            if let r = ref(path), r.kind == .collection { return try members(c, r.id, path, sort, filter) }
            if ep.lowercased().hasSuffix(".collection") {
                let d = try c.search("assetPath:" + ElvisClient.quoted(ep), num: 1, fields: listFields)
                if let h = (d["hits"] as? [[String: Any]])?.first, entry(hit: h) != nil, let r = ref(path), r.kind == .collection {
                    return try members(c, r.id, path, sort, filter)
                }
                return Listing(entries: [], status: "Elvis has no collection at \(ep)", error: nil)
            }
            var out: [FileEntry] = []
            var seen: [String: Int] = [:]
            var folders = 0
            for d in try c.browse(ep) {
                let ap = ElvisClient.str(d["assetPath"])
                guard ap.hasPrefix("/") else { continue }
                let vp = ElvisCatalog.virtualPath(ap)
                let isCollection = ElvisClient.truthy(d["collection"])
                if !ElvisClient.truthy(d["directory"]) && !isCollection { continue }
                if isCollection && !collections { continue }      // alpha.154: "Search for" picked another kind
                var name = ElvisClient.str(d["name"])
                if name.isEmpty { name = Paths.lastComponent(ap) }
                if isCollection {
                    let id = ElvisClient.str(d["containerId"]).isEmpty ? ElvisClient.str(d["id"]) : ElvisClient.str(d["containerId"])
                    if ref(vp) == nil && !id.isEmpty {
                        register(vp, ElvisRef(kind: .collection, id: id, elvisPath: ap, thumbnailURL: "", previewURL: "", hasThumbnail: false,
                                              archived: false, checkedOutBy: "", memberThumbs: [], modified: 0))
                    }
                } else {
                    folders += 1
                    register(vp, ElvisRef(kind: .folder, id: "", elvisPath: ap, thumbnailURL: "", previewURL: "", hasThumbnail: false,
                                          archived: false, checkedOutBy: "", memberThumbs: [], modified: 0))
                }
                seen[vp] = out.count
                out.append(entry(name, vp, folder: true, size: -1, modified: ElvisCatalog.seconds(d["assetModified"]), created: 0))
            }
            if ep == "/" {
                return Listing(entries: out, status: "\(folders) folder\(folders == 1 ? "" : "s") in Elvis", error: nil)
            }
            let p = try page(c, query: ElvisFilter.and("folderPath:" + ElvisClient.quoted(ep), filter), sort: sort, start: 0, scope: path)
            for e in p.entries {
                // browse listed this collection already: keep the search's richer record for it
                if let i = seen[e.path] { out[i] = e; continue }
                out.append(e)
            }
            let items = ElvisCatalog.loadedStatus(min(p.total, p.next?.start ?? p.total), p.total, p.next, what: "item\(p.total == 1 ? "" : "s")")
            return Listing(entries: out, status: "\(folders) folder\(folders == 1 ? "" : "s"), " + items, error: nil, next: p.next, total: p.total)
        } catch let e as ElvisError {
            Log.shared?.warn("W-ELVIS-1 listing failed: \(e.message)")
            return Listing(entries: [], status: e.message, error: e)
        } catch {
            return Listing(entries: [], status: "\(error)", error: ElvisError(.server, "\(error)"))
        }
    }

    private func members(_ c: ElvisClient, _ id: String, _ path: String, _ sort: String, _ filter: String) throws -> Listing {
        let p = try page(c, query: ElvisFilter.and("parentContainerIds:" + ElvisClient.quoted(id), filter), sort: sort, start: 0, scope: path)
        return Listing(entries: p.entries, status: ElvisCatalog.loadedStatus(min(p.total, p.next?.start ?? p.total), p.total, p.next, what: "item\(p.total == 1 ? "" : "s") in this collection"),
                       error: nil, next: p.next, total: p.total)
    }

    // MARK: Compare Trees (alpha.155) - one Elvis folder, all of it, for a comparison

    /// One Elvis folder as a folder read: its sub-folders and all its items (every page, up to Elvis's 10,000),
    /// in name order. Collections are left out (they are not files). Read-only, like every listing.
    func folderForCompare(_ path: String, isCancelled: () -> Bool = { false }) -> FolderReadResult {
        var out = FolderReadResult()
        let first = listing(path, sort: "filename", filter: "", collections: false)
        if let e = first.error {
            out.folderError = ReadProblem(path: displayPath(path), code: 5, reason: e.message)
            return out
        }
        var entries = first.entries
        var next = first.next
        while let n = next {
            if isCancelled() { out.cancelled = true; break }
            let p = nextPage(n)
            if let e = p.error {
                out.problems.append(ReadProblem(path: displayPath(path), code: 5, reason: "Elvis stopped sending this folder: \(e.message) - the rest was not compared"))
                break
            }
            entries += p.entries
            next = p.next
        }
        for e in entries {
            if ElvisCatalog.isMoreEntry(e.path) {
                out.problems.append(ReadProblem(path: displayPath(path), code: 27, reason: "more than \(ElvisCatalog.number(ElvisCatalog.window)) items - Elvis gives only the first \(ElvisCatalog.number(ElvisCatalog.window)); the rest were not compared"))
                continue
            }
            if ref(e.path)?.kind == .collection { continue }
            out.entries.append(e)
        }
        return out
    }

    // MARK: Test on Finished Jobs (alpha.172, Goodbye Drill) - every picture below a folder, with its capture time

    struct Below {
        var entries: [FileEntry] = []
        var captured: [String: Double] = [:]        // PhotoLab's path -> Elvis's Capture Time (seconds)
        var stars: [String: Int] = [:]              // PhotoLab's path -> Elvis's Rating, where it has one
        var problem: String?                        // stopped early or more than Elvis gives: said, never silent
    }

    /// Everything below a folder (sub-folders too) or in a collection, by the read-only search, page by page.
    func allBelow(_ path: String, isCancelled: () -> Bool = { false }) -> Below {
        var out = Below()
        guard let c = client else { out.problem = "Not logged in to Elvis."; return out }
        do {
            var id = ref(path).flatMap { $0.kind == .collection ? $0.id : nil }
            let ep = ElvisCatalog.elvisPath(path)
            if id == nil, ep.lowercased().hasSuffix(".collection") {        // not seen in a list since launch
                let d = try c.search("assetPath:" + ElvisClient.quoted(ep), num: 1, fields: listFields)
                if let h = (d["hits"] as? [[String: Any]])?.first, entry(hit: h) != nil, let r = ref(path), r.kind == .collection { id = r.id }
                if id == nil { out.problem = "Elvis has no collection at \(ep)"; return out }
            }
            let q = ElvisCatalog.query(text: "", extensions: [], scope: path, collectionID: id)
            guard q != "*:*" else { out.problem = "Choose a folder in Elvis, not all of it."; return out }
            var start = 0
            while start < ElvisCatalog.window {
                if isCancelled() { out.problem = "Stopped."; break }
                let d = try c.search(q, start: start, num: min(ElvisCatalog.pageSize, ElvisCatalog.window - start), fields: listFields + ["created"], sort: "filename")
                let hits = d["hits"] as? [[String: Any]] ?? []
                for h in hits {
                    guard let e = entry(hit: h), e.kind == .file else { continue }
                    out.entries.append(e)
                    let t = ElvisCatalog.seconds(ElvisClient.value((h["metadata"] as? [String: Any])?["created"]))
                    if t > 0 { out.captured[e.path] = t }
                    if let r = ElvisClient.int((h["metadata"] as? [String: Any])?["rating"]), r != 0 { out.stars[e.path] = r }
                }
                start += hits.count
                let total = ElvisClient.int(d["totalHits"]) ?? 0
                if hits.isEmpty || start >= total { break }
                if start >= ElvisCatalog.window { out.problem = "More than \(ElvisCatalog.number(ElvisCatalog.window)) items: Elvis gives only the first ones." }
            }
        } catch let e as ElvisError {
            out.problem = e.message
        } catch {
            out.problem = "\(error)"
        }
        return out
    }

    // MARK: Search and Include subfolders (the first page; more as the view scrolls)

    /// `text` is Elvis's own query language; inside a folder it is limited to everything below it, inside a
    /// collection to its members. Empty text: everything below (Include subfolders).
    func search(_ text: String, extensions: [String], scope: String, sort: String = "filename", filter: String = "") -> Listing {
        guard let c = client else { return Listing(entries: [], status: "Not logged in to Elvis", error: ElvisError(.notLoggedIn, "Not logged in to Elvis.")) }
        let q0 = ElvisCatalog.query(text: text, extensions: extensions, scope: scope, collectionID: ref(scope).flatMap { $0.kind == .collection ? $0.id : nil })
        let q = ElvisFilter.and(q0, filter)
        do {
            let p = try page(c, query: q, sort: sort, start: 0, scope: scope)
            return Listing(entries: p.entries, status: ElvisCatalog.loadedStatus(min(p.total, p.next?.start ?? p.total), p.total, p.next, what: "found in Elvis"),
                           error: nil, next: p.next, total: p.total)
        } catch let e as ElvisError {
            return Listing(entries: [], status: e.message, error: e)
        } catch {
            return Listing(entries: [], status: "\(error)", error: ElvisError(.server, "\(error)"))
        }
    }

    // MARK: Relations (alpha.139, Elvis Tools; read-only)

    /// Elvis's query for the assets related to `id` (as Elvis Browser's Relations panel asks it).
    /// alpha.141: Elvis reads a relation query with its own parser - the bare id, first in the query (Elvis 6 query
    /// syntax); a quoted id finds nothing. So the id is never quoted, and an id that is not Elvis's own letters,
    /// digits, - and _ is refused rather than sent.
    static func relationsQuery(_ id: String) -> String? {
        let ok = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard !id.isEmpty, id.unicodeScalars.allSatisfy({ ok.contains($0) }) else { return nil }
        return "relatedTo:" + id
    }

    /// The assets related to the asset at `path` (the first 200, by name).
    func related(_ path: String) -> Listing {
        guard let c = client else { return Listing(entries: [], status: "Not logged in to Elvis", error: ElvisError(.notLoggedIn, "Not logged in to Elvis.")) }
        guard let r = ref(path), r.kind == .asset, let q = ElvisCatalog.relationsQuery(r.id) else { return Listing(entries: [], status: "Not an Elvis asset", error: nil) }
        do {
            let p = try page(c, query: q, sort: "filename", start: 0, scope: ElvisCatalog.root)
            let n = p.total
            return Listing(entries: p.entries, status: n == 0 ? "No relations" : "\(ElvisCatalog.number(n)) related asset\(n == 1 ? "" : "s")" + (p.next == nil ? "" : " (showing the first \(p.entries.count))"),
                           error: nil, next: nil, total: n)
        } catch let e as ElvisError {
            return Listing(entries: [], status: e.message, error: e)
        } catch {
            return Listing(entries: [], status: "\(error)", error: ElvisError(.server, "\(error)"))
        }
    }

    // MARK: Sherlock (alpha.149, user) - "find every version of this", as the Elvis Browser asks it

    /// Elvis's query for the assets that share a document id with this one (original, derived, referenced), its
    /// base name, its collections or its capture time. nil when the record holds none of them.
    static func sherlockQuery(_ md: [String: Any]) -> String? {
        func list(_ v: Any?) -> [String] {
            if let a = v as? [Any] { return a.map { ElvisClient.str(ElvisClient.value($0)) }.filter { !$0.isEmpty } }
            let s = ElvisClient.str(v)
            return s.isEmpty ? [] : [s]
        }
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        var ids: [String] = []
        var raw = list(md["originalDocumentId"]) + list(md["documentId"]) + list(md["derivedFromOriginalDocumentId"]) + list(md["derivedFromDocumentId"])
        raw += list(md["referencedDocumentIds"]).prefix(20)        // a short question (Elvis's web server refuses long ones)
        for v in raw {
            let parts = v.split(separator: ":").map(String.init)
            guard let last = parts.last, !last.isEmpty, last.unicodeScalars.allSatisfy({ safe.contains($0) }) else { continue }
            let t = parts.count > 1 ? "*" + last : last
            if !ids.contains(t) { ids.append(t) }
        }
        var out: [String] = []
        if !ids.isEmpty {
            let any = "(" + ids.joined(separator: " OR ") + ")"
            for f in ["originalDocumentId", "documentId", "derivedFromOriginalDocumentId", "derivedFromDocumentId", "referencedDocumentIds"] {
                out.append(f + ":" + any)
            }
        }
        let base = ElvisClient.str(md["baseName"])
        if !base.isEmpty { out.append("baseName:" + ElvisClient.quoted(base)) }
        let cols = list(md["parentContainerIds"]).filter { ElvisClient.isAssetID($0) }
        if !cols.isEmpty { out.append("id:(" + cols.joined(separator: " OR ") + ")") }
        if let c = md["created"] {
            let t = ElvisClient.str(ElvisClient.value(c)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            if !t.isEmpty && t.allSatisfy({ $0.isNumber }) { out.append("created:" + t) }
        }
        return out.isEmpty ? nil : out.joined(separator: " OR ")
    }

    static func query(text: String, extensions: [String], scope: String, collectionID: String?) -> String {
        var parts: [String] = []
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { parts.append("(" + t + ")") }
        if !extensions.isEmpty {
            parts.append("extension:(" + extensions.map { ElvisClient.escapeTerm($0.lowercased()) }.joined(separator: " OR ") + ")")
        }
        if let id = collectionID {
            parts.append("parentContainerIds:" + ElvisClient.quoted(id))
        } else {
            let ep = elvisPath(scope)
            if ep != "/" { parts.append("ancestorPaths:" + ElvisClient.quoted(ep)) }
        }
        return parts.isEmpty ? "*:*" : parts.joined(separator: " AND ")
    }

    // MARK: One asset's full record (inspector, File Info; call off the main thread)

    private var records: [String: [String: Any]] = [:]
    private var recordOrder: [String] = []

    private func recordKey(_ r: ElvisRef) -> String { return r.id + "|" + String(Int(r.modified)) }

    /// Remembered already (no request): the main thread may ask.
    func cachedRecord(_ path: String) -> [String: Any]? {
        guard let r = ref(path), !r.id.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        return records[recordKey(r)]
    }

    /// Every field Elvis has for this asset (one request; the last 400 remembered, by ID and date).
    func record(_ path: String) -> (metadata: [String: Any]?, error: String?) {
        guard let r = ref(path), r.kind == .asset || r.kind == .collection else { return (nil, nil) }
        if let m = cachedRecord(path) { return (m, nil) }
        guard let c = client else { return (nil, "Not logged in to Elvis") }
        do {
            let d = try c.search("id:" + ElvisClient.escapeTerm(r.id), num: 1, fields: nil)
            guard let h = (d["hits"] as? [[String: Any]])?.first else { return (nil, "Elvis has no asset with this ID any more") }
            let md = h["metadata"] as? [String: Any] ?? [:]
            remember(r, md)
            return (md, nil)
        } catch {
            return (nil, "\(error)")
        }
    }

    private func remember(_ r: ElvisRef, _ md: [String: Any]) {
        let k = recordKey(r)
        lock.lock()
        if records[k] == nil { recordOrder.append(k) }
        records[k] = md
        while recordOrder.count > 2000 { records[recordOrder.removeFirst()] = nil }
        lock.unlock()
    }

    /// alpha.138 (print): the full records of many assets, 50 per request (id:(a OR b ...)); those already
    /// remembered are not asked again. nil when all came, else what went wrong.
    func fetchRecords(_ paths: [String], cancelled: () -> Bool = { false }) -> String? {
        var byID: [String: ElvisRef] = [:]
        for p in paths {
            guard let r = ref(p), r.kind == .asset || r.kind == .collection, !r.id.isEmpty, cachedRecord(p) == nil else { continue }
            byID[r.id] = r
        }
        if byID.isEmpty { return nil }
        guard let c = client else { return "Not logged in to Elvis" }
        let ids = Array(byID.keys).sorted()
        var i = 0
        while i < ids.count {
            if cancelled() { return "Stopped" }
            let part = Array(ids[i..<min(i + 50, ids.count)])
            i += part.count
            do {
                let d = try c.search("id:(" + part.map { ElvisClient.escapeTerm($0) }.joined(separator: " OR ") + ")", num: part.count, fields: nil)
                for h in d["hits"] as? [[String: Any]] ?? [] {
                    let id = ElvisClient.str(h["id"])
                    if let r = byID[id] { remember(r, h["metadata"] as? [String: Any] ?? [:]) }
                }
            } catch {
                return "\(error)"
            }
        }
        return nil
    }

    /// alpha.136 File Info: the Elvis record as the file's own tags (each field under the ExifTool names Elvis
    /// maps it to, "XMP-dc:Description" ...), so a File Info preset's {variables} fill in as for a file on a
    /// drive. Fields Elvis doesn't keep in files, or doesn't have, leave their variables empty.
    static func templateRecord(_ md: [String: Any], fields: [ElvisField]) -> [String: Any] {
        var rec: [String: Any] = [:]
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy:MM:dd HH:mm:ss"
        for f in fields {
            guard let tags = f.tags, !tags.isEmpty, let raw = md[f.name] else { continue }
            let value: Any
            if let list = raw as? [Any] {
                let items = list.map { ElvisClient.display($0) }.filter { !$0.isEmpty }
                if items.isEmpty { continue }
                value = items
            } else if f.datatype.lowercased().hasPrefix("date") {
                guard let ms = ElvisClient.double(raw), ms > 0 else { continue }
                value = stamp.string(from: Date(timeIntervalSince1970: ms > 100_000_000_000 ? ms / 1000 : ms))
            } else {
                let v = ElvisClient.str(raw)
                if v.isEmpty { continue }
                value = v
            }
            for t in tags where !t.contains("/") && !t.lowercased().hasPrefix("xmlpath:") && !t.lowercased().hasPrefix("xmpmeta:") {
                if rec[t] == nil { rec[t] = value }
            }
        }
        return rec
    }

    func details(_ path: String) -> [MetaSection] {
        guard let r = ref(path), r.kind == .asset || r.kind == .collection else { return [] }
        var top = MetaSection("Elvis")
        top.add("Elvis path", r.elvisPath)
        top.add("Elvis ID", r.id)
        let a = archivedField
        if !a.isEmpty { top.add("Archived (on tape)", r.archived ? "Yes - only thumbnails and previews can be shown" : "No") }
        top.add("Checked out by", r.checkedOutBy)
        let got = record(path)
        guard let md = got.metadata else { top.add("Metadata", got.error ?? "Not available"); return [top] }
        top.add("Fields marked *", "Elvis also writes them into the file itself")
        var sections: [MetaSection] = [top]
        var used = Set<String>(["textContent"])
        var byCategory: [String: Int] = [:]
        func add(_ cat: String, _ label: String, _ value: String) {
            let title = cat.isEmpty ? "Other" : cat
            if let i = byCategory[title] { sections[i].add(label, value); return }
            var s = MetaSection(title)
            s.add(label, value)
            if s.rows.isEmpty { return }
            byCategory[title] = sections.count
            sections.append(s)
        }
        func text(_ v: Any?) -> String {
            let t = ElvisClient.display(v)
            return t.count > 1000 ? String(t.prefix(1000)) + "\u{2026}" : t
        }
        for f in fields {
            used.insert(f.name)
            guard let v = md[f.name] else { continue }
            let t = text(v)
            if t.isEmpty { continue }
            add(f.category, (f.fileFields ? "* " : "") + f.name, t)
        }
        for k in md.keys.sorted() where !used.contains(k) {
            let t = text(md[k])
            if !t.isEmpty { add("Other", k, t) }
        }
        return sections
    }

    // MARK: The Elvis Metadata window's rows (alpha.138)

    struct MetaRow: Equatable {
        let category: String
        let name: String
        let value: String
        let fileFields: Bool
        let editable: Bool
    }

    /// The rows shown: fields in the definitions' order (grouped by category), then fields Elvis sent that the
    /// definitions don't list. textContent is left out (a document's whole text).
    static func metaRows(_ md: [String: Any], fields: [ElvisField], showEmpty: Bool, find: String) -> [MetaRow] {
        var out: [MetaRow] = []
        var used = Set<String>(["textContent"])
        let q = find.trimmingCharacters(in: .whitespaces).lowercased()
        func text(_ v: Any?) -> String {
            let t = ElvisClient.display(v)
            return t.count > 2000 ? String(t.prefix(2000)) + "\u{2026}" : t
        }
        func keep(_ r: MetaRow) -> Bool {
            if r.value.isEmpty && !showEmpty { return false }
            return q.isEmpty || r.name.lowercased().contains(q) || r.value.lowercased().contains(q)
        }
        // categories in the order they first appear
        var order: [String] = []
        var byCat: [String: [ElvisField]] = [:]
        for f in fields {
            if byCat[f.category] == nil { order.append(f.category) }
            byCat[f.category, default: []].append(f)
        }
        for c in order {
            for f in byCat[c] ?? [] {
                used.insert(f.name)
                let r = MetaRow(category: c, name: f.name, value: text(md[f.name]), fileFields: f.fileFields, editable: f.editable)
                if keep(r) { out.append(r) }
            }
        }
        for k in md.keys.sorted() where !used.contains(k) {
            let r = MetaRow(category: "", name: k, value: text(md[k]), fileFields: false, editable: false)
            if keep(r) { out.append(r) }
        }
        return out
    }
}

// MARK: - The Elvis bar's filters (alpha.154, user: the Elvis Browser's top bar)

/// "Search for" (a kind of asset), the stars and No Vault - added to every question a pane asks Elvis
/// (folder, collection, Subfolders, search, Sherlock). Read-only: it only narrows what Elvis sends.
struct ElvisFilter: Equatable {
    /// The Elvis Browser's "Search for" list (its lab-only entries left out).
    static let kinds: [(title: String, query: String)] = [
        ("All assets", ""),
        ("Images", "assetDomain:image"),
        ("PDFs", "assetDomain:pdf"),
        ("Collections", "assetDomain:container"),
        ("PSDs", "extension:(psd OR psb)"),
        ("JPGs", "extension:(jpg OR jpeg)"),
        ("PNGs", "extension:png"),
    ]
    var kind = 0
    /// 1-5: that many stars or more (`exactStars`: exactly that many); 0: any.
    var stars = 0
    var exactStars = false
    var noVault = false

    /// Elvis's words for it; "" when it narrows nothing. `vault`: the Elvis folder No Vault leaves out
    /// (Settings > Elvis; empty: No Vault does nothing).
    func query(vault: String) -> String {
        var parts: [String] = []
        if kind > 0 && kind < ElvisFilter.kinds.count { parts.append(ElvisFilter.kinds[kind].query) }
        if stars > 0 && stars <= 5 { parts.append(exactStars ? "rating:\(stars)" : "rating:[\(stars) TO 5]") }
        let v = vault.trimmingCharacters(in: .whitespaces)
        if noVault && v.hasPrefix("/") && v.count > 1 {
            parts.append("NOT ancestorPaths:" + ElvisClient.quoted(v.hasSuffix("/") ? String(v.dropLast()) : v))
        }
        return parts.joined(separator: " AND ")
    }

    /// Collections from the folder walk show only for All assets and Collections.
    var showsCollections: Bool { return kind == 0 || kind == 3 }

    /// `base` narrowed by `filter` (either may be empty).
    static func and(_ base: String, _ filter: String) -> String {
        if filter.isEmpty { return base }
        if base.isEmpty || base == "*:*" { return filter.hasPrefix("NOT ") ? "*:* AND " + filter : filter }
        return "(" + base + ") AND " + filter
    }
}
