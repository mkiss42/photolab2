// ElvisTransferPlan.swift
// 1.0.0-alpha.141 (user, Decision Log 2026-12-08 "Elvis transfers"): what an upload to Elvis or a download from
// it will do, worked out before anything is sent - the confirmation dialog shows it, and only what it lists is
// done. No file is changed here and nothing is sent; the App runs the plan (ElvisTransfer.swift).
//
// Upload rules (user):
//   - an XMP sidecar is uploaded only when it is dragged on its own (every dragged item an XMP); in a folder or
//     among other files it stays behind;
//   - hidden files (.DS_Store, PhotoLab's working files ...) and links stay behind;
//   - a RAW whose sidecar is newer than it and holds XMP values the RAW doesn't: the sidecar is embedded into the
//     RAW on the drive first (FileOperations.embedSidecars, checked), then the RAW goes up - the drive and Elvis
//     hold the same file;
//   - nothing is uploaded over an asset that is in Elvis (it is skipped and listed);
//   - a file that came from Elvis (it carries its Elvis ID) is listed; it goes up only if the user ticks it.
// Download rules: only assets; archived ones are never asked for (listed: "restore it first"); a name taken in
// the folder is listed and skipped unless the user ticks "with a number".

import Foundation

struct ElvisUploadPlan {
    struct Node {
        let name: String
        let isDir: Bool
        let isLink: Bool
        let size: Int64
        let modified: Double
        init(name: String, isDir: Bool, isLink: Bool = false, size: Int64 = 0, modified: Double = 0) {
            self.name = name; self.isDir = isDir; self.isLink = isLink; self.size = size; self.modified = modified
        }
    }
    struct Item {
        let local: String
        let assetPath: String
        let size: Int64
        let sidecar: String?
    }

    var items: [Item] = []
    /// Elvis folders to make, parents first.
    var folders: [String] = []
    var sidecarsLeftOut: [String] = []
    var hiddenLeftOut = 0
    var linksLeftOut: [String] = []
    var unreadable: [String] = []
    /// Two dropped files with one name for one Elvis folder: the later ones.
    var sameNameLeftOut: [String] = []
    var totalBytes: Int64 { return items.reduce(Int64(0)) { $0 + $1.size } }

    /// alpha.155 (Compare Trees: upload the missing ones): plans for several Elvis folders as one upload.
    static func merged(_ plans: [ElvisUploadPlan]) -> ElvisUploadPlan {
        var m = ElvisUploadPlan()
        for p in plans {
            m.items += p.items
            for f in p.folders where !m.folders.contains(f) { m.folders.append(f) }
            m.sidecarsLeftOut += p.sidecarsLeftOut
            m.hiddenLeftOut += p.hiddenLeftOut
            m.linksLeftOut += p.linksLeftOut
            m.unreadable += p.unreadable
            m.sameNameLeftOut += p.sameNameLeftOut
        }
        return m
    }

    static func join(_ dir: String, _ name: String) -> String { return dir == "/" ? "/" + name : dir + "/" + name }

    /// `dragged`: what was dropped (local paths); `children`: a local folder's contents (nil: can't be read);
    /// `sidecarFor`: a RAW's XMP sidecar, if it has one.
    static func make(dragged: [(path: String, node: Node)], into elvisDir: String,
                     children: (String) -> [Node]?, sidecarFor: (String) -> String?) -> ElvisUploadPlan {
        var plan = ElvisUploadPlan()
        let onlySidecars = !dragged.isEmpty && dragged.allSatisfy { !$0.node.isDir && PhotoFormats.isSidecar($0.node.name) }
        var taken = Set<String>()
        var folderSeen = Set<String>()
        func addFile(_ local: String, _ n: Node, _ dir: String, explicit: Bool) {
            if n.name.hasPrefix(".") { plan.hiddenLeftOut += 1; return }
            if n.isLink { plan.linksLeftOut.append(local); return }
            if PhotoFormats.isSidecar(n.name) && !(explicit && onlySidecars) { plan.sidecarsLeftOut.append(local); return }
            let ap = join(dir, n.name)
            guard taken.insert(ap.lowercased()).inserted else { plan.sameNameLeftOut.append(local); return }
            let sc = PhotoFormats.isRaw(n.name) ? sidecarFor(local) : nil
            plan.items.append(Item(local: local, assetPath: ap, size: n.size, sidecar: sc))
        }
        func addFolder(_ local: String, _ name: String, _ dir: String, depth: Int) {
            let ep = join(dir, name)
            if folderSeen.insert(ep.lowercased()).inserted { plan.folders.append(ep) }
            guard depth < 64, let kids = children(local) else { plan.unreadable.append(local); return }
            for k in kids.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                let lp = Paths.join(local, k.name)
                if k.isDir && !k.isLink {
                    if k.name.hasPrefix(".") { plan.hiddenLeftOut += 1; continue }
                    addFolder(lp, k.name, ep, depth: depth + 1)
                } else {
                    addFile(lp, k, ep, explicit: false)
                }
            }
        }
        for d in dragged {
            if d.node.isDir && !d.node.isLink {
                if d.node.name.hasPrefix(".") { plan.hiddenLeftOut += 1; continue }
                addFolder(d.path, d.node.name, elvisDir, depth: 0)
            } else {
                addFile(d.path, d.node, elvisDir, explicit: true)
            }
        }
        return plan
    }

    /// Takes out the items whose Elvis path is taken (`existing`: lower-cased asset paths); returns them.
    mutating func takeOut(existing: Set<String>) -> [Item] {
        let out = items.filter { existing.contains($0.assetPath.lowercased()) }
        items = items.filter { !existing.contains($0.assetPath.lowercased()) }
        return out
    }

    /// Takes out the items with these local paths; returns them.
    mutating func takeOut(locals: Set<String>) -> [Item] {
        let out = items.filter { locals.contains($0.local) }
        items = items.filter { !locals.contains($0.local) }
        return out
    }

    // MARK: Sidecars

    /// XMP values that don't count when a sidecar is compared with what its RAW holds (they change on every save).
    static let ignoredXMP: Set<String> = ["XMP-x:XMPToolkit", "XMP-xmp:MetadataDate", "XMP-xmpMM:InstanceID", "XMP-xmpMM:DocumentID",
                                          "XMP-xmpMM:OriginalDocumentID", "XMP-xmpMM:PreservedFileName"]

    /// The sidecar is newer than its RAW and holds an XMP value the RAW doesn't (or a different one): it is
    /// embedded into the RAW on the drive before the upload.
    static func sidecarNeedsEmbedding(raw: [String: Any], sidecar: [String: Any], sidecarNewer: Bool) -> Bool {
        guard sidecarNewer else { return false }
        for (k, v) in sidecar where k.hasPrefix("XMP") && !ignoredXMP.contains(k) && !k.hasPrefix("XMP-xmpMM:History") {
            guard let r = raw[k], (r as AnyObject).isEqual(v) else { return true }
        }
        return false
    }

    /// The ExifTool tag Elvis writes its asset id into (from the field definitions' "id" field; WoodWing's
    /// standard one otherwise).
    static func elvisIDTag(_ fields: [ElvisField]) -> String {
        let tags = fields.first { $0.name == "id" }?.tags ?? []
        return tags.first { $0.hasPrefix("XMP-") } ?? "XMP-elvis:ElvisID"
    }
}

struct ElvisDownloadPlan {
    struct Source {
        let path: String
        let id: String
        let name: String
        let size: Int64
        let archived: Bool
        let isAsset: Bool
    }
    var items: [Source] = []
    var archived: [Source] = []
    /// The name is in the folder already (or twice in the selection).
    var taken: [Source] = []
    var notAssets = 0
    var totalBytes: Int64 { return items.reduce(Int64(0)) { $0 + $1.size } }

    /// `existingNames`: the destination folder's names, lower-cased.
    static func make(_ sources: [Source], existingNames: Set<String>) -> ElvisDownloadPlan {
        var plan = ElvisDownloadPlan()
        var names = existingNames
        for s in sources {
            if !s.isAsset || s.id.isEmpty { plan.notAssets += 1; continue }
            if s.archived { plan.archived.append(s); continue }
            if !names.insert(s.name.lowercased()).inserted { plan.taken.append(s); continue }
            plan.items.append(s)
        }
        return plan
    }
}

extension ElvisCatalog {
    /// Which of these Elvis asset paths are taken (asked 50 at a time; lower-cased).
    /// alpha.145: a search goes out in the request's address, and Elvis's web server refuses a long one (HTTP 431,
    /// "Request Header Fields Too Large" - 50 long paths did it). So a question holds at most `maxCount` items and
    /// about `maxChars` characters of them (an item longer than that goes alone).
    static func queryChunks(_ items: [String], maxChars: Int = 1500, maxCount: Int = 50) -> [[String]] {
        var out: [[String]] = []
        var cur: [String] = []
        var len = 0
        for it in items {
            let n = it.utf8.count + 6
            if !cur.isEmpty && (cur.count >= maxCount || len + n > maxChars) { out.append(cur); cur = []; len = 0 }
            cur.append(it)
            len += n
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    func existingAssetPaths(_ paths: [String]) throws -> Set<String> {
        guard let c = client else { throw ElvisError(.notLoggedIn, "Not logged in to Elvis.") }
        var out = Set<String>()
        for chunk in ElvisCatalog.queryChunks(Array(Set(paths)).sorted()) {
            let q = "assetPath:(" + chunk.map { ElvisClient.quoted($0) }.joined(separator: " OR ") + ")"
            let d = try c.search(q, start: 0, num: chunk.count * 2, fields: ["assetPath"])
            for h in d["hits"] as? [[String: Any]] ?? [] {
                out.insert(ElvisClient.str((h["metadata"] as? [String: Any])?["assetPath"]).lowercased())
            }
        }
        return out
    }

    /// A download source for each Elvis path, from fresh records (one request per 50).
    func downloadSources(_ paths: [String]) -> (sources: [ElvisDownloadPlan.Source], error: String?) {
        let err = fetchRecords(paths)
        var out: [ElvisDownloadPlan.Source] = []
        for p in paths {
            guard let r = ref(p) else { continue }
            let md = cachedRecord(p) ?? [:]
            var name = ElvisClient.str(md["filename"])
            if name.isEmpty { name = Paths.lastComponent(r.elvisPath) }
            let size = Int64(ElvisClient.int(md["fileSize"]) ?? 0)
            let arch = archivedField.isEmpty ? true : (md.isEmpty ? r.archived : ElvisCatalog.isArchivedValue(md[archivedField]))
            out.append(ElvisDownloadPlan.Source(path: p, id: r.id, name: name, size: size, archived: arch, isAsset: r.kind == .asset))
        }
        return (out, err)
    }
}
