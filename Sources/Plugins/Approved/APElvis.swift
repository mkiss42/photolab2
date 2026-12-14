// APElvis.swift - Approved plugin: what Approved does in Elvis, asked of PhotoLab (alpha.167, user: plugins have no
// Elvis access of their own - PhotoLab's login, session and safeties; docs/PROTOCOL.md host.elvis.*). Searching and
// reading go through host.elvis.search; writes are metadata fields (host.elvis.update) and adding or removing the
// approval suffix where the asset is (host.elvis.rename) - PhotoLab checks each against the asset read fresh and
// asks the user once per batch (host.elvis.preflight). Originals are downloaded by PhotoLab (host.elvis.download).

import Foundation

struct APElvisError: Error, CustomStringConvertible {
    let message: String
    let code: Int?
    let kind: String          // auth, network, exists, notfound, server, blocked
    init(_ m: String, _ code: Int? = nil, _ kind: String = "server") { message = m; self.code = code; self.kind = kind }
    var description: String { return message }
}

final class APElvis {
    static let hitFields = "assetPath,folderPath,filename,name,fileSize,assetModified,assetCreated,fileCreated,fileModified,assetCreator,assetModifier,extension,mediaType"
    static let fieldKeys = ["status", "approval_state", "approval_comment", "rating", "archive_reserved"]
    static let requiredKeys = ["status", "approval_state", "approval_comment", "rating"]
    static let fieldLabels = ["status": "Status", "approval_state": "Approval state", "approval_comment": "Approval Comment",
                              "rating": "Star rating", "archive_reserved": "Archive Reserved"]

    /// PhotoLab's Elvis (the address in PhotoLab's Settings); kept for messages only.
    let server: String
    private(set) var serverVersion: String?
    private(set) var username: String?
    /// Elvis field names this client may write (Settings).
    var allowedFields = Set<String>()

    init(_ server: String = "PhotoLab's Elvis") throws { self.server = server }

    static func q(_ s: String) -> String {
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
    static func esc(_ s: String) -> String {
        var out = ""
        for c in s { if "+-&|!(){}[]^\"~*?:\\/ ".contains(c) { out.append("\\") }; out.append(c) }
        return out
    }
    static func val(_ x: Any?) -> Any? {
        if let d = x as? J, d.keys.contains("value") { return d["value"] }
        return x
    }
    static func sval(_ x: Any?) -> String { return AP.str(val(x)) }


    // MARK: asking PhotoLab

    static func error(_ m: String, _ code: String) -> APElvisError {
        let low = m.lowercased()
        if code == PluginProtocol.Code.timeout { return APElvisError("PhotoLab did not answer in time (\(m)).", nil, "network") }
        if low.contains("not logged in") { return APElvisError(m, 401, "auth") }
        if low.contains("already in elvis") || low.contains("already has") || low.contains("already exists") { return APElvisError(m, 409, "exists") }
        if low.contains("doesn't have") || low.contains("no asset") { return APElvisError(m, 404, "notfound") }
        if low.contains("can't reach") || low.contains("broke off") { return APElvisError(m, nil, "network") }
        if low.contains("not done") || low.contains("refused") || low.contains("never") || low.contains("restore it first") || low.contains("archived") {
            return APElvisError(m, nil, "blocked")
        }
        return APElvisError(m, nil, "server")
    }

    func host(_ method: String, _ params: J, timeout: Double = 120, progress: ((J) -> Void)? = nil) throws -> J {
        switch PluginKit.shared.callAndWait(method, params, timeout: timeout, progress: progress) {
        case .ok(let j): return j
        case .failure(let code, let m): throw APElvis.error(m, code)
        }
    }

    // MARK: session (PhotoLab's)

    /// PhotoLab logs in (it asks the user if needed); `user` / `pw` are not used - plugins hold no Elvis login.
    func login(_ user: String = "", _ pw: String = "") throws {
        let r = try host("host.elvis.login", [:], timeout: 1800)
        username = AP.str(r["username"])
        serverVersion = "PhotoLab"
    }

    func relogin() throws { try login() }
    func logout() {}

    // MARK: reading

    func search(_ q: String, num: Int = 200, fields: String = APElvis.hitFields, start: Int = 0) throws -> J {
        return try host("host.elvis.search", ["q": q, "num": num, "start": start, "fields": fields], timeout: 180)
    }

    func searchHits(_ q: String, fields: String = APElvis.hitFields, page: Int = 100, limit: Int = 5000) throws -> [J] {
        var hits: [J] = [], start = 0
        while start < limit {
            let d = try search(q, num: page, fields: fields, start: start)
            let part = d["hits"] as? [J] ?? []
            hits += part
            start += part.count
            let total = AP.int(d["totalHits"])
            if part.isEmpty || part.count < page || (total != nil && start >= total!) { break }
        }
        return hits
    }

    func getAsset(_ id: String, fields: String? = nil) throws -> J {
        let f = APElvis.hitFields + (fields.map { $0.isEmpty ? "" : "," + $0 } ?? "")
        let d = try search("id:" + APElvis.esc(id), num: 1, fields: f)
        guard let h = (d["hits"] as? [J])?.first else { throw APElvisError("Elvis has no asset with id \(id).", 404, "notfound") }
        return h
    }

    static func meta(_ h: J) -> J { return h["metadata"] as? J ?? [:] }
    static func hitName(_ h: J) -> String { let m = meta(h); let n = sval(m["filename"]); return n.isEmpty ? sval(m["name"]) : n }

    /// One asset by what the user typed: a file name or a full Elvis path. (exact, near, last error)
    func findByName(_ text: String) throws -> ([J], [J], APElvisError?) {
        let t = AP.strip(text).trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”"))
        guard !t.isEmpty else { return ([], [], nil) }
        let isPath = t.contains("/")
        let base = String(t.split(separator: "/").last ?? Substring(t))
        let stem = base.contains(".") ? AP.stem(base) : base
        let qs: [String] = isPath ? ["assetPath:" + APElvis.q("/" + t.trimmingCharacters(in: CharacterSet(charactersIn: "/")))]
            : ["filename:" + APElvis.q(base), "filename:" + APElvis.esc(base), APElvis.esc(base), "filename:*\(APElvis.esc(stem))*", "*\(APElvis.esc(stem))*"]
        var exact: [String: J] = [:], near: [String: J] = [:], last: APElvisError? = nil
        for q in qs {
            let hits: [J]
            do { hits = try searchHits(q, page: 50, limit: 200) } catch let e as APElvisError {
                if e.kind == "auth" || e.kind == "network" { throw e }
                last = e; continue
            }
            for h in hits {
                let nm = APElvis.hitName(h), pth = APElvis.sval(APElvis.meta(h)["assetPath"]), id = AP.str(h["id"])
                if isPath {
                    if pth.lowercased() == ("/" + t.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased() { exact[id] = h }
                } else if nm.lowercased() == base.lowercased() || (!base.contains(".") && AP.stem(nm).lowercased() == base.lowercased()) {
                    exact[id] = h
                } else if nm.lowercased().contains(stem.lowercased()) {
                    near[id] = h
                }
            }
            if !exact.isEmpty { break }
        }
        return (Array(exact.values), Array(near.values), last)
    }

    /// Assets whose file name contains the shot number, under only the folders given (recursively).
    func findShot(_ shot: String, roots: [String], cancelled: () -> Bool, onFolder: (String, Int, Int) -> Void) throws -> [J] {
        var found: [String: J] = [:]
        let needle = shot.lowercased()
        for (i, r0) in roots.enumerated() {
            let root = "/" + r0.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            onFolder(root, i, roots.count)
            let attempts = ["ancestorPaths:\(APElvis.q(root)) AND filename:*\(APElvis.esc(shot))*",
                            "ancestorPaths:\(APElvis.q(root)) AND \(APElvis.esc(shot))",
                            "assetPath:\(APElvis.q(root + "/*")) AND filename:*\(APElvis.esc(shot))*"]
            var last: APElvisError? = nil
            for q in attempts {
                if cancelled() { return Array(found.values) }
                let hits: [J]
                do { hits = try searchHits(q) } catch let e as APElvisError {
                    if e.kind == "auth" || e.kind == "network" { throw e }
                    last = e; continue
                }
                last = nil
                for h in hits {
                    let name = APElvis.hitName(h), path = APElvis.sval(APElvis.meta(h)["assetPath"])
                    if name.lowercased().contains(needle) && path.lowercased().hasPrefix(root.lowercased() + "/") { found[AP.str(h["id"])] = h }
                }
                break
            }
            if let e = last { throw e }
        }
        return Array(found.values)
    }

    /// Assets directly inside one Elvis folder (optionally of one extension).
    func folderAssets(_ folder: String, ext: String?) throws -> [J] {
        let base = "folderPath:" + APElvis.q(folder)
        var qs: [String] = []
        if let e = ext { qs.append(base + " AND extension:" + APElvis.q(e)) }
        qs.append(base)
        var last: APElvisError? = nil
        for (i, q) in qs.enumerated() {
            let hits: [J]
            do { hits = try searchHits(q, page: 100, limit: 2000) } catch let e as APElvisError {
                if e.kind == "auth" || e.kind == "network" { throw e }
                last = e; continue
            }
            var out: [J] = []
            for h in hits {
                let m = APElvis.meta(h)
                if APElvis.sval(m["folderPath"]).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) != folder.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) { continue }
                if let e = ext, !APElvis.hitName(h).lowercased().hasSuffix("." + e.lowercased()) { continue }
                out.append(h)
            }
            if !out.isEmpty || i == qs.count - 1 { return out }
        }
        if let e = last { throw e }
        return []
    }

    func existingNames(_ folder: String, _ names: [String]) throws -> [String: String] {
        var found: [String: String] = [:]
        for n in names {
            let d = try search("folderPath:\(APElvis.q(folder)) AND filename:\(APElvis.q(n))", num: 5)
            for h in d["hits"] as? [J] ?? [] {
                let fn = APElvis.hitName(h).lowercased()
                if fn == n.lowercased() && APElvis.sval(APElvis.meta(h)["folderPath"]).lowercased() == folder.lowercased() { found[fn] = AP.str(h["id"]) }
            }
        }
        return found
    }

    func fieldSample(_ name: String) throws -> String? {
        guard name.range(of: "^[A-Za-z0-9_.:-]+$", options: .regularExpression) != nil else { return nil }
        let d: J
        do { d = try search("\(name):*", num: 1, fields: "id,\(name)") } catch let e as APElvisError {
            if e.kind == "auth" || e.kind == "network" { throw e }
            return nil
        }
        for h in d["hits"] as? [J] ?? [] {
            let v = APElvis.meta(h)[name]
            if !AP.isNull(v), !AP.str(APElvis.val(v)).isEmpty { return AP.str(APElvis.val(v)) }
        }
        return nil
    }

    func fieldCaseMatch(_ name: String) throws -> String? {
        func cap(_ s: String, _ up: Bool) -> String {
            let first = String(s.prefix(1)), rest = String(s.dropFirst())
            return (up ? first.uppercased() : first.lowercased()) + rest
        }
        var c: Set<String> = [name.lowercased(), cap(name, true)]
        if name.lowercased().hasPrefix("cf_") && name.count > 3 {
            let rest = String(name.dropFirst(3))
            c.formUnion(["cf_" + cap(rest, true), "cf_" + cap(rest, false), "cf_" + rest.lowercased()])
        }
        for x in c.sorted() where x != name { if try fieldSample(x) != nil { return x } }
        return nil
    }

    /// The thumbnail (or preview) of a hit, from PhotoLab.
    func thumbnail(_ hit: J) throws -> (Data, String) {
        let r = try host("host.elvis.thumbnail", ["id": AP.str(hit["id"])], timeout: 90)
        guard let d = Data(base64Encoded: AP.str(r["data"])), !d.isEmpty else { throw APElvisError("PhotoLab got no thumbnail.", nil, "server") }
        return (d, AP.str(r["type"]).isEmpty ? "image/jpeg" : AP.str(r["type"]))
    }

    /// Whether this login can download the original (Settings > Test): PhotoLab looks at the asset (not on tape,
    /// offered to this login) without fetching anything. Returns its size in bytes.
    func originalStart(_ hit: J) throws -> Int {
        let r = try host("host.elvis.canDownload", ["id": AP.str(hit["id"])], timeout: 60)
        guard AP.truthy(r["ok"]) else { throw APElvisError("Not downloadable: \(AP.str(r["why"])).", nil, "blocked") }
        return AP.int(r["size"]) ?? 0
    }

    /// The original, downloaded by PhotoLab into `folder` (never over another file, size-checked; never from tape).
    func download(_ hit: J, folder: String, name: String, progress: ((Int64, Int64) -> Void)?, cancelled: @escaping () -> Bool) throws -> String {
        let total = AP.i64(APElvis.meta(hit)["fileSize"]) ?? 0
        let r = try host("host.elvis.download", ["id": AP.str(hit["id"]), "folder": folder, "name": name], timeout: 24 * 3600,
                         progress: { j in progress?(AP.i64(j["bytes"]) ?? 0, total) })
        _ = cancelled
        return AP.str(r["path"])
    }

    // MARK: writing (metadata fields and the approval suffix only) - PhotoLab checks and asks

    /// PhotoLab's one question for a batch: these fields (and approval names) on these assets. Afterwards writes of
    /// exactly these values - or back to the values read now - go through without asking again.
    /// Returns the ids PhotoLab will change (empty: the user said no; refused ones are in `refused`).
    func preflight(_ title: String, _ items: [(id: String, set: J, name: String?)]) throws -> (allowed: Set<String>, refused: [String]) {
        if items.isEmpty { return ([], []) }
        for it in items {
            let bad = it.set.keys.filter { !allowedFields.contains($0) }
            if !bad.isEmpty { throw APElvisError("Approved isn't allowed to write the Elvis field(s): \(bad.sorted().joined(separator: ", "))", nil, "blocked") }
        }
        let list: [J] = items.map { it in
            var o: J = ["id": it.id]
            if !it.set.isEmpty { o["set"] = it.set }
            if let n = it.name { o["name"] = n }
            return o
        }
        let r = try host("host.elvis.preflight", ["title": title, "items": list], timeout: 24 * 3600)
        let allowed = Set((r["allowed"] as? [Any] ?? []).map { AP.str($0) })
        let refused = (r["refused"] as? [J] ?? []).map { AP.str($0["why"]) }
        return (allowed, refused)
    }

    func updateMetadata(_ id: String, _ fields: J) throws {
        let bad = fields.keys.filter { !allowedFields.contains($0) }
        if !bad.isEmpty { throw APElvisError("Approved isn't allowed to write the Elvis field(s): \(bad.sorted().joined(separator: ", "))", nil, "blocked") }
        _ = try host("host.elvis.update", ["id": id, "set": fields], timeout: 24 * 3600)
    }

    /// Adds or removes the approval suffix in place (PhotoLab: same folder, never over another asset, the folder's
    /// asset count checked before and after, read back).
    @discardableResult
    func renameAsset(_ id: String, _ newName: String) throws -> String {
        if newName.contains("/") || AP.strip(newName).isEmpty { throw APElvisError("Not a valid asset name: \(newName)", nil, "blocked") }
        let hit = try getAsset(id)
        let old = APElvis.hitName(hit)
        let appending = APNames.originalName(newName) == old && APNames.hasApprovalSuffix(newName)
        let restoring = APNames.hasApprovalSuffix(old) && APNames.originalName(old) == newName
        if !(appending || restoring) { throw APElvisError("Approved only appends or removes the approval suffix when renaming in Elvis.", nil, "blocked") }
        let r = try host("host.elvis.rename", ["id": id, "name": newName], timeout: 24 * 3600)
        return AP.str(r["assetPath"])
    }

    // MARK: values

    static func sameValue(_ a: Any?, _ b: Any?) -> Bool {
        func n(_ x0: Any?) -> String {
            let x = val(x0)
            if AP.isNull(x) { return "" }
            if let nn = x as? NSNumber {
                if CFGetTypeID(nn) == CFBooleanGetTypeID() { return nn.boolValue ? "true" : "false" }
                return "#\(nn.doubleValue)"
            }
            let s = AP.str(x)
            if ["true", "false"].contains(AP.strip(s).lowercased()) { return AP.strip(s).lowercased() }
            if let d = Double(AP.strip(s)) { return "#\(d)" }
            return AP.strip(s.replacingOccurrences(of: "\r\n", with: "\n"))
        }
        return n(a) == n(b)
    }

    static func isPermissionError(_ e: Error) -> Bool {
        let t = "\(e)".lowercased()
        return t.contains("no permission") || t.contains("access is denied") || t.contains("not allowed to edit")
    }

    static func wanted(_ vals: J, _ text: String) -> J {
        return ["status": vals["status"] ?? "Final", "approval_state": vals["approval_state"] ?? "Approved", "approval_comment": text,
                "rating": vals["rating"] ?? 5, "archive_reserved": vals["archive_reserved"] ?? "True"]
    }

    static func coerce(_ key: String, _ value: Any, _ boolFields: [String]) -> Any {
        if boolFields.contains(key), let s = value as? String, ["true", "false"].contains(AP.strip(s).lowercased()) {
            return AP.strip(s).lowercased() == "true"
        }
        return value
    }

    static func fieldOK(_ key: String, _ got: Any?, _ want: Any?, looseComment: Bool = false) -> Bool {
        if key == "approval_comment" && looseComment { return AP.str(val(got)).lowercased().contains("approved by") }
        return sameValue(got, want)
    }

    /// A hit as the results list shows it.
    static func normalize(_ h: J) -> J {
        let m = meta(h)
        func g(_ k: String) -> Any? { return val(m[k]) }
        let folder = sval(m["folderPath"])
        return ["elvis_id": AP.str(h["id"]), "name": hitName(h), "path": sval(m["assetPath"]), "folder": folder,
                "size": AP.orNull(AP.i64(g("fileSize"))), "modified": AP.orNull(g("fileModified") ?? g("assetModified")),
                "created": AP.orNull(g("fileCreated") ?? g("assetCreated")), "creator": sval(m["assetCreator"]),
                "modifier": sval(m["assetModifier"]), "original_url": AP.str(h["originalUrl"]),
                "thumb_url": AP.str(h["thumbnailUrl"]).isEmpty ? AP.str(h["previewUrl"]) : AP.str(h["thumbnailUrl"])]
    }
}
