// FRConfig.swift - File Router plugin: the settings, read from and saved to the same files as the File
// Router app (and the old HomeTools module), so a setup made in one shows up in the other:
//   ~/Library/Application Support/HomeTools/module-data/local.hometools.file-router/
//     settings.json, automatic-zones.json (zones only the app knows), history.jsonl
// Ported from the File Router app's router/config.py. Saving goes through PhotoLab (plugins never write
// files): host.sharedText.write.

import Foundation

struct FRSettingsError: Error { let message: String; init(_ m: String) { message = m } }

enum FRConfig {
    static var dataDir = FR.join(NSHomeDirectory(), "Library/Application Support/HomeTools/module-data/local.hometools.file-router")
    /// Reads a file (the self-test reads from memory instead).
    static var read: (String) -> Data? = { FileManager.default.contents(atPath: $0) }
    static let baseExtensions = ["dng", "jpg", "jpeg", "psd"]
    static let extendedExtensions = ["tif", "tiff", "png", "psb", "nef", "cr2", "cr3", "arw", "raf", "orf", "rw2", "heic"]
    static let schema = 2
    static let sizes = ["compact", "regular", "tall"]
    static let autoNote = "Destination from each file's date and Supp Cats, e.g. Category/2026/20260922_Cat1_….collection"
    static let treeNote = "Same job naming convention, with this zone's own root folder and Supp Cat 1 → folder list"
    static let treesFile = "automatic-zones.json"
    static let autoModes = ["auto", "tree"]
    static let appOnlyModes = ["tree", "shortcut"]
    static let uploads = ["files", "folders"]
    static let tokens = ["year", "month", "day", "date", "Cat1", "Cat2", "Cat3"]
    static let tokenRE = try! NSRegularExpression(pattern: "\\{([^{}]*)\\}", options: [])
    static let noMetaTypes: [(String, [String])] = [("png", ["png"]), ("tif", ["tif", "tiff"]), ("heic", ["heic"]), ("psd", ["psd"]), ("psb", ["psb"])]
    static let exceptionsVersion = 3
    static let videoExtensions = ["mov", "mp4", "m4v", "avi", "mxf", "mts"]
    static let dateFallbacks = ["through", "modified", "created", "stop"]

    static func defaultExceptions() -> J {
        return ["v": exceptionsVersion, "no_meta": [String](), "exempt_folders": [String](), "date_fallback": "through", "video": false]
    }

    static func defaultAutoZone() -> J {
        return ["id": "auto", "name": "Jobs", "mode": "auto", "upload": "files", "exceptions": defaultExceptions(), "note": autoNote,
                "required_fields": FRMeta.defaultRequired(),
                "then_open": [["kind": "app", "ref": "", "name": "Job Paperwork Generator"]],
                "open_when": "done"]
    }

    /// The app's defaults - except the server and the category list, which are the department's own and
    /// come from the saved settings (the repository is public): a Mac without them starts with
    /// placeholders to fill in.
    static func defaults() -> J {
        return ["schema": schema, "server": "http://elvis.example", "login_name": "Elvis", "root": "/Photos",
                "categories": [["cat": "Event", "folder": "Events"]],
                "extended_types": false, "dry_run": true, "retries": 3,
                "zones": [defaultAutoZone()], "layout": ["columns": 0, "size": "regular"] as J]
    }

    static var settingsPath: String { return FR.join(dataDir, "settings.json") }

    static func readJSON(_ path: String) -> Any? {
        guard let d = read(path) else { return nil }
        return try? JSONSerialization.jsonObject(with: d, options: [])
    }

    /// Settings from 0.2.0 (schema 1): one global required list and one app to open after a job upload.
    static func migrate(_ saved: Any?) -> J {
        guard var s = saved as? J else { return [:] }
        if (FR.int(s["schema"]) ?? 1) < 2 {
            let req = s["required_fields"] as? [Any]
            let app = FR.strip(FR.str(s["after_upload_app"]))
            var zones: [Any] = []
            for zv in s["zones"] as? [Any] ?? [] {
                guard var z = zv as? J else { zones.append(zv); continue }
                if let r = req, z["required_fields"] == nil { z["required_fields"] = r }
                if FR.str(z["mode"]) == "auto" {
                    if z["then_open"] == nil { z["then_open"] = app.isEmpty ? [J]() : [["kind": "app", "ref": "", "name": app]] }
                } else if z["then_open"] == nil { z["then_open"] = [J]() }
                zones.append(z)
            }
            if s["zones"] != nil { s["zones"] = zones }
            s.removeValue(forKey: "required_fields")
            s.removeValue(forKey: "after_upload_app")
            s["schema"] = schema
        }
        return s
    }

    static func load() -> J {
        guard let raw = readJSON(settingsPath) else { return defaults() }
        let saved = migrate(raw)
        var s = defaults()
        for (k, dv) in defaults() { if let v = saved[k], FR.sameKind(v, dv) { s[k] = v } }
        restoreTrees(&s)
        do { return try validate(s) } catch { return defaults() }
    }

    private static func treesData() -> J { return readJSON(FR.join(dataDir, treesFile)) as? J ?? [:] }

    /// Zones only the app knows (own-tree automatic zones, shortcuts) and preset upload types /
    /// exceptions that an older HomeTools module left out of settings.json, put back from automatic-zones.json.
    static func restoreTrees(_ s: inout J) {
        let data = treesData()
        var uploadsMap: [String: String] = [:]
        if let up = data["preset_uploads"] as? J { for (k, v) in up { if let u = v as? String, uploads.contains(u) { uploadsMap[k] = u } } }
        let extras = data["zone_exceptions"] as? J ?? [:]
        var zones = s["zones"] as? [Any] ?? []
        var have = Set<String>()
        for (i, zv) in zones.enumerated() {
            guard var z = zv as? J else { continue }
            have.insert(FR.str(z["id"]))
            let zid = FR.str(z["id"])
            if FR.str(z["mode"]) == "preset", z["upload"] == nil, let u = uploadsMap[zid] { z["upload"] = u }
            if z["exceptions"] == nil, let e = extras[zid] as? J { z["exceptions"] = e }
            zones[i] = z
        }
        let trees = (data["zones"] as? [Any] ?? []).compactMap { $0 as? J }.filter { appOnlyModes.contains(FR.str($0["mode"])) && FR.truthy($0["id"]) }
        for t in trees {
            let id = FR.str(t["id"])
            if have.contains(id) { continue }
            var z = t
            let pos = FR.isBool(t["_pos"] ?? NSNull()) ? nil : FR.int(t["_pos"])
            z.removeValue(forKey: "_pos")
            if let p = pos, p >= 0, p <= zones.count { zones.insert(z, at: p) } else { zones.append(z) }
            have.insert(id)
        }
        s["zones"] = zones
    }

    /// The two files, as the app writes them (settings.json, then automatic-zones.json).
    static func files(_ clean: J) -> [(String, String)] {
        let zones = clean["zones"] as? [J] ?? []
        var trees: [J] = []
        var up: J = [:], ex: J = [:]
        for (i, z) in zones.enumerated() {
            let mode = FR.str(z["mode"])
            if appOnlyModes.contains(mode) { var t = z; t["_pos"] = i; trees.append(t) }
            if mode == "preset" { up[FR.str(z["id"])] = z["upload"] ?? "files" }
            if !appOnlyModes.contains(mode) { ex[FR.str(z["id"])] = z["exceptions"] ?? defaultExceptions() }
        }
        return [(settingsPath, FR.json(clean, pretty: true)),
                (FR.join(dataDir, treesFile), FR.json(["zones": trees, "preset_uploads": up, "zone_exceptions": ex] as J, pretty: true))]
    }

    static func localPath(_ v: Any?) throws -> String {
        var p = FR.strip(FR.str(v))
        if p.isEmpty { return "" }
        if !(p.hasPrefix("/") || p.hasPrefix("~")) {
            throw FRSettingsError("A shortcut's folder must be a full path starting with / (e.g. /Volumes/Server/Jobs) or ~.")
        }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    static func expandLocal(_ p: String) -> String { return (p as NSString).expandingTildeInPath }

    static func normPath(_ v: Any?) -> String {
        let parts = FR.strip(FR.str(v)).components(separatedBy: "/").map { FR.strip($0) }.filter { !$0.isEmpty }
        let p = "/" + parts.joined(separator: "/")
        return p == "/" ? "" : p
    }

    static func cleanTargets(_ v: Any?) -> [J] {
        var out: [J] = []
        for tv in v as? [Any] ?? [] {
            guard let t = tv as? J else { continue }
            let kind = FR.str(t["kind"])
            let name = String(FR.strip(FR.str(t["name"])).prefix(80))
            let ref = String(FR.strip(FR.str(t["ref"])).prefix(200))
            if !["app", "module"].contains(kind) || (name.isEmpty && ref.isEmpty) { continue }
            if kind == "module" && !ref.hasPrefix("mod:") { continue }
            out.append(["kind": kind, "ref": ref, "name": name.isEmpty ? ref : name])
        }
        return Array(out.prefix(8))
    }

    static func tokenMatches(_ s: String) -> [(range: NSRange, name: String)] {
        let ns = s as NSString
        return tokenRE.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length)).map { ($0.range, ns.substring(with: $0.range(at: 1))) }
    }

    /// Replaces each fill-in by what `f` returns.
    static func subTokens(_ s: String, _ f: (String) throws -> String) rethrows -> String {
        var out = ""
        let ns = s as NSString
        var last = 0
        for m in tokenMatches(s) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += try f(m.name)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    static func cleanRoutePath(_ v: Any?, _ cat: String = "") throws -> String {
        let raw = FR.strip(FR.str(v))
        if raw.isEmpty { return "" }
        var known: [String: String] = [:]
        for t in tokens { known[t.lowercased()] = t }
        let full = try subTokens(raw) { name in
            guard let t = known[FR.strip(name).lowercased()] else {
                throw FRSettingsError("The path “\(raw)”\(cat.isEmpty ? "" : " of Supp Cat 1 “\(cat)”") uses {\(name)}, which isn't a fill-in. Use \(tokens.map { "{\($0)}" }.joined(separator: ", ")).")
            }
            return "{\(t)}"
        }
        let bare = subTokens(full) { _ in "" }
        if bare.contains("{") || bare.contains("}") { throw FRSettingsError("The path “\(raw)” has an unmatched { or }.") }
        let absolute = full.hasPrefix("/")
        let n = normPath(full)
        return absolute ? n : String(n.drop(while: { $0 == "/" }))
    }

    static func cleanCategories(_ v: Any?, withPath: Bool = false) throws -> [J] {
        var cats: [J] = []
        var seen = Set<String>()
        for cv in v as? [Any] ?? [] {
            guard let c = cv as? J else { continue }
            let cat = FR.strip(FR.str(c["cat"]))
            let folder = FR.strip(normPath(c["folder"]), "/")
            let path = withPath ? try cleanRoutePath(c["path"], cat) : ""
            if !cat.isEmpty && (!folder.isEmpty || path.hasPrefix("/")) && !seen.contains(cat.lowercased()) {
                seen.insert(cat.lowercased())
                var row: J = ["cat": cat, "folder": folder]
                if withPath { row["path"] = path }
                cats.append(row)
            }
        }
        return cats
    }

    /// The file's values in a path's fill-ins: (path, missing fill-ins). "/" in a value becomes "-".
    static func fillPath(_ template: String, _ values: [String: String]) -> (String, [String]) {
        var missing: [String] = []
        let out = subTokens(template) { name in
            let v = FR.strip(values[name] ?? "")
            if v.isEmpty { missing.append(name); return "" }
            return v.replacingOccurrences(of: "/", with: "-")
        }
        return (out, missing)
    }

    /// (root, categories) an automatic zone routes into.
    static func treeOf(_ s: J, _ zone: J) -> (String, [J]) {
        if FR.str(zone["mode"]) == "tree" { return (FR.str(zone["root"]), zone["categories"] as? [J] ?? []) }
        return (FR.str(s["root"]), s["categories"] as? [J] ?? [])
    }

    static func cleanExceptions(_ v: Any?, mode: String, upload: String) -> J {
        let e = v as? J ?? [:]
        let keys = noMetaTypes.map { $0.0 }
        var picked = (e["no_meta"] as? [Any] ?? []).map { FR.str($0) }
        let ver = FR.int(e["v"])
        if !(ver == 2 || ver == exceptionsVersion) && picked.contains("psd") { picked.append("psb") }
        let noMeta = keys.filter { picked.contains($0) }
        var names: [String] = []
        var seen = Set<String>()
        var raw: [Any] = []
        if let s = e["exempt_folders"] as? String { raw = s.components(separatedBy: ",") } else { raw = e["exempt_folders"] as? [Any] ?? [] }
        for nv in raw {
            let n = FR.strip(FR.strip(FR.strip(FR.str(nv)), "/"))
            if !n.isEmpty && !n.contains("/") && !seen.contains(n.lowercased()) {
                seen.insert(n.lowercased())
                names.append(String(n.prefix(80)))
            }
        }
        var fb = FR.str(e["date_fallback"])
        if fb == "off" || !dateFallbacks.contains(fb) { fb = "through" }
        return ["v": exceptionsVersion, "no_meta": noMeta, "exempt_folders": Array(names.prefix(30)),
                "date_fallback": autoModes.contains(mode) ? fb : "through",
                "video": FR.truthy(e["video"]) && upload == "files"]
    }

    static func noMetaExtensions(_ zone: J) -> [String] {
        let keys = Set(((zone["exceptions"] as? J)?["no_meta"] as? [Any] ?? []).map { FR.str($0) })
        return noMetaTypes.filter { keys.contains($0.0) }.flatMap { $0.1 }
    }

    static func extensions(_ s: J) -> [String] {
        return baseExtensions + (FR.truthy(s["extended_types"]) ? extendedExtensions : [])
    }

    static func zoneExtensions(_ s: J, _ zone: J) -> [String] {
        var exts = extensions(s)
        for x in noMetaExtensions(zone) where !exts.contains(x) { exts.append(x) }
        if FR.truthy((zone["exceptions"] as? J)?["video"]) { exts += videoExtensions }
        return exts
    }

    static func exemptReason(_ zone: J, _ f: FRFile) -> String? {
        let e = zone["exceptions"] as? J ?? [:]
        if f.video { return "video" }
        if noMetaExtensions(zone).contains(f.ext) { return "\(f.ext.uppercased()) may have no metadata" }
        for nv in e["exempt_folders"] as? [Any] ?? [] {
            let n = FR.str(nv).lowercased()
            for w in f.whereIn where FR.fnmatch(w.lowercased(), n) { return "in folder “\(w)”" }
        }
        return nil
    }

    static func uploadKind(_ zone: J) -> String {
        let u = FR.str(zone["upload"])
        return uploads.contains(u) ? u : "files"
    }

    static func validate(_ s: J) throws -> J {
        var out = defaults()
        var server = FR.strip(FR.str(s["server"]))
        while server.hasSuffix("/") { server.removeLast() }
        if !server.isEmpty && !server.contains("://") { server = "http://" + server }
        if server.isEmpty { throw FRSettingsError("Enter the Elvis server address.") }
        out["server"] = server
        let ln = String(FR.strip(FR.truthy(s["login_name"]) ? FR.str(s["login_name"]) : "Elvis").prefix(60))
        out["login_name"] = ln.isEmpty ? "Elvis" : ln
        let root = normPath(s["root"])
        out["root"] = root.isEmpty ? defaults()["root"]! : root
        let cats = try cleanCategories(s["categories"])
        if cats.isEmpty { throw FRSettingsError("Keep at least one category.") }
        out["categories"] = cats
        let labels = Set(FRMeta.allFieldLabels())
        out["extended_types"] = FR.truthy(s["extended_types"])
        out["dry_run"] = FR.truthy(s["dry_run"])
        out["retries"] = max(0, min(10, FR.int(s["retries"] ?? 3) ?? 3))
        var zones: [J] = []
        var ids = Set<String>()
        for zv in s["zones"] as? [Any] ?? [] {
            guard let z = zv as? J else { continue }
            let mode = FR.str(z["mode"])
            let name = String(FR.strip(FR.str(z["name"])).prefix(40))
            var zid = FR.str(z["id"]).isEmpty ? "z-" + FR.shortID() : FR.str(z["id"])
            let req: [String]
            if let r = z["required_fields"] as? [Any] { req = r.map { FR.str($0) }.filter { labels.contains($0) } } else { req = FRMeta.defaultRequired() }
            let common: J = ["required_fields": req, "then_open": cleanTargets(z["then_open"]),
                             "open_when": FR.str(z["open_when"]) == "always" ? "always" : "done",
                             "pace": FRPace.clean(z["pace"]),
                             "pace_wait": mode != "shortcut" && FR.truthy(z["pace_wait"])]
            var zone: J
            if mode == "auto" {
                if zones.contains(where: { FR.str($0["mode"]) == "auto" }) { continue }
                zone = ["id": "auto", "name": name.isEmpty ? "Jobs" : name, "mode": "auto", "upload": "files", "note": autoNote]
            } else if mode == "tree" {
                let root = normPath(z["root"])
                let tcats = try cleanCategories(z["categories"], withPath: true)
                let label = name.isEmpty ? "A new automatic drop zone" : "“\(name)”"
                if name.isEmpty { throw FRSettingsError("Each automatic drop zone needs a name.") }
                if root.isEmpty { throw FRSettingsError("\(label) needs a root folder (where its category folders are).") }
                if tcats.isEmpty { throw FRSettingsError("\(label) needs at least one Supp Cat 1 → folder row.") }
                if ids.contains(zid) || zid == "auto" { zid = "z-" + FR.shortID() }
                let upload = uploads.contains(FR.str(z["upload"])) ? FR.str(z["upload"]) : "files"
                zone = ["id": zid, "name": name, "mode": "tree", "upload": upload, "root": root, "categories": tcats,
                        "collection": upload == "files" && !FR.isFalse(z["collection"]), "note": treeNote]
            } else if mode == "shortcut" {
                let path = try localPath(z["path"])
                if name.isEmpty { throw FRSettingsError("Each shortcut drop zone needs a name.") }
                if path.isEmpty { throw FRSettingsError("“\(name)” needs the folder it copies into (on this Mac or a mounted server).") }
                if ids.contains(zid) || zid == "auto" { zid = "z-" + FR.shortID() }
                zone = ["id": zid, "name": name, "mode": "shortcut", "path": path, "upload": "files",
                        "note": "Copies what's dropped into this folder, as it is"]
            } else if mode == "preset" {
                let folder = normPath(z["folder"])
                var coll = FR.strip(FR.str(z["collection"])).replacingOccurrences(of: "/", with: "-")
                if coll.lowercased().hasSuffix(".collection") { coll = String(coll.dropLast(11)) }
                if name.isEmpty || folder.isEmpty { throw FRSettingsError("Each preset drop zone needs a name and an Elvis folder.") }
                if ids.contains(zid) || zid == "auto" { zid = "z-" + FR.shortID() }
                let upload = uploads.contains(FR.str(z["upload"])) ? FR.str(z["upload"]) : "files"
                zone = ["id": zid, "name": name, "mode": "preset", "upload": upload, "folder": folder,
                        "collection": upload == "folders" ? "" : coll, "note": String(FR.str(z["note"]).prefix(120))]
            } else {
                continue
            }
            for (k, v) in common { zone[k] = v }
            zone["exceptions"] = cleanExceptions(z["exceptions"], mode: FR.str(zone["mode"]), upload: FR.str(zone["upload"] ?? "files"))
            ids.insert(FR.str(zone["id"]))
            zones.append(zone)
        }
        if !zones.contains(where: { FR.str($0["mode"]) == "auto" }) { zones.insert(defaultAutoZone(), at: 0) }
        out["zones"] = zones
        let lay = s["layout"] as? J ?? [:]
        let cols = FR.int(lay["columns"] ?? 0) ?? 0
        let size = FR.str(lay["size"])
        out["layout"] = ["columns": (0...4).contains(cols) ? cols : 0, "size": sizes.contains(size) ? size : "regular"] as J
        return out
    }

    static func arrange(_ s: J, order: [String]?, layout: J?) throws -> J {
        var s = s
        if let order = order, !order.isEmpty {
            var pos: [String: Int] = [:]
            for (i, id) in order.enumerated() { pos[id] = i }
            let zones = (s["zones"] as? [J] ?? []).enumerated().sorted { a, b in
                let pa = pos[FR.str(a.element["id"])] ?? pos.count, pb = pos[FR.str(b.element["id"])] ?? pos.count
                return pa != pb ? pa < pb : a.offset < b.offset
            }.map { $0.element }
            s["zones"] = zones
        }
        if let l = layout, !l.isEmpty {
            var cur = s["layout"] as? J ?? [:]
            for (k, v) in l { cur[k] = v }
            s["layout"] = cur
        }
        return try validate(s)
    }
}

/// alpha.157 (user): a route's pace - seconds of pause between files, so a big job doesn't take all of Elvis's
/// preview making (one file at a time, in the order received) or the share from everyone else. 0 = full speed.
enum FRPace {
    static let choices: [Double] = [0, 1, 2, 3, 5, 8, 10, 15, 20, 30, 45, 60, 90, 120]

    static func clean(_ v: Any?) -> Double {
        let d: Double
        if let n = v as? NSNumber { d = n.doubleValue } else if let t = v as? String, let n = Double(t) { d = n } else { d = 0 }
        if !d.isFinite || d <= 0 { return 0 }
        return (min(d, 600) * 2).rounded() / 2
    }

    static func of(_ zone: J) -> Double { return clean(zone["pace"]) }

    /// Seconds a job of `files` files takes at this pace, sending one file in `perFile` seconds.
    static func estimate(files: Int, pace: Double, perFile: Double) -> Double {
        guard files > 0 else { return 0 }
        return Double(files) * max(0, perFile) + Double(files - 1) * pace
    }

    /// "45 s", "12 min", "1 h 05 min".
    static func human(_ secs: Double) -> String {
        let t = Int(secs.rounded())
        if t < 60 { return "\(max(t, 0)) s" }
        if t < 3600 { return "\(Int((Double(t) / 60).rounded())) min" }
        let h = t / 3600, m = Int((Double(t % 3600) / 60).rounded())
        return m == 60 ? "\(h + 1) h 00 min" : String(format: "%d h %02d min", h, m)
    }
}
