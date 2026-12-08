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
// never requested in this release. Elvis returns at most 10,000 hits for one query: past that, a last item
// says how many more there are.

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
            var name = String(part)
            if name.lowercased().hasSuffix(".collection") { name = String(name.dropLast(".collection".count)) }
            out.append((name, ElvisCatalog.virtualPath(acc)))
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

    // MARK: Listings (call off the main thread)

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
        if isCollection && name.lowercased().hasSuffix(".collection") { name = String(name.dropLast(".collection".count)) }
        let path = ElvisCatalog.virtualPath(ap)
        let a = archivedField
        let thumbs = (h["thumbnailHits"] as? [[String: Any]] ?? []).map { ElvisClient.str($0["thumbnailUrl"]) }.filter { !$0.isEmpty }
        register(path, ElvisRef(kind: isCollection ? .collection : .asset, id: id, elvisPath: ap,
                                thumbnailURL: ElvisClient.str(h["thumbnailUrl"]), previewURL: ElvisClient.str(h["previewUrl"]),
                                hasThumbnail: ElvisClient.str(md["thumbnailState"]).lowercased() == "yes",
                                archived: !a.isEmpty && ElvisCatalog.isArchivedValue(md[a]),
                                checkedOutBy: ElvisClient.str(md["checkedOutBy"]),
                                memberThumbs: Array(thumbs.prefix(4))))
        let size = Int64(ElvisClient.double(md["fileSize"]) ?? 0)
        let mod = ElvisCatalog.seconds(md["assetModified"])
        return entry(name, path, folder: isCollection, size: size, modified: mod, created: ElvisCatalog.seconds(md["assetCreated"]) )
    }

    /// The last item when Elvis can't give everything ("N more items can't be shown by Elvis").
    func moreEntry(in folder: String, count: Int) -> FileEntry {
        let path = ElvisCatalog.virtualPath(ElvisCatalog.elvisPath(folder)) + "/.photolab-more"
        register(path, ElvisRef(kind: .more, id: "", elvisPath: "", thumbnailURL: "", previewURL: "", hasThumbnail: false,
                                archived: false, checkedOutBy: "", memberThumbs: []))
        let f = NumberFormatter()
        f.numberStyle = .decimal
        let n = f.string(from: NSNumber(value: count)) ?? "\(count)"
        return FileEntry(name: "\(n) more item\(count == 1 ? "" : "s") can't be shown by Elvis", path: path, kind: .other, size: -1,
                         modified: 0, created: 0, isHidden: false, linkToDirectory: false, device: 0, inode: 0, permissions: 0o444)
    }

    static func isMoreEntry(_ path: String) -> Bool { return isElvis(path) && path.hasSuffix("/.photolab-more") }

    /// Every hit of one query, page by page, up to Elvis's 10,000. Returns the hits and Elvis's total.
    func allHits(_ c: ElvisClient, _ q: String, cancelled: () -> Bool = { false }) throws -> (hits: [[String: Any]], total: Int) {
        var hits: [[String: Any]] = []
        var total = 0
        var start = 0
        let fields = listFields
        while start < ElvisCatalog.window {
            if cancelled() { break }
            let num = min(ElvisCatalog.page, ElvisCatalog.window - start)
            let d = try c.search(q, start: start, num: num, fields: fields, sort: "assetCreated-asc")
            total = ElvisClient.int(d["totalHits"]) ?? total
            let part = d["hits"] as? [[String: Any]] ?? []
            hits += part
            start += part.count
            if part.isEmpty || part.count < num || start >= total { break }
        }
        return (hits, max(total, hits.count))
    }

    struct Listing {
        var entries: [FileEntry]
        var status: String
        var error: ElvisError?
    }

    func listing(_ path: String) -> Listing {
        guard let c = client else { return Listing(entries: [], status: "Not logged in to Elvis", error: ElvisError(.notLoggedIn, "Not logged in to Elvis.")) }
        let ep = ElvisCatalog.elvisPath(path)
        do {
            // A collection: its members (wherever they live).
            if let r = ref(path), r.kind == .collection {
                return try members(c, r.id, path)
            }
            if ep.lowercased().hasSuffix(".collection") {
                let d = try c.search("assetPath:" + ElvisClient.quoted(ep), num: 1, fields: listFields)
                if let h = (d["hits"] as? [[String: Any]])?.first, entry(hit: h) != nil, let r = ref(path), r.kind == .collection {
                    return try members(c, r.id, path)
                }
                return Listing(entries: [], status: "Elvis has no collection at \(ep)", error: nil)
            }
            // A folder: sub-folders (browse) and the items directly in it (search).
            var out: [FileEntry] = []
            var seen = Set<String>()
            var folders = 0
            for d in try c.browse(ep) {
                let ap = ElvisClient.str(d["assetPath"])
                guard ap.hasPrefix("/") else { continue }
                let vp = ElvisCatalog.virtualPath(ap)
                let isCollection = ElvisClient.truthy(d["collection"])
                if !ElvisClient.truthy(d["directory"]) && !isCollection { continue }
                var name = ElvisClient.str(d["name"])
                if name.isEmpty { name = Paths.lastComponent(ap) }
                if isCollection {
                    let id = ElvisClient.str(d["containerId"]).isEmpty ? ElvisClient.str(d["id"]) : ElvisClient.str(d["containerId"])
                    if name.lowercased().hasSuffix(".collection") { name = String(name.dropLast(".collection".count)) }
                    if ref(vp) == nil && !id.isEmpty {
                        register(vp, ElvisRef(kind: .collection, id: id, elvisPath: ap, thumbnailURL: "", previewURL: "", hasThumbnail: false,
                                              archived: false, checkedOutBy: "", memberThumbs: []))
                    }
                } else {
                    folders += 1
                    register(vp, ElvisRef(kind: .folder, id: "", elvisPath: ap, thumbnailURL: "", previewURL: "", hasThumbnail: false,
                                          archived: false, checkedOutBy: "", memberThumbs: []))
                }
                seen.insert(vp)
                out.append(entry(name, vp, folder: true, size: -1, modified: ElvisCatalog.seconds(d["assetModified"]), created: 0))
            }
            var items = 0
            var total = 0
            if ep != "/" {
                let r = try allHits(c, "folderPath:" + ElvisClient.quoted(ep))
                total = r.total
                for h in r.hits {
                    guard let e = entry(hit: h) else { continue }
                    if seen.contains(e.path) {
                        // browse listed this collection already: keep the search's richer record for it
                        if let i = out.firstIndex(where: { $0.path == e.path }) { out[i] = e }
                        continue
                    }
                    seen.insert(e.path)
                    out.append(e)
                    items += 1
                }
                if total > r.hits.count { out.append(moreEntry(in: path, count: total - r.hits.count)) }
            }
            var status = "\(folders) folder\(folders == 1 ? "" : "s"), \(items) item\(items == 1 ? "" : "s") in Elvis"
            if total > ElvisCatalog.window { status += " (Elvis shows the first \(ElvisCatalog.window); \(total) in all)" }
            return Listing(entries: out, status: status, error: nil)
        } catch let e as ElvisError {
            Log.shared?.warn("W-ELVIS-1 listing failed: \(e.message)")
            return Listing(entries: [], status: e.message, error: e)
        } catch {
            return Listing(entries: [], status: "\(error)", error: ElvisError(.server, "\(error)"))
        }
    }

    private func members(_ c: ElvisClient, _ id: String, _ path: String) throws -> Listing {
        let r = try allHits(c, "parentContainerIds:" + ElvisClient.quoted(id))
        var out = r.hits.compactMap { entry(hit: $0) }
        if r.total > r.hits.count { out.append(moreEntry(in: path, count: r.total - r.hits.count)) }
        return Listing(entries: out, status: "\(r.hits.count) item\(r.hits.count == 1 ? "" : "s") in this collection", error: nil)
    }

    // MARK: Search (the pane's search field in Elvis)

    /// `text` is Elvis's own query language; inside a folder it is limited to everything below it, inside a
    /// collection to its members.
    func search(_ text: String, extensions: [String], scope: String, cancelled: () -> Bool = { false }) -> Listing {
        guard let c = client else { return Listing(entries: [], status: "Not logged in to Elvis", error: ElvisError(.notLoggedIn, "Not logged in to Elvis.")) }
        let q = ElvisCatalog.query(text: text, extensions: extensions, scope: scope, collectionID: ref(scope).flatMap { $0.kind == .collection ? $0.id : nil })
        do {
            let r = try allHits(c, q, cancelled: cancelled)
            var out = r.hits.compactMap { entry(hit: $0) }
            if r.total > r.hits.count { out.append(moreEntry(in: scope, count: r.total - r.hits.count)) }
            return Listing(entries: out, status: "\(r.total) found in Elvis", error: nil)
        } catch let e as ElvisError {
            return Listing(entries: [], status: e.message, error: e)
        } catch {
            return Listing(entries: [], status: "\(error)", error: ElvisError(.server, "\(error)"))
        }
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

    // MARK: One asset's metadata (the inspector; call off the main thread)

    func details(_ path: String) -> [MetaSection] {
        guard let r = ref(path), r.kind == .asset || r.kind == .collection else { return [] }
        var top = MetaSection("Elvis")
        top.add("Elvis path", r.elvisPath)
        top.add("Elvis ID", r.id)
        let a = archivedField
        if !a.isEmpty { top.add("Archived (on tape)", r.archived ? "Yes - only thumbnails and previews can be shown" : "No") }
        top.add("Checked out by", r.checkedOutBy)
        guard let c = client else { top.add("Metadata", "Not logged in to Elvis"); return [top] }
        let md: [String: Any]
        do {
            let d = try c.search("id:" + ElvisClient.escapeTerm(r.id), num: 1, fields: nil)
            guard let h = (d["hits"] as? [[String: Any]])?.first else { top.add("Metadata", "Elvis has no asset with this ID any more"); return [top] }
            md = h["metadata"] as? [String: Any] ?? [:]
        } catch {
            top.add("Metadata", "\(error)")
            return [top]
        }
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
}
