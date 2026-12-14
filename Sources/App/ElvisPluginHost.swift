// ElvisPluginHost.swift
// 1.0.0-alpha.167 (user, PLAN.md Decision Log 2026-12-13 "Plugins through PhotoLab's Elvis"): plugins reach Elvis
// only through PhotoLab - one login (PhotoLab's, in RAM), one session, one set of safeties. A plugin has no Elvis
// code, address or login of its own (tools/check_elvis.sh). It asks (host.elvis.*, docs/PROTOCOL.md) and PhotoLab
// does it with ElvisClient:
//   - reading: search, browse, an asset's thumbnail, whether its original can be downloaded;
//   - adding: folders, collections, "contains" relations, uploads (skip a taken name, or the plugin's Keep Both);
//   - changing: metadata fields, an in-place suffix rename (Approved), a file replaced by a new one (File Router's
//     Replace). Changes are looked at first (host.elvis.preflight: each asset read fresh, ElvisChanges.verdict) and
//     shown to the user with examples - one question for the batch. A write must then match what was confirmed
//     (or put back the value read then); anything else gets a confirmation of its own. ElvisClient checks each
//     write again (fields, archived assets, the rename rule) and reads it back.
//   - originals: downloaded by PhotoLab into a folder on a drive, only of assets not on tape, size-checked.

import AppKit

/// What the user confirmed for one plugin (kept while it runs).
final class ElvisPluginGrants {
    private let lock = NSLock()
    private var fields: [String: [String: Set<String>]] = [:]
    private var names: [String: Set<String>] = [:]
    private var files: [String: String] = [:]
    private var denied: [String: String] = [:]

    func allow(_ v: ElvisChanges.Verdict, file: String?) {
        lock.lock(); defer { lock.unlock() }
        denied.removeValue(forKey: v.id)
        var f = fields[v.id] ?? [:]
        for (k, vals) in v.fields { f[k, default: []].formUnion(vals) }
        fields[v.id] = f
        names[v.id, default: []].formUnion(v.names)
        if let p = file { files[v.id] = p }
    }

    func deny(_ id: String, _ why: String) { lock.lock(); denied[id] = why; lock.unlock() }
    func clearDenied(_ ids: [String]) { lock.lock(); for i in ids { denied.removeValue(forKey: i) }; lock.unlock() }
    func deniedWhy(_ id: String) -> String? { lock.lock(); defer { lock.unlock() }; return denied[id] }

    func covers(_ id: String, set: [String: Any]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let f = fields[id] else { return false }
        return set.allSatisfy { k, v in f[k]?.contains(ElvisChanges.key(v)) == true }
    }
    func covers(_ id: String, name: String) -> Bool { lock.lock(); defer { lock.unlock() }; return names[id]?.contains(name) == true }
    func covers(_ id: String, file: String) -> Bool { lock.lock(); defer { lock.unlock() }; return files[id] == file }
}

enum ElvisPluginHost {
    typealias Done = (_ result: [String: Any]?, _ error: String?) -> Void

    /// The methods that change Elvis (or a drive): PhotoLab won't update itself while one is unanswered.
    static let changeMethods: Set<String> = ["host.elvis.upload", "host.elvis.update", "host.elvis.rename", "host.elvis.createFolder",
                                             "host.elvis.createCollection", "host.elvis.relate", "host.elvis.download", "host.elvis.preflight"]

    /// Answers one host.elvis.* request (on a background thread; may wait for the user).
    static func serve(_ method: String, _ p: [String: Any], plugin: String, grants: ElvisPluginGrants,
                      cancelled: @escaping () -> Bool, progress: @escaping ([String: Any]) -> Void, done: @escaping Done) {
        if method == "host.elvis.session" {
            let c = ElvisCatalog.shared.client
            done(["loggedIn": c?.isLoggedIn == true, "username": c?.username ?? ""], nil)
            return
        }
        // Everything else needs PhotoLab's login (asked for once, as for its own panes).
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        DispatchQueue.main.async { Elvis.whenLoggedIn { r in ok = r; sem.signal() } }
        sem.wait()
        guard ok, let c = ElvisCatalog.shared.client, c.isLoggedIn else {
            done(nil, "PhotoLab is not logged in to Elvis (log in from PhotoLab when it asks, or Settings > Elvis).")
            return
        }
        do {
            done(try run(method, p, c, plugin: plugin, grants: grants, cancelled: cancelled, progress: progress), nil)
        } catch let e as ElvisError {
            App.log.warn("PLUGIN \(plugin): Elvis \(method.replacingOccurrences(of: "host.elvis.", with: "")) refused or failed (\(e.kind))")
            done(nil, e.message)
        } catch {
            done(nil, "\(error)")
        }
    }

    private static func str(_ x: Any?) -> String { return ElvisClient.str(x) }

    private static func run(_ method: String, _ p: [String: Any], _ c: ElvisClient, plugin: String, grants: ElvisPluginGrants,
                            cancelled: @escaping () -> Bool, progress: @escaping ([String: Any]) -> Void) throws -> [String: Any] {
        let field = Elvis.archivedField
        switch method {
        case "host.elvis.login":
            return ["username": c.username]

        case "host.elvis.search":
            let q = str(p["q"])
            guard !q.isEmpty, q.count <= 1_500 else { throw ElvisError(.blocked, "Ask Elvis with a shorter question (at most 1,500 characters: split it).") }
            let num = max(0, min(1_000, (p["num"] as? Int) ?? 50)), start = max(0, min(9_999, (p["start"] as? Int) ?? 0))
            var fields: [String]? = (p["fields"] as? [String]) ?? str(p["fields"]).split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            if fields?.isEmpty == true || fields == ["all"] {
                guard num <= 5 else { throw ElvisError(.blocked, "All fields are given for at most 5 assets at a time.") }
                fields = nil
            }
            let d = try c.search(q, start: start, num: num, fields: fields, sort: p["sort"] as? String)
            let hits = (d["hits"] as? [[String: Any]] ?? []).map { h -> [String: Any] in
                ["id": str(h["id"]), "metadata": h["metadata"] as? [String: Any] ?? [:]]
            }
            return ["hits": hits, "totalHits": ElvisClient.int(d["totalHits"]) ?? hits.count]

        case "host.elvis.browse":
            let path = str(p["path"])
            guard path.hasPrefix("/") else { throw ElvisError(.blocked, "Not an Elvis folder.") }
            let list = try c.browse(path).map { e -> [String: Any] in
                var o: [String: Any] = [:]
                for k in ["name", "assetPath", "directory", "collection", "assetType", "permissions"] where e[k] != nil { o[k] = e[k] }
                return o
            }
            return ["entries": list]

        case "host.elvis.createFolder":
            try c.createFolder(str(p["path"]))
            return [:]

        case "host.elvis.createCollection":
            let path = str(p["path"])
            return ["id": try c.createCollection(path)]

        case "host.elvis.relate":
            let col = str(p["collection"])
            let assets = (p["assets"] as? [String]) ?? []
            guard !assets.isEmpty, assets.count <= 1_000 else { throw ElvisError(.blocked, "Between 1 and 1,000 assets at a time.") }
            return ["added": try c.addToCollection(col, assets: assets)]

        case "host.elvis.upload":
            return try upload(p, c, plugin: plugin, grants: grants, cancelled: cancelled, progress: progress)

        case "host.elvis.preflight":
            let items = (p["items"] as? [[String: Any]] ?? []).map(item)
            guard !items.isEmpty, items.count <= 5_000 else { throw ElvisError(.blocked, "Between 1 and 5,000 assets at a time.") }
            grants.clearDenied(items.map { $0.id })
            let r = try preflight(items, title: str(p["title"]), plugin: plugin, grants: grants, client: c)
            return ["allowed": r.allowed, "refused": r.refused.map { ["id": $0.0, "why": $0.1] }, "cancelled": r.cancelled]

        case "host.elvis.update":
            let id = str(p["id"])
            let set = p["set"] as? [String: Any] ?? [:]
            var it = ElvisChanges.Item(id: id)
            it.set = set
            try confirmed(it, covered: grants.covers(id, set: set), plugin: plugin, grants: grants, client: c)
            return ["now": try c.updateFields(id: id, set: set, archivedField: field)]

        case "host.elvis.rename":
            let id = str(p["id"]), name = str(p["name"])
            var it = ElvisChanges.Item(id: id)
            it.name = name
            try confirmed(it, covered: grants.covers(id, name: name), plugin: plugin, grants: grants, client: c)
            return ["assetPath": try c.renameInPlace(id: id, newName: name, archivedField: field)]

        case "host.elvis.thumbnail":
            let id = str(p["id"])
            guard let hit = try c.asset(id, fields: ["assetPath"]) else { throw ElvisError(.server, "Elvis doesn't have this asset.") }
            let u = str(hit["thumbnailUrl"]).isEmpty ? str(hit["previewUrl"]) : str(hit["thumbnailUrl"])
            guard !u.isEmpty else { throw ElvisError(.server, "Elvis has no thumbnail for this asset (yet).") }
            let d = try c.picture(u, timeout: 60)
            return ["data": d.prefix(8 << 20).base64EncodedString(), "type": "image/jpeg"]

        case "host.elvis.canDownload":
            let id = str(p["id"])
            guard !field.isEmpty else { return ["ok": false, "why": "the archived flag field is not set (Settings > Elvis)"] }
            guard let hit = try c.asset(id, fields: ["assetDomain", "fileSize", field]) else { return ["ok": false, "why": "Elvis doesn't have it"] }
            let md = hit["metadata"] as? [String: Any] ?? [:]
            if ElvisCatalog.isArchivedValue(md[field]) { return ["ok": false, "why": "archived - restore it first", "archived": true] }
            if c.originalURL(str(hit["originalUrl"]), id: id) == nil { return ["ok": false, "why": "Elvis doesn't offer its original to this login"] }
            return ["ok": true, "size": ElvisClient.int(md["fileSize"]) ?? -1]

        case "host.elvis.download":
            let id = str(p["id"]), folder = str(p["folder"])
            let want = str(p["name"])
            guard Paths.isPlain(folder), !VirtualPlaces.isVirtual(folder), !App.files.touchesOwn(folder) else {
                throw ElvisError(.blocked, "Not a folder a plugin may have PhotoLab download into.")
            }
            if !want.isEmpty, FileOperations.nameProblem(want) != nil || want.contains("/") { throw ElvisError(.blocked, "Not a file name.") }
            if Lockdown.refuses(.copy, quiet: true) { throw ElvisError(.blocked, LockdownRules.refusal(.copy).text) }
            let placed = try c.downloadOriginal(id: id, archivedField: field, progress: { b in progress(["bytes": b]) }, isCancelled: cancelled,
                                                deliver: { file, name, sz in
                                                    try App.ops.ensureFolders(folder)
                                                    return try App.ops.receiveDownload(file, into: folder, name: want.isEmpty ? name : want, expectedSize: sz)
                                                })
            return ["path": placed]

        default:
            throw ElvisError(.blocked, "PhotoLab doesn't do \(method) for plugins.")
        }
    }

    private static func item(_ d: [String: Any]) -> ElvisChanges.Item {
        var it = ElvisChanges.Item(id: str(d["id"]))
        it.set = d["set"] as? [String: Any] ?? [:]
        if let n = d["name"] as? String { it.name = n }
        if let f = d["file"] as? String {
            it.file = f
            it.fileName = (d["fileName"] as? String) ?? Paths.lastComponent(f)
            it.fileFolder = d["folder"] as? String
            var e: Int32 = 0
            it.fileSize = Sys.lstatInfo(f, &e)?.size
        }
        return it
    }

    // MARK: Uploads (skip a taken name; Keep Both: Elvis's free name; Replace: a confirmed new file)

    private static func upload(_ p: [String: Any], _ c: ElvisClient, plugin: String, grants: ElvisPluginGrants,
                               cancelled: @escaping () -> Bool, progress: @escaping ([String: Any]) -> Void) throws -> [String: Any] {
        let path = str(p["path"]), folder = str(p["folder"])
        let conflict = str(p["conflict"]).isEmpty ? "skip" : str(p["conflict"])
        guard Paths.isPlain(path), !VirtualPlaces.isVirtual(path), !App.files.touchesOwn(path) else { throw ElvisError(.blocked, "Not a file a plugin may upload.") }
        var e: Int32 = 0
        guard let info = Sys.lstatInfo(path, &e), !info.isDirectory, !info.isSymlink else { throw ElvisError(.blocked, "Not a file (a folder, a link, or gone).") }
        let name = Paths.lastComponent(path)
        if let why = ElvisClient.pathProblem(folder) { throw ElvisError(.blocked, "Not an Elvis folder to upload into: \(why).") }
        let report: (Int64) -> Void = { b in progress(["bytes": b, "total": info.size]) }
        switch conflict {
        case "skip", "keepBoth":
            let r = try c.createAsset(file: path, size: info.size, at: (folder == "/" ? "" : folder) + "/" + name, progress: report,
                                      isCancelled: cancelled, autoRename: conflict == "keepBoth")
            return ["id": r.id, "assetPath": r.path, "size": r.size.map { NSNumber(value: $0) } ?? NSNull()]
        case "replace":
            let id = str(p["replaceID"])
            var it = ElvisChanges.Item(id: id)
            it.file = path; it.fileName = name; it.fileFolder = folder; it.fileSize = info.size
            try confirmed(it, covered: grants.covers(id, file: path), plugin: plugin, grants: grants, client: c)
            let held = try c.replaceFile(id: id, file: path, size: info.size, name: name, folder: folder, archivedField: Elvis.archivedField,
                                         progress: report, isCancelled: cancelled)
            return ["id": id, "assetPath": (folder == "/" ? "" : folder) + "/" + name, "size": held.map { NSNumber(value: $0) } ?? NSNull()]
        default:
            throw ElvisError(.blocked, "conflict must be skip, keepBoth or replace.")
        }
    }

    // MARK: The preflight and the confirmation

    /// A change not covered by a confirmation the user gave: refused if they said no to it before, else asked on its own.
    private static func confirmed(_ it: ElvisChanges.Item, covered: Bool, plugin: String, grants: ElvisPluginGrants, client: ElvisClient) throws {
        if covered { return }
        if let why = grants.deniedWhy(it.id) { throw ElvisError(.blocked, "Not done: \(why).") }
        let r = try preflight([it], title: "", plugin: plugin, grants: grants, client: client)
        if r.cancelled { throw ElvisError(.blocked, "Not done: you chose not to (PhotoLab's confirmation).") }
        if let why = r.refused.first?.1 { throw ElvisError(.blocked, "Not done: \(why).") }
    }

    /// Each asset read fresh, each change checked (ElvisChanges.verdict), then one confirmation with examples.
    static func preflight(_ items: [ElvisChanges.Item], title: String, plugin: String, grants: ElvisPluginGrants,
                          client c: ElvisClient) throws -> (allowed: [String], refused: [(String, String)], cancelled: Bool) {
        let field = Elvis.archivedField
        let read = ElvisChanges.fieldsToRead(items, archivedField: field)
        var current: [String: [String: Any]] = [:]
        let ids = Array(Set(items.map { $0.id }.filter { ElvisClient.isAssetID($0) })).sorted()
        var i = 0
        while i < ids.count {
            let chunk = Array(ids[i..<min(ids.count, i + 50)])
            i += 50
            let d = try c.search("id:(" + chunk.joined(separator: " OR ") + ")", start: 0, num: chunk.count, fields: read)
            for h in d["hits"] as? [[String: Any]] ?? [] { current[str(h["id"])] = h["metadata"] as? [String: Any] ?? [:] }
        }
        let verdicts = items.map { ElvisChanges.verdict($0, md: current[$0.id], archivedField: field, fieldDef: { ElvisCatalog.shared.field($0) }) }
        let ok = verdicts.filter { $0.why == nil }
        let refused = verdicts.compactMap { v in v.why.map { (v.id, "\(v.asset): \($0)") } }
        for (id, why) in refused { grants.deny(id, why) }
        App.log.info("PLUGIN \(plugin): Elvis preflight - \(ok.count) to change, \(refused.count) refused")
        if ok.isEmpty { return ([], refused, false) }
        var yes = false
        DispatchQueue.main.sync { yes = ask(plugin: plugin, title: title, ok: ok, items: items, refused: refused) }
        if !yes {
            for v in ok { grants.deny(v.id, "you chose not to (PhotoLab's confirmation)") }
            App.log.info("PLUGIN \(plugin): Elvis changes not confirmed")
            return ([], refused, true)
        }
        let files = Dictionary(items.compactMap { it in it.file.map { (it.id, $0) } }, uniquingKeysWith: { a, _ in a })
        for v in ok { grants.allow(v, file: files[v.id]) }
        App.log.info("PLUGIN \(plugin): Elvis changes confirmed for \(ok.count) asset(s)")
        return (ok.map { $0.id }, refused, false)
    }

    /// The confirmation: what will change (counts, examples as they are now and will be), what is refused.
    private static func ask(plugin: String, title: String, ok: [ElvisChanges.Verdict], items: [ElvisChanges.Item],
                            refused: [(String, String)]) -> Bool {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let nFields = ok.filter { !(byID[$0.id]?.set.isEmpty ?? true) }.count
        let nNames = ok.filter { byID[$0.id]?.name != nil }.count
        let nFiles = ok.filter { byID[$0.id]?.file != nil }.count
        let fieldNames = Set(ok.flatMap { byID[$0.id]?.set.keys.map { $0 } ?? [] }).sorted()
        var lines: [String] = []
        if nFields > 0 { lines.append("Fields (\(fieldNames.joined(separator: ", "))) on \(nFields) asset\(nFields == 1 ? "" : "s").") }
        if nNames > 0 { lines.append("\(nNames) renamed where they are (a suffix added or taken off).") }
        if nFiles > 0 { lines.append("\(nFiles) file\(nFiles == 1 ? "" : "s") replaced by the new one (Elvis keeps the earlier one as a version).") }
        if !refused.isEmpty { lines.append("\(refused.count) left alone (see below).") }
        lines.append("Each asset was read from Elvis just now. Nothing is removed or moved to another folder; each change is read back.")
        var ex: [String] = []
        let all = ok.flatMap { $0.lines }
        ex += all.prefix(14)
        if all.count > 14 { ex.append("\u{2026} and \(all.count - 14) more change\(all.count - 14 == 1 ? "" : "s") like these") }
        if !refused.isEmpty {
            ex.append("")
            ex.append("Left alone:")
            ex += refused.prefix(8).map { "  " + $0.1 }
            if refused.count > 8 { ex.append("  \u{2026} and \(refused.count - 8) more") }
        }
        let a = NSAlert()
        a.alertStyle = nFiles > 0 ? .critical : .warning
        a.messageText = title.isEmpty ? "\(plugin) asks to change \(ok.count) asset\(ok.count == 1 ? "" : "s") in Elvis" : "\(plugin): \(title)"
        a.informativeText = lines.joined(separator: "\n")
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 200))
        tv.isEditable = false
        tv.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        tv.string = ex.joined(separator: "\n")
        let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 200))
        sv.hasVerticalScroller = true
        sv.borderType = .bezelBorder
        sv.documentView = tv
        a.accessoryView = sv
        a.addButton(withTitle: "Commit \(ok.count) Change\(ok.count == 1 ? "" : "s")")
        a.addButton(withTitle: "Cancel")
        a.buttons.last?.keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }
}
