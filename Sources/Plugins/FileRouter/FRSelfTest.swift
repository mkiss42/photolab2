// FRSelfTest.swift - File Router plugin: `--selftest <fixture folder>` (CI, tools/build.sh makes the
// fixture). Real drops through the engine, with a stand-in Elvis and stand-in PhotoLab services: nothing
// is uploaded, copied or written. Foundation only, so it also runs where Swift runs without AppKit.

import Foundation

final class FRFakeElvis: FRElvisAPI {
    var folders: Set<String>
    var names: [String: [String: String]] = [:]       // folder -> [lower name: id]
    var collections: [String: String] = [:]            // folder/name -> id
    var log: [String] = []
    var refuseLogin = false
    var refuseNested = false                           // alpha.159: an Elvis that won't make a collection in a collection
    // alpha.164: things going wrong during an upload
    var failUpload: [String: (FRElvisError, Int)] = [:] // file name -> (error, how many times)
    var failRelate: [String: FRElvisError] = [:]        // collection id -> error, once
    var reloginError: FRElvisError?
    var countShort = 0
    var infos: [String: J] = [:]
    var afterUpload: ((String) -> Void)?
    var signedInUser: String? { return "tester" }
    func countIDs(_ ids: [String]) throws -> Int? { return max(0, ids.count - countShort) }
    func assetInfo(_ id: String) throws -> J? { return infos[id] }
    init(folders: Set<String>) { self.folders = folders }
    func login(_ user: String, _ password: String) throws -> J {
        if refuseLogin { throw FRElvisError("refused", 401, "auth") }
        return ["loginSuccess": true, "serverVersion": "6.test"]
    }
    func relogin() throws { if let e = reloginError { throw e } }
    func logout() {}
    func folderExists(_ path: String) throws -> Bool { log.append("exists " + path); return folders.contains(path) }
    func findCollection(_ folder: String, _ name: String) throws -> String? { return collections[folder + "/" + name] }
    func existingNames(_ folder: String, _ n: [String]) throws -> [String: String] {
        let have = names[folder] ?? [:]
        var out: [String: String] = [:]
        for x in n where have[x.lowercased()] != nil { out[x.lowercased()] = have[x.lowercased()] }
        return out
    }
    func collectionMembers(_ id: String) throws -> Set<String> { return [] }
    func createFolder(_ path: String) throws { log.append("mkdir " + path); folders.insert(path) }
    func createCollection(_ folder: String, _ name: String) throws -> String {
        if refuseNested && folder.hasSuffix(".collection") { throw FRElvisError("parent folder does not exist", 404, "notfound") }
        log.append("collection " + folder + "/" + name); let id = "c\(collections.count + 1)"; collections[folder + "/" + name] = id; return id }
    func relate(_ c: String, _ a: String) throws {
        if let e = failRelate.removeValue(forKey: c) { throw e }
        log.append("relate " + c + " " + a)
    }
    func upload(_ path: String, folder: String, autoRename: Bool, replaceID: String?,
                progress: @escaping (Int64, Int64) -> Void, cancelled: @escaping () -> Bool, tick: () -> Void) throws -> String {
        if let (e, n) = failUpload[FR.base(path)], n > 0 { failUpload[FR.base(path)] = (e, n - 1); throw e }
        log.append("upload \(folder)/\(FR.base(path))\(autoRename ? " rename" : "")\(replaceID != nil ? " replace" : "")")
        defer { afterUpload?(FR.base(path)) }
        names[folder, default: [:]][FR.base(path).lowercased()] = "a-" + FR.base(path)
        progress(1, 1); tick()
        return "a-" + FR.base(path)
    }
}

final class FRFakeServices: FRServices {
    var metas: [String: J] = [:]                       // by file name
    var elvis: FRFakeElvis
    var answers: [String: String] = [:]                // halt kind -> choice
    var halts: [String] = []
    var choices: [String: [String]] = [:]              // halt kind -> the choices offered
    var copies: [(sources: [String], into: String, conflict: String)] = []
    var made: [String] = []
    var written: [String: String] = [:]
    weak var engine: FREngine?
    let lock = NSLock()
    init(_ e: FRFakeElvis) { elvis = e }
    func readMeta(_ paths: [String]) throws -> [String: J] {
        var out: [String: J] = [:]
        for p in paths { if let m = metas[FR.base(p)] { out[p] = m } }
        return out
    }
    func credential(name: String, purpose: String, reenter: Bool, message: String?) throws -> (String, String) { return ("tester", "secret") }
    func makeElvis(_ server: String) throws -> FRElvisAPI { return elvis }
    func copy(_ sources: [String], into: String, conflict: String, progress: @escaping (Int64) -> Void, cancelled: @escaping () -> Bool) -> J {
        lock.lock(); copies.append((sources, into, conflict)); lock.unlock()
        progress(1)
        return ["done": sources.map { ["from": $0, "to": FR.join(into, conflict == "keepBoth" && FileManager.default.fileExists(atPath: FR.join(into, FR.base($0))) ? FREngine.freeName(FR.base($0), [FR.base($0).lowercased()], folder: !$0.contains(".")) : FR.base($0))] }]
    }
    func makeFolders(_ paths: [String]) throws { lock.lock(); made += paths; lock.unlock() }
    func writeShared(_ path: String, _ text: String) -> Bool { lock.lock(); written[path] = text; lock.unlock(); return true }
    func openTarget(_ params: J) -> J { return ["opened": false, "error": "test"] }
    func emit(_ job: J) {
        guard let h = job["halt"] as? J, let id = job["job"] as? String else { return }
        let kind = FR.str(h["kind"])
        lock.lock()
        choices[kind] = (h["choices"] as? [J] ?? []).map { FR.str($0["id"]) }
        if halts.last == kind + "#" + id { lock.unlock(); return }
        halts.append(kind + "#" + id)
        lock.unlock()
        let choice = answers[kind] ?? "cancel"
        DispatchQueue.global().async { [weak self] in _ = try? self?.engine?.resolve(id, choice) }
    }
    func log(_ text: String, warn: Bool) {}
    func attention(_ on: Bool) {}
    func foldersChanged(_ folders: [String]) {}
    var haltKinds: [String] { lock.lock(); defer { lock.unlock() }; return halts.map { String($0.split(separator: "#")[0]) } }
}

private func BD_int(_ v: Any?) -> Int { return (v as? Int) ?? Int(FR.str(v)) ?? 0 }

enum FRSelfTest {
    static func meta(cat1: String, cat2: String, date: String = "2026:01:01 10:00:00", caption: String = "Fine") -> J {
        var m: J = ["XMP-photoshop:SupplementalCategories": [cat1, cat2], "ExifIFD:DateTimeOriginal": date, "XMP-dc:Description": caption]
        if cat2.isEmpty { m["XMP-photoshop:SupplementalCategories"] = [cat1] }
        return m
    }

    static func settings(_ fixture: String, dryRun: Bool = false) -> J {
        let raw: J = ["server": "elvis.example", "root": "/Root", "dry_run": dryRun,
                      "categories": [["cat": "Event", "folder": "Events"], ["cat": "Stock", "folder": "Stock"]],
                      "zones": [["id": "p1", "name": "Preset", "mode": "preset", "folder": "/Drop/Here", "collection": "", "required_fields": ["Supp Cat 1"]],
                                ["id": "auto", "name": "Jobs", "mode": "auto", "required_fields": ["Supp Cat 1", "Supp Cat 2", "Description/Caption"]],
                                ["id": "f1", "name": "Folders", "mode": "preset", "upload": "folders", "folder": "/Drop/Folders", "required_fields": ["Description/Caption"]],
                                ["id": "s1", "name": "Shortcut", "mode": "shortcut", "path": FR.join(fixture, "shortcut/dest")],
                                ["id": "t1", "name": "Tree", "mode": "tree", "root": "/Other",
                                 "categories": [["cat": "Event", "folder": "Ev", "path": "{year}/{Cat2}"]], "collection": false]]]
        return (try? FRConfig.validate(raw)) ?? [:]
    }

    /// Runs one drop; returns the final job state.
    static func drop(_ e: FREngine, _ zone: String, _ paths: [String]) -> J {
        guard let first = try? e.start(zone, paths) else { return ["stage": "not started"] }
        let id = FR.str(first["job"])
        let end = Date().addingTimeInterval(20)
        while Date() < end {
            if let c = e.current(), FR.str(c["job"]) == id, ["done", "error", "cancelled"].contains(FR.str(c["stage"])) { return c }
            usleep(20_000)
        }
        return ["stage": "timeout"]
    }

    static var verbose = false
    static func run(_ fixture: String) -> Int32 {
        var passed = 0, failed = 0
        var lastHalts: [String] = [], lastLog: [String] = []
        var svRef: FRFakeServices? = nil
        func sv_halts() -> [String] { return svRef?.haltKinds ?? [] }
        func sv_log() -> [String] { return svRef?.elvis.log ?? [] }
        func check(_ id: String, _ ok: Bool, _ what: String) {
            print("\(ok ? "PASS" : "FAIL") \(id) \(what)")
            if !ok { print("  halts: \(lastHalts) log: \(lastLog.prefix(12))") }
            if ok { passed += 1 } else { failed += 1 }
        }
        // T-FR-1 settings: kept as the app keeps them; zones only the app knows come back from automatic-zones.json
        let s = settings(fixture)
        let modes = (s["zones"] as? [J] ?? []).map { FR.str($0["mode"]) }
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-1", modes == ["preset", "auto", "preset", "shortcut", "tree"] && FR.str(s["server"]) == "http://elvis.example",
              "settings: every kind of zone kept in order, server address completed")
        let files = FRConfig.files(s)
        var mem: [String: Data] = [:]
        // settings.json saved by an older module without the app-only zones
        var old = s
        old["zones"] = (s["zones"] as? [J] ?? []).filter { !["tree", "shortcut"].contains(FR.str($0["mode"])) }
        let savedDir = FRConfig.dataDir
        FRConfig.dataDir = "/fr-selftest"
        mem[FRConfig.settingsPath] = FR.json(old, pretty: true).data(using: .utf8)
        mem[FR.join(FRConfig.dataDir, FRConfig.treesFile)] = files[1].1.data(using: .utf8)
        let savedRead = FRConfig.read
        FRConfig.read = { mem[$0] }
        let loaded = FRConfig.load()
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-2", (loaded["zones"] as? [J] ?? []).map { FR.str($0["mode"]) } == modes && FR.str(loaded["root"]) == "/Root",
              "settings saved without the app-only zones get them back in place from automatic-zones.json")
        FRConfig.read = { _ in nil }
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-3", FR.str(FRConfig.load()["server"]) == "http://elvis.example" && !(FRConfig.load()["zones"] as? [J] ?? []).isEmpty,
              "no settings yet: placeholders (no real server in the repository)")
        // metadata checks
        let (missing, fill) = FRMeta.check(meta(cat1: "Event", cat2: "", caption: "#####FILL#####"), ["Supp Cat 1", "Supp Cat 2", "Headline"])
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-4", missing == ["Supp Cat 2", "Headline"] && fill == ["Description"] && FRMeta.captureDate(meta(cat1: "x", cat2: "y")) == "20260101",
              "required fields, #####FILL##### and the capture date")
        let (pl, why) = FREngine.plan(meta(cat1: "event", cat2: "Gala"), root: "/Root", categories: s["categories"] as? [J] ?? [])
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-5", pl?.folder == "/Root/Events/2026" && pl?.name == "20260101_Event_Gala" && why.isEmpty,
              "job naming convention: folder and collection")
        FREngine.stillWrittenAge = 0            // the fixture was just made: no waiting for "still being written"
        // drops
        let elvis = FRFakeElvis(folders: ["/Root", "/Root/Events", "/Drop", "/Drop/Here", "/Drop/Folders"])
        elvis.names["/Root/Events/2026"] = ["a_0002.jpg": "x2"]
        let sv = FRFakeServices(elvis)
        svRef = sv
        let e = FREngine(services: sv, settings: s)
        sv.engine = e
        let d = FR.join(fixture, "drop")
        sv.metas = ["A_0001.jpg": meta(cat1: "Event", cat2: "Gala"), "A_0002.jpg": meta(cat1: "Event", cat2: "Gala")]
        sv.answers = ["create_folder": "create", "duplicates": "skip"]
        var j = drop(e, "auto", [FR.join(d, "A_0001.jpg"), FR.join(d, "A_0002.jpg")])
        // the year folder is new, so A_0002's duplicate isn't known before the folder exists: both go up
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-6", FR.str(j["stage"]) == "done" && elvis.log.contains("mkdir /Root/Events/2026")
              && elvis.log.contains("collection /Root/Events/2026/20260101_Event_Gala") && elvis.log.filter { $0.hasPrefix("upload") }.count == 2
              && elvis.log.contains("relate c1 a-A_0001.jpg"), "Jobs zone: new year folder asked and made, collection made, files linked")
        let hist = sv.written[FREngine.historyPath] ?? ""
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-7", hist.contains("20260101_Event_Gala.collection") && hist.hasSuffix("\n"), "the History line is saved through PhotoLab")
        elvis.log.removeAll()
        sv.halts.removeAll()
        j = drop(e, "auto", [FR.join(d, "A_0001.jpg"), FR.join(d, "A_0002.jpg")])
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-8", FR.str(j["stage"]) == "done" && sv.haltKinds == ["duplicates"] && !elvis.log.contains(where: { $0.hasPrefix("upload") }),
              "same drop again: both names already in Elvis, skipped")
        elvis.log.removeAll(); sv.halts.removeAll()
        sv.metas["A_0001.jpg"] = meta(cat1: "Event", cat2: "Gala", caption: "")
        j = drop(e, "auto", [FR.join(d, "A_0001.jpg")])
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-9", FR.str(j["stage"]) == "cancelled" && sv.haltKinds == ["metadata"] && elvis.log.isEmpty,
              "missing required metadata stops the drop before Elvis is touched")
        sv.halts.removeAll()
        sv.metas["A_0001.jpg"] = meta(cat1: "Unknown", cat2: "Gala")
        sv.answers["nonconforming"] = "zone:p1"
        j = drop(e, "auto", [FR.join(d, "A_0001.jpg")])
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-10", FR.str(j["stage"]) == "done" && sv.haltKinds.first == "nonconforming" && elvis.log.contains("upload /Drop/Here/A_0001.jpg"),
              "a file outside the category list: offered the preset zone, sent there")
        // folders: XMP blocks
        elvis.log.removeAll(); sv.halts.removeAll()
        sv.metas["y.jpg"] = meta(cat1: "Event", cat2: "Gala")
        j = drop(e, "f1", [FR.join(fixture, "folders/Dirty")])
        let items = ((j["halt"] as? J)?["items"] as? [J]) ?? []
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-11", FR.str(j["stage"]) == "cancelled" && sv.haltKinds == ["metadata"] && items.isEmpty && elvis.log.isEmpty,
              "whole-folder upload with an XMP file stops")
        sv.halts.removeAll()
        sv.metas["x.jpg"] = meta(cat1: "Event", cat2: "Gala")
        j = drop(e, "f1", [FR.join(fixture, "folders/Clean")])
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-12", FR.str(j["stage"]) == "done" && elvis.log.contains("mkdir /Drop/Folders/Clean") && elvis.log.contains("mkdir /Drop/Folders/Clean/Sub")
              && elvis.log.contains("upload /Drop/Folders/Clean/Sub/x.jpg"), "whole-folder upload mirrors the folder tree")
        // dry run
        let sd = settings(fixture, dryRun: true)
        let e2 = FREngine(services: sv, settings: sd)
        sv.engine = e2
        elvis.log.removeAll(); sv.halts.removeAll()
        sv.metas["A_0001.jpg"] = meta(cat1: "Event", cat2: "Gala")
        sv.answers["dry_run"] = "cancel"
        j = drop(e2, "p1", [FR.join(d, "A_0001.jpg")])
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-13", FR.str(j["stage"]) == "cancelled" && sv.haltKinds.last == "dry_run" && !elvis.log.contains(where: { $0.hasPrefix("upload") || $0.hasPrefix("mkdir") }),
              "dry run: the plan only, nothing uploaded or created")
        // shortcut zones
        sv.engine = e
        sv.halts.removeAll()
        sv.answers["duplicates"] = "keep"
        let src = FR.join(fixture, "shortcut/src")
        j = drop(e, "s1", [FR.join(src, "one.txt"), FR.join(src, "Dir")])
        let dest = FR.join(fixture, "shortcut/dest")
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-14", FR.str(j["stage"]) == "done" && sv.haltKinds == ["duplicates"] && sv.copies.count == 2
              && sv.copies.allSatisfy { $0.into == dest && $0.conflict == "keepBoth" }, "shortcut zone: same name kept both, copied through PhotoLab")
        sv.copies.removeAll(); sv.halts.removeAll()
        sv.answers["duplicates"] = "replace"
        j = drop(e, "s1", [FR.join(src, "Dir")])
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-15", FR.str(j["stage"]) == "done" && sv.made.contains(FR.join(dest, "Dir/Inner"))
              && sv.copies.contains { $0.into == FR.join(dest, "Dir/Inner") && $0.conflict == "replace" },
              "shortcut zone: Replace on a folder copies into the existing one")
        sv.copies.removeAll(); sv.halts.removeAll()
        sv.answers["duplicates"] = "skip"
        j = drop(e, "s1", [FR.join(src, "one.txt")])
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-16", FR.str(j["stage"]) == "done" && sv.copies.isEmpty, "shortcut zone: Skip copies nothing")
        // alpha.157: a paced route copies file by file with its pause between
        var sp = settings(fixture, dryRun: false)
        sp["zones"] = (sp["zones"] as? [J] ?? []).map { z -> J in var c = z; if FR.str(c["id"]) == "s1" { c["pace"] = 0.5 }; return c }
        let e3 = FREngine(services: sv, settings: sp)
        sv.engine = e3
        sv.copies.removeAll(); sv.halts.removeAll(); sv.made.removeAll()
        sv.answers["duplicates"] = "keep"
        let t0 = Date()
        j = drop(e3, "s1", [FR.join(src, "Dir")])
        let took = Date().timeIntervalSince(t0)
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-20", FR.str(j["stage"]) == "done" && sv.copies.count == 2 && sv.copies.allSatisfy { $0.sources.count == 1 }
              && sv.made.contains(FR.join(dest, "Dir 2/Inner")) && sv.copies.contains { $0.into == FR.join(dest, "Dir 2/Inner") } && took >= 0.5
              && FRPace.clean("5") == 5 && FRPace.clean(-1) == 0 && FRPace.clean(1000) == 600 && FRPace.human(3700) == "1 h 02 min"
              && FRPace.human(42) == "42 s" && FRPace.estimate(files: 3, pace: 2, perFile: 1) == 7,
              "paced route: file by file with its pause between (folders made first, Keep Both kept); pace values and time estimates")
        sv.engine = e
        // T-FR-17 (PhotoLab alpha.96): World Region is never checked - not required, not offered, a FILL in it ignored
        let wr: J = ["XMP-iptcExt:LocationShown": [["City": "Town", "WorldRegion": FRMeta.fill]] as [Any],
                     "XMP-iptcExt:LocationShownWorldRegion": FRMeta.fill, "XMP-dc:Description": "Fine"]
        let (wrMissing, wrFill) = FRMeta.check(wr, ["Location Shown: City", "Location Shown: World Region", "Location Created: World Region", "Description/Caption"])
        let (wrMissing2, _) = FRMeta.check(["XMP-iptcExt:LocationShown": [["City": "Town"]] as [Any]], ["Location Shown: World Region"])
        check("T-FR-17", wrMissing.isEmpty && wrFill.isEmpty && wrMissing2.isEmpty && !FRMeta.allFieldLabels().contains { $0.contains("World Region") },
              "World Region never checked (missing or FILL), not offered in Settings")
        // T-FR-29 (PhotoLab alpha.170, user): Contact Web URLs is not checked either - even in a route that still lists it
        let (cwMissing, cwFill) = FRMeta.check(["XMP-iptcCore:CreatorContactInfo": ["CiUrlWork": FRMeta.fill, "CiEmailWork": "a@b.c"]] as J,
                                               ["Contact Web URLs", "Contact Emails"])
        check("T-FR-29", cwMissing.isEmpty && cwFill.isEmpty && !FRMeta.allFieldLabels().contains("Contact Web URLs"),
              "Contact Web URLs never checked (missing or FILL), not offered in Settings")
        // T-FR-18 (PhotoLab alpha.96): a drop while one is routed waits its turn and starts by itself after it
        sv.copies.removeAll(); sv.halts.removeAll()
        sv.answers["duplicates"] = "hold"          // not a choice: the first drop stays waiting for the user
        let firstJob = (try? e.start("s1", [FR.join(src, "one.txt")])) ?? [:]
        var held = false
        for _ in 0..<500 { if FR.str(e.current()?["stage"]) == "halted" { held = true; break }; usleep(10_000) }
        let q0 = try? e.start("s1", [FR.join(src, "one.txt")])     // alpha.164: the same drop again is refused
        let q1 = (try? e.start("s1", [FR.join(src, "one.txt"), FR.join(src, "Dir/two.txt")])) ?? [:]
        let q2 = (try? e.start("s1", [FR.join(src, "Dir")])) ?? [:]
        let shown = (e.current()?["queued"] as? [Any] ?? []).count
        sv.answers["duplicates"] = "skip"
        _ = try? e.resolve(FR.str(firstJob["job"]), "skip")
        let until = Date().addingTimeInterval(20)
        while Date() < until && (e.busy || sv.haltKinds.count < 3) { usleep(10_000) }
        sv.lock.lock(); let ran = Set(sv.halts.map { $0.split(separator: "#").last.map(String.init) ?? "" }).count; sv.lock.unlock()
        check("T-FR-18", q0 == nil && held && BD_int(q1["queued"]) == 1 && BD_int(q2["queued"]) == 2 && shown == 2 && ran == 3 && e.queuedCount == 0 && !e.busy,
              "drops made while one is routed wait in line and run one after the other by themselves")
        // alpha.158 (Turnover): subfolders as collections inside the job's collection
        let savedElvis = sv.elvis
        let el2 = FRFakeElvis(folders: ["/Drop", "/Drop/Here"])
        sv.elvis = el2
        var sc = settings(fixture, dryRun: false)
        sc["zones"] = (sc["zones"] as? [J] ?? []).map { z -> J in var c = z; if FR.str(c["id"]) == "p1" { c["collection"] = "Job" }; return c }
        let e4 = FREngine(services: sv, settings: sc)
        sv.engine = e4
        sv.halts.removeAll()
        sv.metas["x.jpg"] = meta(cat1: "Event", cat2: "Gala")
        sv.metas["A_0002.jpg"] = meta(cat1: "Event", cat2: "Gala")
        let clean = FR.join(fixture, "folders/Clean")
        var jsc: J = ["stage": "not started"]
        if let first = try? e4.start("p1", [clean, FR.join(d, "A_0002.jpg")], options: ["sub_collections": [["path": clean, "name": "Clean"]]]) {
            let id = FR.str(first["job"]), end = Date().addingTimeInterval(20)
            while Date() < end {
                if let c = e4.current(), FR.str(c["job"]) == id, ["done", "error", "cancelled"].contains(FR.str(c["stage"])) { jsc = c; break }
                usleep(20_000)
            }
        }
        lastHalts = sv_halts(); lastLog = sv_log()
        let firstOK = FR.str(jsc["stage"]) == "done" && el2.log.contains("collection /Drop/Here/Job") && el2.log.contains("collection /Drop/Here/Job.collection/Clean")
              && el2.log.contains("relate c1 c2") && el2.log.contains("relate c2 a-x.jpg") && el2.log.contains("relate c1 a-A_0002.jpg")
              && el2.log.filter { $0 == "relate c1 c2" }.count == 1
        // the same drop again on an Elvis that refuses collections in collections: a folder named after the job collection
        let el3 = FRFakeElvis(folders: ["/Drop", "/Drop/Here"])
        el3.refuseNested = true
        sv.elvis = el3
        sv.answers["duplicates"] = "skip"
        var jsc2: J = ["stage": "not started"]
        if let first = try? e4.start("p1", [clean], options: ["sub_collections": [["path": clean, "name": "Clean"], ["path": FR.join(fixture, "folders/Dirty"), "name": "Dirty"]]]) {
            let id = FR.str(first["job"]), end = Date().addingTimeInterval(20)
            while Date() < end {
                if let c = e4.current(), FR.str(c["job"]) == id, ["done", "error", "cancelled"].contains(FR.str(c["stage"])) { jsc2 = c; break }
                usleep(20_000)
            }
        }
        check("T-FR-21", firstOK && FR.str(jsc2["stage"]) == "done" && el3.log.contains("mkdir /Drop/Here/Job") && el3.log.contains("collection /Drop/Here/Job/Clean"),
              "subfolders as collections named like them inside the job's collection (nested files too), loose files in the job's; an Elvis that won't: in a folder named after it")
        // alpha.160: Turnover's preview of the destination, and a folder chosen instead of it
        let pv = FREngine.preview(zone: (s["zones"] as? [J] ?? []).first { FR.str($0["id"]) == "auto" } ?? [:], settings: s,
                                  metas: [meta(cat1: "Event", cat2: "Gala"), meta(cat1: "Event", cat2: "Gala"), meta(cat1: "Nope", cat2: "X")])
        let pp = FREngine.preview(zone: (sc["zones"] as? [J] ?? []).first { FR.str($0["id"]) == "p1" } ?? [:], settings: sc, metas: [[:], [:]])
        let el4 = FRFakeElvis(folders: ["/Drop", "/Drop/Here", "/Picked", "/Picked/Folder"])
        sv.elvis = el4
        var jo: J = ["stage": "not started"]
        if let first = try? e4.start("p1", [FR.join(d, "A_0002.jpg")], options: ["folder": "/Picked/Folder"]) {
            let id = FR.str(first["job"]), end = Date().addingTimeInterval(20)
            while Date() < end {
                if let c = e4.current(), FR.str(c["job"]) == id, ["done", "error", "cancelled"].contains(FR.str(c["stage"])) { jo = c; break }
                usleep(20_000)
            }
        }
        // alpha.161: a shortcut zone copies into a folder chosen instead (Turnover's archive step)
        sv.copies.removeAll(); sv.halts.removeAll()
        let altDir = FR.join(fixture, "folders")
        let es = FREngine(services: sv, settings: settings(fixture))
        sv.engine = es
        var jo2: J = ["stage": "not started"]
        if let first = try? es.start("s1", [FR.join(fixture, "shortcut/src/one.txt")], options: ["folder": altDir]) {
            let id = FR.str(first["job"]), end = Date().addingTimeInterval(20)
            while Date() < end {
                if let c = es.current(), FR.str(c["job"]) == id, ["done", "error", "cancelled"].contains(FR.str(c["stage"])) { jo2 = c; break }
                usleep(20_000)
            }
        }
        // alpha.162: a "whole folders" zone puts the dropped folder into a folder chosen instead
        let el5 = FRFakeElvis(folders: ["/Drop", "/Drop/Folders", "/Picked", "/Picked/Folder"])
        sv.elvis = el5
        sv.halts.removeAll()
        let ef = FREngine(services: sv, settings: settings(fixture))
        sv.engine = ef
        var jf: J = ["stage": "not started"]
        if let first = try? ef.start("f1", [FR.join(fixture, "folders/Clean")], options: ["folder": "/Picked/Folder"]) {
            let id = FR.str(first["job"]), end = Date().addingTimeInterval(20)
            while Date() < end {
                if let c = ef.current(), FR.str(c["job"]) == id, ["done", "error", "cancelled"].contains(FR.str(c["stage"])) { jf = c; break }
                usleep(20_000)
            }
        }
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-23", FR.str(jf["stage"]) == "done" && el5.log.contains("upload /Picked/Folder/Clean/Sub/x.jpg") && !el5.log.contains(where: { $0.contains("/Drop/Folders/Clean") }),
              "whole-folders zone: the dropped folder goes into a folder chosen instead")
        // alpha.163: files in the selects folder without the required metadata, confirmed as intentional
        let el6 = FRFakeElvis(folders: ["/Drop", "/Drop/Here"])
        sv.elvis = el6
        sv.halts.removeAll()
        sv.metas["x.jpg"] = [:]
        sv.answers["metadata"] = "intentional"
        let ei = FREngine(services: sv, settings: settings(fixture))
        sv.engine = ei
        func runTo(_ en: FREngine, _ zone: String, _ paths: [String], _ opts: J) -> J {
            guard let first = try? en.start(zone, paths, options: opts) else { return ["stage": "not started"] }
            let id = FR.str(first["job"]), end = Date().addingTimeInterval(20)
            while Date() < end {
                if let c = en.current(), FR.str(c["job"]) == id, ["done", "error", "cancelled"].contains(FR.str(c["stage"])) { return c }
                usleep(20_000)
            }
            return ["stage": "timeout"]
        }
        let ji = runTo(ei, "p1", [FR.join(fixture, "folders/Clean")], ["selects_name": "Clean"])
        let askedIntent = sv_halts().contains("metadata")
        sv.halts.removeAll()
        let jn = runTo(ei, "p1", [FR.join(fixture, "folders/Clean")], [:])          // not in the selects folder: blocked
        lastHalts = sv_halts(); lastLog = sv_log()
        check("T-FR-24", FR.str(ji["stage"]) == "done" && askedIntent && el6.log.contains("upload /Drop/Here/x.jpg")
              && FR.str(jn["stage"]) != "done" && FREngine.inSelects("/J/02 Selects/a/x.jpg", "02 selects") && !FREngine.inSelects("/J/02 Selects", "02 Selects"),
              "selects-folder files without the required metadata: Confirm as intentional lets the job through; elsewhere they still stop it")
        sv.answers.removeValue(forKey: "metadata")
        sv.metas["x.jpg"] = meta(cat1: "Event", cat2: "Gala")
        sv.elvis = el4
        let shortcutOK = FR.str(jo2["stage"]) == "done" && sv.copies.count == 1 && sv.copies.first?.into == altDir
        sv.engine = e4
        check("T-FR-22", shortcutOK && pv.count == 1 && pv.first?.folder == "/Root/Events/2026" && pv.first?.collection == "20260101_Event_Gala" && pv.first?.files == 2
              && pp.first?.folder == "/Drop/Here" && pp.first?.collection == "Job" && pp.first?.files == 2
              && FR.str(jo["stage"]) == "done" && el4.log.contains("upload /Picked/Folder/A_0002.jpg") && el4.log.contains("collection /Picked/Folder/Job"),
              "destination preview from the files' metadata (unplaceable files left out); a folder chosen instead keeps the collection's name; a shortcut copies into a folder chosen instead")
        sv.elvis = savedElvis
        sv.engine = e
        // alpha.156 (user): routes exported from one File Router and imported into another.
        var mine = FRConfig.defaults()
        mine["zones"] = [FRConfig.defaultAutoZone(),
                         ["id": "z-a", "name": "Elvis Turnover", "mode": "preset", "folder": "/Photos/In", "collection": "", "upload": "files"] as J,
                         ["id": "z-b", "name": "Archive", "mode": "shortcut", "path": "/Volumes/Share/Archive"] as J]
        mine = (try? FRConfig.validate(mine)) ?? mine
        let doc = FRRoutesIO.exportDoc(mine, ids: ["z-a", "z-b", "auto"], date: "2026-12-11")
        let fileData = Data(FR.json(doc, pretty: true).utf8)
        let back = (try? FRRoutesIO.parse(fileData)) ?? []
        var theirs = FRConfig.defaults()
        theirs["zones"] = [FRConfig.defaultAutoZone(),
                           ["id": "z-x", "name": "archive", "mode": "shortcut", "path": "/Volumes/Other/Old"] as J]
        theirs = (try? FRConfig.validate(theirs)) ?? theirs
        let plan = FRRoutesIO.plan(back, current: theirs)
        let kept = (try? FRRoutesIO.merge(theirs, plan.map { ($0, $0.clash == nil ? FRRoutesIO.Choice.add : .keepBoth) })) ?? [:]
        let replaced = (try? FRRoutesIO.merge(theirs, plan.map { ($0, $0.clash == nil ? FRRoutesIO.Choice.add : .replace) })) ?? [:]
        let skipped = (try? FRRoutesIO.merge(theirs, plan.map { ($0, $0.clash == nil ? FRRoutesIO.Choice.add : .skip) })) ?? [:]
        func zn(_ s: J) -> [String] { return (s["zones"] as? [J] ?? []).map { FR.str($0["name"]) } }
        let rz = (replaced["zones"] as? [J] ?? []).first { FR.str($0["id"]) == "z-x" }
        var badFile = false
        do { _ = try FRRoutesIO.parse(Data("{\"zones\": []}".utf8)) } catch { badFile = true }
        check("T-FR-19", back.count == 2 && !fileData.isEmpty && !String(data: fileData, encoding: .utf8)!.contains("\"id\"")
                && !String(data: fileData, encoding: .utf8)!.contains("server")
                && plan.map { $0.clash } == [nil, "z-x"]
                && zn(kept) == ["Jobs", "archive", "Elvis Turnover", "Archive (2)"]
                && zn(replaced) == ["Jobs", "archive", "Elvis Turnover"] && FR.str(rz?["path"]) == "/Volumes/Share/Archive"
                && zn(skipped) == ["Jobs", "archive", "Elvis Turnover"] && badFile
                && Set((kept["zones"] as? [J] ?? []).map { FR.str($0["id"]) }).count == 4,
              "routes: exported without ids, logins or server; imported as new, Keep Both (renamed), Replace (same id, same place) or Skip; other files refused")
        // alpha.164 (user): safeties during an upload
        do {
            FREngine.folderCheckEvery = 0
            let ex = FRFakeElvis(folders: ["/Drop", "/Drop/Here"])
            sv.elvis = ex
            sv.halts.removeAll()
            sv.metas["A_0001.jpg"] = meta(cat1: "Event", cat2: "Gala"); sv.metas["A_0002.jpg"] = meta(cat1: "Event", cat2: "Gala")
            var sj = settings(fixture)
            sj["zones"] = (sj["zones"] as? [J] ?? []).map { z -> J in var c = z; if FR.str(c["id"]) == "p1" { c["collection"] = "Job" }; return c }
            let es2 = FREngine(services: sv, settings: sj)
            sv.engine = es2
            func go(_ paths: [String], _ opts: J = [:]) -> J {
                guard let first = try? es2.start("p1", paths, options: opts) else { return ["stage": "not started"] }
                let id = FR.str(first["job"]), end = Date().addingTimeInterval(20)
                while Date() < end {
                    if let c = es2.current(), FR.str(c["job"]) == id, ["done", "error", "cancelled"].contains(FR.str(c["stage"])) { return c }
                    usleep(20_000)
                }
                return ["stage": "timeout"]
            }
            // the same name twice in one drop still stops it before anything is sent (names must be unique in a folder)
            let jsame = go([FR.join(d, "A_0001.jpg"), FR.join(fixture, "dupe/A_0001.jpg")])
            let sameStopped = FR.str(jsame["stage"]) == "cancelled" && sv.haltKinds.contains("same_names") && ex.log.isEmpty
            sv.halts.removeAll()
            let three = [FR.join(d, "A_0001.jpg"), FR.join(d, "A_0002.jpg")]
            // a name taken by "someone else" meanwhile, the collection deleted meanwhile
            sv.answers = ["taken": "skip", "collection_gone": "recreate"]
            ex.failUpload["A_0002.jpg"] = (FRElvisError("AlreadyExists: an asset with that path exists", 409, "exists"), 1)
            ex.failRelate["c1"] = FRElvisError("not found", 404, "notfound")
            var savedRecords: [String: String] = [:]
            let j1 = go(three)
            sv.lock.lock(); savedRecords = sv.written; sv.lock.unlock()
            lastHalts = sv_halts(); lastLog = ex.log
            check("T-FR-25", sameStopped && FR.str(j1["stage"]) == "done" && sv.haltKinds.contains("taken") && sv.haltKinds.contains("collection_gone")
                  && ex.log.contains("upload /Drop/Here/A_0001.jpg") && !ex.log.contains("upload /Drop/Here/A_0002.jpg")
                  && ex.log.filter { $0 == "collection /Drop/Here/Job" }.count == 2 && ex.log.contains("relate c2 a-A_0001.jpg"),
                  "same name twice in a drop -> stopped before Elvis; a name taken meanwhile -> asked (skipped); collection deleted meanwhile -> made again")
            // the end count finds one missing -> not complete, the run record is kept; dropping again goes on without questions
            let ex2 = FRFakeElvis(folders: ["/Drop", "/Drop/Here"])
            sv.elvis = ex2
            sv.halts.removeAll()
            ex2.countShort = 1
            let two = [FR.join(d, "A_0001.jpg"), FR.join(d, "A_0002.jpg")]
            let j2 = go(two)
            let kept = sv.written[FREngine.runRecordPath] ?? ""
            let summary2 = j2["summary"] as? J ?? [:]
            let savedReadNow = FRConfig.read
            FRConfig.read = { p in p == FREngine.runRecordPath ? sv.written[p].map { Data($0.utf8) } : savedReadNow(p) }
            ex2.countShort = 0
            ex2.log.removeAll(); sv.halts.removeAll()
            let j3 = go(two)
            FRConfig.read = savedReadNow
            lastHalts = sv_halts(); lastLog = ex2.log
            check("T-FR-26", FR.str(j2["stage"]) == "done" && BD_int(summary2["failed"]) == 1 && kept.contains("a-A_0001.jpg")
                  && FR.str(j3["stage"]) == "done" && !sv.haltKinds.contains("duplicates") && !ex2.log.contains(where: { $0.hasPrefix("upload") })
                  && sv.written[FREngine.runRecordPath] == "{}" && !savedRecords.isEmpty,
                  "end count short -> the job isn't complete, the run record stays; the same drop again skips what that run put in Elvis, then clears it")
            // the login expires mid-upload (Elvis says why); then no permission in the folder
            let ex3 = FRFakeElvis(folders: ["/Drop", "/Drop/Here"])
            sv.elvis = ex3
            sv.halts.removeAll()
            sv.answers = ["login_expired": "login", "denied": "cancel"]
            ex3.failUpload["A_0001.jpg"] = (FRElvisError("Not logged in", 401, "auth"), 1)
            ex3.reloginError = FRElvisError("Your password has expired", 401, "auth")
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { ex3.reloginError = nil }
            let j4 = go([FR.join(d, "A_0001.jpg")])
            let expiredOK = FR.str(j4["stage"]) == "done" && sv.haltKinds.contains("login_expired") && ex3.log.contains("upload /Drop/Here/A_0001.jpg")
            ex3.reloginError = nil
            sv.halts.removeAll()
            ex3.failUpload["A_0002.jpg"] = (FRElvisError("Permission denied", 403, "auth"), 5)
            let j5 = go([FR.join(d, "A_0002.jpg")])
            lastHalts = sv_halts(); lastLog = ex3.log
            check("T-FR-27", expiredOK && FR.str(j5["stage"]) == "cancelled" && sv.haltKinds.contains("denied"),
                  "login expired mid-upload -> asked with Elvis's reason, then goes on; no permission -> stops at once")
            // the folder moved away mid-upload; the collection made by someone else; the archive offers no Replace
            let ex4 = FRFakeElvis(folders: ["/Drop", "/Drop/Here"])
            sv.elvis = ex4
            sv.halts.removeAll()
            ex4.collections["/Drop/Here/Job"] = "c9"
            ex4.infos["c9"] = ["assetCreator": "someone", "assetCreated": 1765400000000]
            ex4.names["/Drop/Here"] = ["a_0002.jpg": "x2"]
            ex4.afterUpload = { _ in ex4.folders.remove("/Drop/Here") }
            sv.answers = ["collection_exists": "continue", "duplicates": "copy", "folder_gone": "cancel"]
            let j6 = go([FR.join(d, "A_0001.jpg"), FR.join(d, "A_0002.jpg")], ["no_replace": true])
            lastHalts = sv_halts(); lastLog = ex4.log
            check("T-FR-28", FR.str(j6["stage"]) == "cancelled" && sv.haltKinds.contains("collection_exists") && sv.haltKinds.contains("folder_gone")
                  && !(sv.choices["duplicates"] ?? []).contains("replace") && (sv.choices["duplicates"] ?? []).contains("copy")
                  && ex4.log.filter { $0.hasPrefix("upload") }.count == 1 && !FREngine.whenText(1765400000000).isEmpty,
                  "collection made by someone else -> asked; folder moved away mid-upload -> asked (stopped); no Replace for the archive")
            FREngine.folderCheckEvery = 60
            sv.engine = e
        }
        FRConfig.read = savedRead
        FRConfig.dataDir = savedDir
        print("PASSED \(passed) FAILED \(failed)")
        return failed == 0 ? 0 : 1
    }
}
