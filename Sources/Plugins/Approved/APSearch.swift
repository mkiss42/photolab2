// APSearch.swift - Approved plugin: finding a shot (the app's search.py). Elvis (its folders in Settings), PhotoLab's
// Archives (Find Anything's indexes: instant, also for drives that are slow to walk), this Mac and the checked drives,
// all at once, each on its own thread; folders are listed by PhotoLab (host.files.find: its fast lister, one request
// per folder even on a share). Then copies are compared: same size -> SHA-256 before anything is called identical.
// Read-only.

import Foundation

final class APSource {
    let key: String, label: String
    private let l = NSLock()
    private var _state = "queued", _found = 0, _scanned = 0, _error: String? = nil, _note = ""
    init(_ key: String, _ label: String) { self.key = key; self.label = label }
    var state: String { get { l.lock(); defer { l.unlock() }; return _state } set { l.lock(); _state = newValue; l.unlock() } }
    var found: Int { get { l.lock(); defer { l.unlock() }; return _found } set { l.lock(); _found = newValue; l.unlock() } }
    var scanned: Int { get { l.lock(); defer { l.unlock() }; return _scanned } set { l.lock(); _scanned = newValue; l.unlock() } }
    var error: String? { get { l.lock(); defer { l.unlock() }; return _error } set { l.lock(); _error = newValue; l.unlock() } }
    var note: String { get { l.lock(); defer { l.unlock() }; return _note } set { l.lock(); _note = newValue; l.unlock() } }
    var view: J {
        return ["key": key, "label": label, "state": state, "found": found, "scanned": scanned, "error": AP.orNull(error), "note": note]
    }
}

final class APSearchJob {
    static let skipNames = [".trashes", ".trash", ".spotlight-v100", ".fseventsd", ".temporaryitems", ".documentrevisions-v100",
                            "node_modules", ".git", "$recycle.bin", "system volume information", "caches", "cache"]

    let id = AP.newID("S")
    let shot: String
    let types: [String]
    let drives: [J]
    let localRoots: [String], localExcludes: [String], skipPaths: [String]
    let elvisRoots: [String]
    let archives: Bool
    let services: APServices
    let elvis: () -> APElvis?
    var elvisProblem: () -> String? = { nil }

    private let lock = NSLock()
    private(set) var results: [J] = []
    private var seen = Set<String>()
    var sources: [APSource] = []
    private let flags = APLocked<(Bool, Bool, String)>((false, false, "searching"))
    var cancel: Bool { get { return flags.value.0 } set { var f = flags.value; f.0 = newValue; flags.value = f } }
    var done: Bool { get { return flags.value.1 } set { var f = flags.value; f.1 = newValue; flags.value = f } }
    var stage: String { get { return flags.value.2 } set { var f = flags.value; f.2 = newValue; flags.value = f } }
    var compare: J = ["done": 0, "total": 0]

    init(shot: String, types: [String], drives: [J], localRoots: [String], localExcludes: [String], skipPaths: [String],
         elvisRoots: [String], archives: Bool, services: APServices, elvis: @escaping () -> APElvis?) {
        self.shot = AP.strip(shot); self.types = types.map { $0.lowercased() }; self.drives = drives
        self.localRoots = localRoots; self.localExcludes = localExcludes; self.skipPaths = skipPaths.filter { !$0.isEmpty }
        self.elvisRoots = elvisRoots; self.archives = archives; self.services = services; self.elvis = elvis
    }

    func start() {
        sources = [APSource("elvis", "Elvis")]
        if archives { sources.append(APSource("archives", "Archives")) }
        if !localRoots.isEmpty { sources.append(APSource("local", "This Mac")) }
        for d in drives {
            let p = AP.str(d["path"]), sub = AP.str(d["scan_root"])
            let label = AP.str(d["name"]) + (sub.isEmpty ? "" : " \u{203A} " + String(sub.dropFirst(p.count + 1)))
            sources.append(APSource("drive:" + p, label))
        }
        Thread.detachNewThread { [weak self] in self?.run() }
    }

    private func run() {
        let g = DispatchGroup()
        for s in sources {
            g.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                self.guardRun(s)
                g.leave()
            }
        }
        g.wait()
        stage = "comparing"
        compareCopies()
        stage = cancel ? "cancelled" : "done"
        done = true
    }

    private func guardRun(_ s: APSource) {
        s.state = "running"
        do {
            switch s.key {
            case "elvis": try searchElvis(s)
            case "archives": searchArchives(s)
            case "local": try scan(s, localRoots, label: "This Mac", isLocal: true)
            default:
                let p = String(s.key.dropFirst(6))
                let d = drives.first { AP.str($0["path"]) == p } ?? [:]
                let root = AP.str(d["scan_root"]).isEmpty ? p : AP.str(d["scan_root"])
                try scan(s, [root], label: s.label, isLocal: false)
            }
            if s.state == "running" { s.state = cancel ? "cancelled" : "done" }
        } catch {
            s.state = "error"
            s.error = "\(error)"
        }
    }

    private func add(_ s: APSource, _ a: J) {
        lock.lock(); defer { lock.unlock() }
        let id = AP.str(a["id"])
        guard seen.insert(id).inserted else { return }
        results.append(a)
        s.found += 1
    }

    // MARK: local drives (PhotoLab lists the folders)

    private func scan(_ s: APSource, _ roots: [String], label: String, isLocal: Bool) throws {
        for r in roots where !AP.isDir(r) { throw APError("\(r) isn't available (not mounted?)") }
        var skip = skipPaths
        if isLocal { skip += localExcludes }
        let r = services.find(roots, contains: shot, types: types, skip: skip, skipNames: APSearchJob.skipNames,
                              progress: { scanned, _ in s.scanned = scanned }, cancelled: { [weak self] in self?.cancel ?? true })
        if let e = r["error"] as? String { throw APError(e) }
        s.scanned = AP.int(r["scanned"]) ?? s.scanned
        for it in r["items"] as? [J] ?? [] {
            if let a = APSearchJob.localAsset(AP.str(it["path"]), label) { add(s, a) }
        }
        if AP.truthy(r["limited"]) { s.note = "stopped at 5000 matches: use a longer shot number" }
    }

    static func localAsset(_ path: String, _ label: String) -> J? {
        guard let i = AP.lstat(path), i.isFile else { return nil }
        let name = AP.base(path)
        let rp = AP.realPath(path)
        return ["id": "L:" + String(AP.sha1Short(rp).prefix(14)), "source": "local", "source_label": label, "name": name, "path": path,
                "dir": AP.dir(path), "type": APNames.kind(name), "size": NSNumber(value: i.size), "mtime": i.mtime, "btime": i.btime,
                "owner": AP.owner(i.uid), "dev": NSNumber(value: i.dev), "ino": NSNumber(value: i.ino),
                "already_approved": APNames.hasApprovalSuffix(name), "status": "unprocessed", "loc_state": "not_processed"]
    }

    // MARK: Archives (alpha.132)

    private func searchArchives(_ s: APSource) {
        let r = services.archivesFind(shot, types: types)
        if let e = r["error"] as? String { s.state = "skipped"; s.error = e; return }
        if (AP.int(r["indexes"]) ?? 0) == 0 { s.state = "skipped"; s.error = "No Find Anything indexes in PhotoLab's Archives."; return }
        var offline: [String: Int] = [:]
        let skip = skipPaths
        for it in r["items"] as? [J] ?? [] {
            s.scanned += 1
            let p = AP.str(it["path"])
            if p.isEmpty { offline[AP.str(it["index"]), default: 0] += 1; continue }
            if skip.contains(where: { AP.isInside(p, $0) }) { continue }
            if let a = APSearchJob.localAsset(p, "Archives: " + AP.str(it["index"])) { add(s, a) }
        }
        if !offline.isEmpty {
            s.note = "also indexed on drives not connected here: " + offline.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value))" }.joined(separator: ", ")
        }
    }

    // MARK: Elvis

    private func searchElvis(_ s: APSource) throws {
        guard let c = elvis() else { s.state = "skipped"; s.error = elvisProblem() ?? "Elvis isn't set up (Settings)."; return }
        if elvisRoots.isEmpty { s.state = "skipped"; s.error = "No Elvis folders to search. Add them in Settings (Elvis \u{2014} 2)."; return }
        let hits = try c.findShot(shot, roots: elvisRoots, cancelled: { [weak self] in self?.cancel ?? true },
                                  onFolder: { path, i, n in s.note = "searching \(path) (\(i + 1) of \(n))" })
        s.note = ""
        for h in hits {
            let a = APSearchJob.elvisAsset(h)
            if types.contains(AP.str(a["type"])) { add(s, a) }
        }
        s.scanned = hits.count
    }

    static func elvisAsset(_ h: J, label: String = "Elvis") -> J {
        let n = APElvis.normalize(h)
        let name = AP.str(n["name"])
        return ["id": "E:" + AP.str(n["elvis_id"]), "source": "elvis", "source_label": label, "name": name, "path": n["path"] ?? "",
                "dir": n["folder"] ?? "", "type": APNames.kind(name), "size": n["size"] ?? NSNull(), "mtime": n["modified"] ?? NSNull(),
                "btime": n["created"] ?? NSNull(), "owner": AP.str(n["modifier"]).isEmpty ? AP.str(n["creator"]) : AP.str(n["modifier"]),
                "elvis_id": n["elvis_id"] ?? "", "original_url": n["original_url"] ?? "", "thumb_url": n["thumb_url"] ?? "",
                "already_approved": APNames.hasApprovalSuffix(name), "status": "unprocessed", "loc_state": "not_processed"]
    }

    // MARK: copies

    private func compareCopies() {
        lock.lock(); var all = results; lock.unlock()
        APSearchJob.hashSameSize(&all, cancelled: { [weak self] in self?.cancel ?? true }) { [weak self] d, t in
            self?.lock.lock(); self?.compare = ["done": NSNumber(value: d), "total": NSNumber(value: t)]; self?.lock.unlock()
        }
        APSearchJob.regroup(&all)
        lock.lock(); results = all; lock.unlock()
    }

    /// Local files of the same type and size are hashed (different sizes prove different content).
    static func hashSameSize(_ assets: inout [J], cancelled: @escaping () -> Bool, progress: @escaping (Int64, Int64) -> Void) {
        var bySize: [String: [Int]] = [:]
        for (i, a) in assets.enumerated() where AP.str(a["source"]) == "local" {
            bySize["\(AP.str(a["type"]))|\(AP.i64(a["size"]) ?? -1)", default: []].append(i)
        }
        let todo = bySize.values.filter { $0.count > 1 }.flatMap { $0 }.filter { AP.isNull(assets[$0]["hash"]) }
        let total = todo.reduce(Int64(0)) { $0 + (AP.i64(assets[$1]["size"]) ?? 0) }
        var base: Int64 = 0
        for i in todo {
            if cancelled() { return }
            let b = base
            let h = AP.sha256(AP.str(assets[i]["path"]), progress: { d, _ in progress(b + d, total) }, cancelled: cancelled)
            assets[i]["hash"] = AP.orNull(h)
            base += AP.i64(assets[i]["size"]) ?? 0
        }
        progress(total, total)
    }

    /// Group and link information (identical / probable), and same-name-different-file flags.
    static func regroup(_ assets: inout [J]) {
        for i in assets.indices { assets[i]["group"] = NSNull(); assets[i]["link"] = NSNull(); assets[i]["name_conflict"] = false }
        var byHash: [String: [Int]] = [:]
        for (i, a) in assets.enumerated() where !AP.str(a["hash"]).isEmpty { byHash["\(AP.str(a["type"]))|\(AP.str(a["hash"]))", default: []].append(i) }
        for (_, members) in byHash where members.count > 1 {
            let gid = "G" + String(AP.str(assets[members[0]]["hash"]).prefix(10))
            for i in members { assets[i]["group"] = gid; assets[i]["link"] = "identical" }
        }
        // Elvis <-> local: same name and size
        for e in assets.indices where AP.str(assets[e]["source"]) == "elvis" {
            var chosen: String? = nil
            let locals = assets.indices.filter { AP.str(assets[$0]["source"]) == "local" }.sorted { (AP.isNull(assets[$0]["group"]) ? 1 : 0) < (AP.isNull(assets[$1]["group"]) ? 1 : 0) }
            for l in locals {
                guard AP.norm(AP.str(assets[e]["name"])) == AP.norm(AP.str(assets[l]["name"])), let es = AP.i64(assets[e]["size"]), es > 0,
                    es == AP.i64(assets[l]["size"]) else { continue }
                let lh = AP.str(assets[l]["hash"]), eh = AP.str(assets[e]["hash"])
                if !lh.isEmpty {
                    if chosen == nil { chosen = lh } else if lh != chosen { continue }
                }
                var link = "probable"
                if !eh.isEmpty && !lh.isEmpty { if eh != lh { continue }; link = "identical" }
                let gid = !AP.isNull(assets[l]["group"]) ? AP.str(assets[l]["group"]) : !AP.isNull(assets[e]["group"]) ? AP.str(assets[e]["group"])
                    : "G" + String(AP.sha1Short(AP.norm(AP.str(assets[e]["name"])) + "\(es)").prefix(10))
                for i in [e, l] {
                    assets[i]["group"] = gid
                    if link == "identical" || AP.str(assets[i]["link"]) != "identical" {
                        assets[i]["link"] = (AP.isNull(assets[i]["link"]) || link == "identical") ? link : assets[i]["link"]!
                    }
                }
            }
        }
        var byName: [String: [Int]] = [:]
        for (i, a) in assets.enumerated() { byName["\(AP.norm(AP.str(a["name"])))|\(AP.str(a["type"]))", default: []].append(i) }
        for (_, m) in byName where m.count > 1 {
            for x in 0..<m.count {
                for y in (x + 1)..<m.count {
                    let a = assets[m[x]], b = assets[m[y]]
                    var diff = false
                    if let sa = AP.i64(a["size"]), let sb = AP.i64(b["size"]), sa != sb { diff = true }
                    else if !AP.str(a["hash"]).isEmpty && !AP.str(b["hash"]).isEmpty && AP.str(a["hash"]) != AP.str(b["hash"]) { diff = true }
                    if diff { assets[m[x]]["name_conflict"] = true; assets[m[y]]["name_conflict"] = true }
                }
            }
        }
    }

    func snapshot() -> J {
        let st = stage, dn = done
        lock.lock(); defer { lock.unlock() }
        return ["id": id, "done": dn, "stage": st, "compare": compare, "sources": sources.map { $0.view }, "total": results.count]
    }

    func allResults() -> [J] { lock.lock(); defer { lock.unlock() }; return results }
}
