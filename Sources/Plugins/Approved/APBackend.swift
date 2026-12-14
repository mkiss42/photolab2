// APBackend.swift - Approved plugin: the page's commands (the app's backend.py): sessions, setup, search, VERIFIED /
// WRONG, the staging area, the "Process staged files" run, approvals, retries, roll back, purging, the audit trail,
// previews, Open / Reveal, the Elvis settings tools. Plain JSON in and out; called on background threads.

import Foundation

final class APBackend {
    let services: APServices
    let store: APStore
    let txn: APTxn
    let collect: APCollect
    private let lock = NSRecursiveLock()
    private var session: J? = nil              // id, name, setup, search, state (assets live in the store)
    private var searchJob: APSearchJob? = nil
    private var runs: [String: APRun] = [:]
    private var busyKind: String? = nil
    private var elvis: APElvis? = nil
    private var elvisError: String? = nil
    private let elvisLock = NSRecursiveLock()

    init(services: APServices) {
        self.services = services
        store = APStore(services: services)
        store.load()
        var elvisRef: (() -> APElvis?)! = nil
        txn = APTxn(store: store, services: services, elvis: { elvisRef() })
        collect = APCollect(store: store, services: services, txn: txn)
        elvisRef = { [weak self] in self?.elvisClient() }
        store.startAutosave()
    }

    private func sync<T>(_ f: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try f() }
    var settings: J { return store.sync { store.settings } }
    var busy: Bool { return sync { busyKind != nil } }

    // MARK: Elvis

    func elvisClient(reenter: Bool = false) -> APElvis? {
        elvisLock.lock(); defer { elvisLock.unlock() }
        let s = settings
        // alpha.167 (user): PhotoLab's Elvis - its address, its login (asked by PhotoLab when needed), its session
        if let e = elvis, !reenter { return e }
        do {
            let c = try APElvis()
            try c.login()
            c.allowedFields = Set(((s["elvis_fields"] as? J) ?? [:]).values.map { AP.str($0) }.filter { !$0.isEmpty })
            elvis = c; elvisError = nil
            return c
        } catch {
            elvis = nil; elvisError = "\(error)"
            return nil
        }
    }

    // MARK: jobs

    private func start(_ kind: String, _ f: @escaping (APJob) throws -> Any) throws -> J {
        let run = APRun(kind)
        try sync {
            if let b = busyKind { throw APError("Another operation (\(b)) is still running.") }
            busyKind = kind
            runs[run.id] = run
        }
        Thread.detachNewThread { [weak self] in
            do { run.result = try f(run.job) } catch {
                run.error = "\(error)"
                self?.store.event("\(kind) failed: \(error)", level: "error")
            }
            self?.store.flush()
            self?.sync { self?.busyKind = nil }
            run.done = true
        }
        return ["job": run.id]
    }

    private func jobPoll(_ p: J) throws -> J {
        guard let run = sync({ runs[AP.str(p["job"])] }) else { throw APError("Unknown job.") }
        let (log, next) = run.job.logFrom(AP.int(p["log_from"]) ?? 0)
        let done = run.done
        var r: J = ["id": run.id, "kind": run.kind, "message": run.job.message, "frac": run.job.frac, "done": done,
                    "error": AP.orNull(run.error), "detail": run.job.detail(), "log": log, "log_next": next]
        if done { r["result"] = run.result }
        return r
    }

    // MARK: sessions

    private func saveSession() {
        guard var s = sync({ session }) else { return }
        s["updated"] = AP.now()
        sync { session = s }
        var rec = s
        rec.removeValue(forKey: "assets")
        store.put("sessions", AP.str(s["id"]), rec)
    }

    private var sid: String { return AP.str(sync { session?["id"] }) }
    private func assets() -> [String: J] { return store.assets(sid) }
    private func asset(_ id: String) throws -> J {
        guard let a = assets()[id] else { throw APError("That asset isn't in this session.") }
        return a
    }
    private func saveAsset(_ a: J) { store.putAsset(sid, a) }

    private func sessionNew(_ name: String?) -> J {
        let id = AP.newID("S")
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        let rec: J = ["id": id, "name": name ?? "Session " + f.string(from: Date()), "created": AP.now(), "updated": AP.now(),
                      "setup": ["property": "", "date": AP.today(), "terminal": "", "initials": "", "initials_confirmed": false, "notes": ""] as J,
                      "search": ["shot": "", "drives": settings["last_drives"] ?? [String](), "include_extra": false] as J, "state": J()]
        store.put("sessions", id, rec)
        store.flush()
        return sessionOpen(id)
    }

    private func sessionList() -> [J] {
        return store.ordered("sessions").sorted { AP.str($0["updated"]) > AP.str($1["updated"]) }.map {
            ["id": AP.str($0["id"]), "name": AP.str($0["name"]), "created": AP.str($0["created"]), "updated": AP.str($0["updated"]),
             "assets": store.assets(AP.str($0["id"])).count]
        }
    }

    private func sessionOpen(_ id: String) -> J {
        guard let r = store.get("sessions", id) else { return ["error": "Unknown session."] }
        sync { session = r; searchJob = nil }
        return sessionView() ?? [:]
    }

    static func setupProblems(_ st: J) -> [String] {
        var p: [String] = []
        if AP.strip(AP.str(st["property"])).isEmpty { p.append("Enter the Property/Publication.") }
        if AP.str(st["date"]).range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) == nil { p.append("Choose the Date of Approval.") }
        let t = AP.strip(AP.str(st["terminal"]))
        if t.isEmpty { p.append("Enter the Approval Terminal.") }
        else if !APNames.validInitials(t) { p.append("The Approval Terminal goes into every file name (\u{2026}_XX Appd): use 1-6 letters or digits, no spaces.") }
        return p
    }

    private func sessionView() -> J? {
        guard let s = sync({ session }) else { return nil }
        let order = assets().values.filter { !AP.truthy($0["removed"]) }.sorted { a, b in
            func key(_ x: J) -> [String] {
                return [AP.str(x["type"]) != "psd" ? "1" : "0", AP.str(x["type"]), AP.str(x["source"]) != "local" ? "1" : "0",
                        AP.str(x["name"]).lowercased(), AP.str(x["path"])]
            }
            return key(a).lexicographicallyPrecedes(key(b))
        }
        let txns: [J] = store.ordered("txns").filter { AP.str($0["session_id"]) == AP.str(s["id"]) }.map { t in
            let rec = store.kv("process:" + AP.str(t["id"])) as? J
            return ["id": AP.str(t["id"]), "created": AP.str(t["created"]), "state": AP.str(t["state"]), "initials": AP.str(t["initials"]),
                    "processed": rec != nil, "incomplete": AP.truthy(rec?["incomplete"])]
        }
        let cols: [J] = store.ordered("collections").filter { AP.str($0["session_id"]) == AP.str(s["id"]) }.map {
            ["id": AP.str($0["id"]), "folder": AP.str($0["folder"]), "state": AP.str($0["state"]), "summary": $0["summary"] ?? J()]
        }
        return ["id": AP.str(s["id"]), "name": AP.str(s["name"]), "setup": s["setup"] ?? J(), "search": s["search"] ?? J(), "assets": order,
                "txns": txns, "collections": cols, "setup_ok": APBackend.setupProblems(s["setup"] as? J ?? [:]).isEmpty]
    }

    private func setupSave(_ st: J) throws -> J {
        guard var s = sync({ session }) else { throw APError("Open or start a session first.") }
        var n = s["setup"] as? J ?? [:]
        for k in ["property", "date", "terminal", "notes"] where st[k] != nil { n[k] = AP.str(st[k]) }
        n["property"] = AP.strip(AP.str(n["property"]))
        n["terminal"] = AP.strip(AP.str(n["terminal"])).uppercased()
        n["initials"] = n["terminal"]; n["initials_confirmed"] = true
        s["setup"] = n
        sync { session = s }
        saveSession()
        return ["setup": n, "problems": APBackend.setupProblems(n), "example": APNames.suffix(AP.str(n["terminal"]).isEmpty ? "XX" : AP.str(n["terminal"]))]
    }

    // MARK: drives and settings

    private func listDrives() -> [J] {
        var out: [J] = []
        for n in ((try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? []).sorted() where !n.hasPrefix(".") {
            let p = AP.join("/Volumes", n)
            guard let i = AP.lstat(p) else { continue }
            if i.isLink && AP.realPath(p) == "/" { continue }
            guard AP.isDir(p) else { continue }
            out.append(["name": n, "path": p, "free": NSNumber(value: AP.freeSpace(p) ?? 0), "total": NSNumber(value: AP.totalSpace(p) ?? 0),
                        "mounted": AP.mountPoint(p) == p, "smb": AP.isNetwork(p)])
        }
        return out
    }

    private func drives() -> [J] {
        var d = listDrives()
        let s = sync { session }
        let last = Set(AP.strs((s?["search"] as? J)?["drives"] ?? settings["last_drives"]))
        var saved = settings["last_smb_dirs"] as? J ?? [:]
        for (k, v) in ((s?["search"] as? J)?["smb_dirs"] as? J ?? [:]) { saved[k] = v }
        for i in d.indices {
            d[i]["checked"] = last.contains(AP.str(d[i]["path"]))
            if AP.truthy(d[i]["smb"]) { d[i]["smb_dir"] = AP.str(saved[AP.str(d[i]["path"])]) }
        }
        return d
    }

    static func smbDirProblem(_ share: String, _ chosen: String) -> String? {
        if chosen.isEmpty { return "choose a folder on this network share to search (the top of the share is too slow to search)." }
        let rs = AP.realPath(share), rc = AP.realPath(chosen)
        if rc == rs { return "pick a folder inside the share, not the top of the share." }
        if !rc.hasPrefix(rs + "/") { return "that folder isn't on this share." }
        if !AP.isDir(rc) { return "that folder isn't available." }
        return nil
    }

    private func dirList(_ p: J) throws -> J {
        let path = AP.realPath(AP.str(p["path"]))
        let roots = listDrives().map { AP.realPath(AP.str($0["path"])) }
        guard roots.contains(where: { AP.isInside(path, $0) }) else { throw APError("Only mounted volumes can be browsed here.") }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { throw APError("Can't open that folder.") }
        let folders: [J] = names.sorted { $0.lowercased() < $1.lowercased() }.compactMap { n in
            let fp = AP.join(path, n)
            guard !n.hasPrefix("."), let i = AP.lstat(fp), i.isDir else { return nil }
            return ["name": n, "path": fp]
        }
        return ["path": path, "folders": folders]
    }

    private func writerInfo() -> J { return ["version": "PhotoLab's checked writer"] }

    private func settingsSave(_ new: J) throws -> J {
        var s = settings
        let old = s
        for k in APStore.defaults.keys where new[k] != nil && k != "elvis_verified" && k != "elvis_bool_fields" { s[k] = new[k] }
        var server = AP.strip(AP.str(s["elvis_server"]))
        while server.hasSuffix("/") { server.removeLast() }
        s["elvis_server"] = server
        var roots: [String] = []
        for r in AP.strs(s["elvis_roots"]) {
            let x = "/" + AP.strip(r).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if x != "/" && !roots.contains(x) { roots.append(x) }
        }
        s["elvis_roots"] = roots
        s["local_roots"] = AP.strs(s["local_roots"]).filter { !AP.strip($0).isEmpty }
        for k in ["backup_dir", "staging_dir"] { s[k] = AP.strip(AP.str(s[k])) }
        var f = s["elvis_fields"] as? J ?? [:]
        for (k, v) in f { f[k] = APStore.cleanFieldName(AP.str(v)) }
        s["elvis_fields"] = f
        if AP.str(s["elvis_server"]) != AP.str(old["elvis_server"]) || AP.json(f) != AP.json(old["elvis_fields"] ?? J())
            || AP.json(s["elvis_values"] ?? J()) != AP.json(old["elvis_values"] ?? J()) {
            s["elvis_verified"] = NSNull()
            elvisLock.lock(); elvis = nil; elvisLock.unlock()
        }
        if !store.saveSettings(s) { throw APError("PhotoLab could not save the settings. Nothing was changed.") }
        return ["settings": s]
    }

    // MARK: search

    private func managedSkip() -> [String] {
        // Approved's own folders and the Final Files folders it made are never searched (as the app).
        return [APStore.dir, txn.backupRoot(), txn.stagingRoot()] + store.ordered("collections").map { AP.str($0["folder"]) }.filter { !$0.isEmpty }
    }

    private func searchStart(_ p: J) throws -> J {
        guard var s = sync({ session }) else { throw APError("Open or start a session first.") }
        let probs = APBackend.setupProblems(s["setup"] as? J ?? [:])
        if !probs.isEmpty { throw APError("Complete the Setup first: " + probs.joined(separator: " ")) }
        let shot = AP.strip(AP.str(p["shot"]))
        if shot.count < 3 { throw APError("Enter a shot number (at least 3 characters), for example _ABC1234.") }
        if let j = sync({ searchJob }), !j.done { throw APError("A search is already running.") }
        let st = settings
        let extra = AP.truthy(p["include_extra"])
        let types = AP.strs(st["default_types"]) + (extra ? AP.strs(st["extra_types"]) : [])
        let paths = AP.strs(p["drives"])
        var drives = listDrives().filter { paths.contains(AP.str($0["path"])) }
        let missing = paths.filter { pp in !drives.contains { AP.str($0["path"]) == pp } }
        var smbDirs = J()
        for i in drives.indices where AP.truthy(drives[i]["smb"]) {
            let chosen = AP.str((p["smb_dirs"] as? J)?[AP.str(drives[i]["path"])])
            if let e = APBackend.smbDirProblem(AP.str(drives[i]["path"]), chosen) { throw APError("\(AP.str(drives[i]["name"])): \(e)") }
            drives[i]["scan_root"] = AP.realPath(chosen)
            smbDirs[AP.str(drives[i]["path"])] = chosen
        }
        s["search"] = ["shot": shot, "drives": paths, "include_extra": extra, "smb_dirs": smbDirs] as J
        sync { session = s }
        saveSession()
        var ns = st
        ns["last_drives"] = paths
        var lsd = st["last_smb_dirs"] as? J ?? [:]
        for (k, v) in smbDirs { lsd[k] = v }
        ns["last_smb_dirs"] = lsd
        store.saveSettings(ns)
        let job = APSearchJob(shot: shot, types: types, drives: drives, localRoots: AP.strs(st["local_roots"]), localExcludes: AP.strs(st["local_excludes"]),
                              skipPaths: managedSkip(), elvisRoots: AP.strs(st["elvis_roots"]), archives: st["search_archives"] as? Bool ?? true,
                              services: services, elvis: { [weak self] in self?.elvisClient() })
        job.elvisProblem = { [weak self] in self?.elvisError }
        sync { searchJob = job }
        job.start()
        return ["id": job.id, "types": types, "missing_drives": missing]
    }

    private func searchPoll() -> J {
        guard let j = sync({ searchJob }) else { return ["idle": true] }
        var snap = j.snapshot()
        let cur = assets()
        for a0 in j.allResults() {
            var a = a0
            if var ex = cur[AP.str(a["id"])] {
                for k in ["size", "mtime", "btime", "owner", "path", "hash", "type", "dir"] where !AP.isNull(a[k]) { ex[k] = a[k] }
                ex["last_seen"] = AP.now()
                if j.done { for k in ["group", "link", "name_conflict"] { ex[k] = a[k] ?? NSNull() } }
                saveAsset(ex)
            } else {
                a["found"] = AP.now()
                a["shot"] = j.shot
                saveAsset(a)
            }
        }
        if j.done {
            var all = Array(assets().values.filter { !AP.truthy($0["removed"]) })
            APSearchJob.regroup(&all)
            for a in all { saveAsset(a) }
            snap["links"] = all.count
            sync { searchJob = nil }
        }
        return snap
    }

    // MARK: VERIFIED / WRONG

    private func verify(_ p: J) throws -> J {
        let status = AP.str(p["status"])
        guard ["verified", "wrong", "unprocessed"].contains(status) else { throw APError("Unknown status.") }
        let a = try asset(AP.str(p["asset_id"]))
        var targets = [a]
        if (p["together"] as? Bool ?? true), !AP.isNull(a["group"]), AP.str(a["link"]) == "identical" {
            targets = assets().values.filter { AP.str($0["group"]) == AP.str(a["group"]) && AP.str($0["link"]) == "identical" && !AP.truthy($0["removed"]) }
        }
        var changed: [String] = [], skipped: [J] = [], incomplete: [J] = []
        for t0 in targets {
            var t = t0
            if status == "verified" && AP.truthy(t["already_approved"]) && AP.str(t["loc_state"]) != "approved" {
                guard let missing = completionCheck(t) else {
                    skipped.append(["id": AP.str(t["id"]), "why": "\(AP.str(t["name"])) already has the approval suffix, and its metadata couldn't be checked right now."]); continue
                }
                if missing.isEmpty {
                    skipped.append(["id": AP.str(t["id"]), "why": "\(AP.str(t["name"])) already has the approval suffix and all the approval metadata; nothing to add."]); continue
                }
                t["missing"] = missing
                incomplete.append(["id": AP.str(t["id"]), "name": AP.str(t["name"]), "missing": missing])
            } else if status == "verified" { t["missing"] = NSNull() }
            if AP.str(t["status"]) == status { saveAsset(t); continue }
            store.audit("verification", ["session_id": sid, "asset_id": AP.str(t["id"]), "name": AP.str(t["name"]), "old_status": AP.str(t["status"]), "new_status": status])
            t["status"] = status
            t["staged"] = status == "verified"
            saveAsset(t)
            changed.append(AP.str(t["id"]))
        }
        var note: String? = nil
        var twinNotes: [String] = []
        if status == "verified" {
            for t in targets {
                guard let cur = assets()[AP.str(t["id"])], ["psb", "psd"].contains(AP.str(cur["type"])), !AP.truthy(cur["removed"]) else { continue }
                let info = twinInfo(cur, refresh: true)
                if AP.str(cur["type"]) == "psb" || AP.str(info["state"]) == "found" { twinNotes.append(AP.str(info["text"])) }
            }
        }
        if AP.str(a["loc_state"]) == "approved" { note = "This label changed, but the file was already approved: that is not reversed. Use Roll back on the approval to restore the original." }
        if !incomplete.isEmpty {
            note = "Already named as approved, but missing: " + incomplete.map { "\(AP.str($0["name"])) (\(AP.strs($0["missing"]).joined(separator: ", ")))" }.joined(separator: "; ")
                + ". Approving will add only what is missing; the name is not changed."
        }
        if note == nil && !twinNotes.isEmpty { note = twinNotes.filter { !$0.isEmpty }.joined(separator: " ") }
        return ["changed": changed, "skipped": skipped, "note": AP.orNull(note), "incomplete": incomplete, "needs_sister": [Any]()]
    }

    /// For a file already named as approved: which approval items are still missing ([] = complete, nil = couldn't check).
    private func completionCheck(_ a: J) -> [String]? {
        if AP.str(a["source"]) == "elvis" {
            let f = settings["elvis_fields"] as? J ?? [:]
            guard APElvis.fieldKeys.allSatisfy({ !AP.str(f[$0]).isEmpty }) || APElvis.requiredKeys.allSatisfy({ !AP.str(f[$0]).isEmpty }),
                let c = elvisClient() else { return nil }
            let keys = APElvis.fieldKeys.filter { !AP.str(f[$0]).isEmpty }
            guard let hit = try? c.getAsset(AP.str(a["elvis_id"]), fields: keys.map { AP.str(f[$0]) }.joined(separator: ",")) else { return nil }
            let md = APElvis.meta(hit)
            let want = APElvis.wanted(settings["elvis_values"] as? J ?? [:], "")
            return keys.filter { !APElvis.fieldOK($0, APElvis.val(md[AP.str(f[$0])]), want[$0], looseComment: true) }.map { APElvis.fieldLabels[$0] ?? $0 }
        }
        if AP.str(a["type"]) == "psb" { return [] }
        guard let rec = services.metaRead([AP.str(a["path"])])[AP.str(a["path"])] else { return nil }
        var miss: [String] = []
        if AP.int(rec["rating"]) != 5 { miss.append("5-star rating") }
        if !AP.str(rec["instructions"]).lowercased().contains("approved by") { miss.append("Special Instructions") }
        return miss
    }

    // MARK: twins

    private func findTwin(_ a: J) -> J {
        var r: J
        if AP.str(a["source"]) == "local" {
            r = APNames.localTwin(AP.str(a["path"]))
            if AP.str(r["state"]) == "found", let p = r["twin"] as? String { r["asset"] = APSearchJob.localAsset(p, AP.str(a["source_label"])) ?? NSNull() }
        } else {
            guard let c = elvisClient() else { return ["state": "missing", "message": "Elvis isn't reachable to look for the flat PSD twin (\(elvisError ?? "not signed in"))."] }
            let isPSB = AP.str(a["type"]) == "psb", want = isPSB ? "psd" : "psb", key = APNames.baseStem(AP.str(a["name"]))
            do {
                var found: [Any] = [], shown: [String] = []
                for h in try c.folderAssets(AP.str(a["dir"]), ext: want) {
                    let nm = APElvis.hitName(h)
                    if AP.ext(nm) == want && APNames.baseStem(nm) == key { found.append(h); shown.append(nm) }
                }
                if !isPSB && found.isEmpty { return ["state": "none"] }
                r = APNames.summary(found, shown, [], wantExt: want, owner: AP.str(a["name"]) + " in Elvis")
                if AP.str(r["state"]) == "found", let h = r["twin"] as? J { r["asset"] = APSearchJob.elvisAsset(h) }
            } catch { return ["state": "missing", "message": "Couldn't look for the twin in Elvis: \(error)"] }
        }
        if let tw = r["asset"] as? J, let known = assets()[AP.str(tw["id"])] { r["asset"] = known }
        return r
    }

    @discardableResult
    private func twinInfo(_ a0: J, refresh: Bool) -> J {
        var a = a0
        if !refresh, let t = a["twin"] as? J { return t }
        let r = findTwin(a)
        var info: J = ["state": AP.str(r["state"])]
        let tw = r["asset"] as? J
        let ini = AP.str(((sync { session?["setup"] }) as? J)?["initials"]).isEmpty ? "XX" : AP.str(((sync { session?["setup"] }) as? J)?["initials"])
        let psbText = { (n: String) in "PSB: its flat PSD twin \(n) gets the metadata. Both files get the \u{201C}_\(ini) Appd\u{201D} name; the PSB itself is not changed otherwise." }
        let flatText = { (n: String) in "Flat PSD twin of the PSB \(n): this file gets the metadata, and the PSB is renamed with it." }
        if AP.str(a["type"]) == "psb" {
            if AP.str(r["state"]) == "found", let t = tw { info["name"] = AP.str(t["name"]); info["id"] = AP.str(t["id"]); info["text"] = psbText(AP.str(t["name"])) }
            else {
                let ex = AP.stem(APNames.originalName(AP.str(a["name"]))) + "_Flat.psd"
                info["example"] = ex
                info["text"] = (AP.str(r["message"]).isEmpty ? "No flat PSD twin." : AP.str(r["message"])) + " Make a flat PSD (for example \(ex)) in the same \(AP.str(a["source"]) == "elvis" ? "Elvis folder" : "folder"), then search again. This PSB can't be approved until then."
            }
        } else if AP.str(r["state"]) == "found", let t = tw {
            info["name"] = AP.str(t["name"]); info["id"] = AP.str(t["id"]); info["text"] = flatText(AP.str(t["name"]))
        }
        a["twin"] = info
        saveAsset(a)
        if let t = tw, AP.str(r["state"]) == "found", var other = assets()[AP.str(t["id"])] {
            other["twin"] = ["state": "found", "name": AP.str(a["name"]), "id": AP.str(a["id"]),
                             "text": AP.str(a["type"]) == "psb" ? flatText(AP.str(a["name"])) : psbText(AP.str(a["name"]))] as J
            saveAsset(other)
        }
        return info
    }

    private func removeAsset(_ p: J) throws -> J {
        var a = try asset(AP.str(p["asset_id"]))
        if AP.str(a["loc_state"]) == "approved" { throw APError("This file was already approved in this session, so it stays in the list.") }
        if AP.truthy(a["removed"]) { return ["ok": true, "id": AP.str(a["id"])] }
        store.audit("verification", ["session_id": sid, "asset_id": AP.str(a["id"]), "name": AP.str(a["name"]), "old_status": AP.str(a["status"]), "new_status": "removed"])
        a["removed"] = true; a["prev_status"] = a["status"] ?? NSNull(); a["status"] = "unprocessed"
        saveAsset(a)
        store.event("Removed from results (file untouched)")
        return ["ok": true, "id": AP.str(a["id"])]
    }

    // MARK: staging

    static func isStaged(_ a: J) -> Bool {
        if AP.truthy(a["removed"]) || AP.str(a["status"]) != "verified" || AP.str(a["loc_state"]) == "approved" { return false }
        if a["staged"] != nil { return AP.truthy(a["staged"]) }
        return ["", "not_processed", "prepared"].contains(AP.str(a["loc_state"]))
    }

    private func staging() -> J {
        guard sync({ session }) != nil else { return ["items": [Any](), "unfinished": [Any](), "pdfs": 0, "count": 0] }
        func view(_ a: J) -> J {
            return ["id": AP.str(a["id"]), "name": AP.str(a["name"]), "source": AP.str(a["source"]), "type": AP.str(a["type"]), "path": AP.str(a["path"]),
                    "dir": AP.str(a["dir"]), "twin": a["twin"] ?? NSNull(), "loc_state": AP.str(a["loc_state"]), "note": a["loc_note"] ?? NSNull(),
                    "auto_twin": AP.truthy(a["auto_twin"]), "shot": AP.str(a["shot"])]
        }
        var items: [J] = [], unfinished: [J] = []
        for a in assets().values {
            if APBackend.isStaged(a) { items.append(view(a)) }
            else if !AP.truthy(a["removed"]) && AP.str(a["status"]) == "verified" && ["failed", "attention", "processing"].contains(AP.str(a["loc_state"])) { unfinished.append(view(a)) }
        }
        items.sort { (AP.str($0["type"]) != "psd" ? 1 : 0, AP.str($0["name"]).lowercased()) < (AP.str($1["type"]) != "psd" ? 1 : 0, AP.str($1["name"]).lowercased()) }
        return ["items": items, "unfinished": unfinished, "count": items.count, "pdfs": items.filter { AP.str($0["type"]) == "pdf" }.count,
                "psbs": items.filter { AP.str($0["type"]) == "psb" }.count]
    }

    private func stagedLocal(_ kind: String) -> [J] {
        var out: [J] = []
        let all = assets()
        for a in all.values where APBackend.isStaged(a) && AP.str(a["source"]) == "local" && ((AP.str(a["type"]) == "pdf") == (kind == "pdfs")) {
            out.append(a)
            if let tw = a["twin"] as? J, AP.str(tw["state"]) == "found", let t = all[AP.str(tw["id"])], !out.contains(where: { AP.str($0["id"]) == AP.str(t["id"]) }) { out.append(t) }
        }
        return out
    }

    private func processCheck(_ p: J) -> J {
        let step = AP.str(p["step"]), d = AP.expand(AP.strip(AP.str(p["dir"])))
        var others = Set<String>()
        for (k, v) in p["dirs"] as? J ?? [:] where k != step && !AP.str(v).isEmpty { others.insert(AP.realPath(AP.str(v))) }
        var res: J = ["step": step, "dir": d, "ok": false, "problem": NSNull()]
        if d.isEmpty { res["problem"] = "Choose a folder." }
        else if !AP.isDir(d) { res["problem"] = "That folder isn't there (is the drive connected?)." }
        else if !AP.canWrite(d) { res["problem"] = "Approved can't write to that folder." }
        else if (step == "job" || step == "drive") && others.contains(AP.realPath(d)) { res["problem"] = "That is the same folder as another step. Choose a different folder." }
        else { res["ok"] = true }
        if AP.truthy(res["ok"]) && (step == "final" || step == "pdfs") {
            if step == "final" { res["folder"] = collect.folderOptions(d) }
            var nMove = 0, nCopy = 0, nElvis = 0
            for a in stagedLocal(step) {
                if AP.exists(AP.str(a["path"])) && AP.sameVolume(AP.str(a["path"]), d) { nMove += 1 } else { nCopy += 1 }
            }
            for a in assets().values where APBackend.isStaged(a) && AP.str(a["source"]) == "elvis" && ((AP.str(a["type"]) == "pdf") == (step == "pdfs")) { nElvis += 1 }
            res["n_move"] = nMove; res["n_copy"] = nCopy; res["n_elvis"] = nElvis
        }
        return res
    }

    // MARK: approving

    private func summaryTargets() -> [J] {
        var out: [J] = [], used = Set<String>()
        for a in assets().values {
            guard APBackend.isStaged(a), !used.contains(AP.str(a["id"])) else { continue }
            let typ = AP.str(a["type"])
            let r: J = ["psb", "psd"].contains(typ) ? findTwin(a) : ["state": "none"]
            if typ == "psd" && AP.str(r["state"]) != "found" { out.append(["asset": a]); used.insert(AP.str(a["id"])); continue }
            if !["psb", "psd"].contains(typ) { out.append(["asset": a]); used.insert(AP.str(a["id"])); continue }
            let psb: J, flat: J?
            if typ == "psb" { psb = a; flat = r["asset"] as? J } else { psb = r["asset"] as? J ?? [:]; flat = a }
            used.insert(AP.str(a["id"]))
            guard var fl = flat else {
                let ex = AP.stem(APNames.originalName(AP.str(psb["name"]))) + "_Flat.psd"
                out.append(["asset": psb, "twin_missing": AP.str(r["message"]).isEmpty ? "No flat PSD twin." : AP.str(r["message"]), "example": ex]); continue
            }
            used.insert(AP.str(fl["id"]))
            if AP.str(fl["status"]) == "wrong" || AP.str(psb["status"]) == "wrong" {
                let bad = AP.str(fl["status"]) == "wrong" ? fl : psb
                out.append(["asset": psb, "twin_missing": "\(AP.str(bad["name"])) is marked WRONG, so the pair can't be approved.", "example": AP.str(fl["name"])]); continue
            }
            if assets()[AP.str(fl["id"])] == nil {
                fl["status"] = "verified"; fl["staged"] = true; fl["auto_twin"] = true
                saveAsset(fl)
            }
            if AP.str(psb["source"]) == "local" {
                out.append(["asset": psb, "psb_link": ["psd_path": AP.str(fl["path"]), "psd_asset_id": AP.str(fl["id"]), "psd_hash": fl["hash"] ?? NSNull(), "auto": true] as J, "rename_psb": true])
            } else {
                out.append(["asset": fl])
                out.append(["asset": psb, "after": AP.str(fl["id"])])
            }
        }
        return out
    }

    private func nameClashes(_ tid: String) -> [J] {
        let its = txn.items(tid).filter { AP.str($0["status"]) == "prepared" && !AP.str($0["approved_name"]).isEmpty }
        let localNames = Set(its.filter { AP.str($0["role"]) != "elvis" }.map { AP.str($0["approved_name"]).lowercased() })
        var groups: [String: [String: [String]]] = [:]
        for i in its {
            if AP.str(i["role"]) == "elvis" && localNames.contains(AP.str(i["approved_name"]).lowercased()) { continue }
            let ident = ["local", "psd_sister"].contains(AP.str(i["role"])) && !AP.str(i["original_hash"]).isEmpty ? AP.str(i["original_hash"])
                : AP.str(i["role"]) == "elvis" ? "E:" + AP.str(i["elvis_id"]) : "P:" + AP.str(i["original_path"])
            let key = (AP.str(i["file_type"]) == "pdf" ? "pdf" : "final") + "|" + AP.str(i["approved_name"]).lowercased()
            groups[key, default: [:]][ident, default: []].append(AP.str(i["original_path"]))
        }
        return groups.filter { $0.value.count > 1 }.map { k, v in
            ["name": String(k.split(separator: "|", maxSplits: 1).last ?? ""), "where": String(k.split(separator: "|").first ?? ""), "paths": v.values.flatMap { $0 }]
        }
    }

    /// Each session asset shows its item's state.
    private func syncTxn(_ tid: String) {
        for it in txn.items(tid) {
            guard var a = assets()[AP.str(it["asset_id"])] else { continue }
            let st = AP.str(it["status"])
            if ["approved", "failed", "attention", "processing", "rolled_back"].contains(st) { a["staged"] = false }
            a["loc_state"] = ["approved": "approved", "failed": "failed", "attention": "attention", "blocked": "attention", "rolled_back": "rolled_back",
                              "prepared": "prepared", "processing": "processing"][st] ?? "not_processed"
            a["loc_note"] = it["error"] ?? NSNull()
            a["last_item"] = AP.str(it["id"]); a["last_txn"] = tid
            if st == "approved" { a["missing"] = NSNull() }
            let sisterCard = AP.str(it["role"]) == "psd_sister" && AP.str(a["type"]) == "psd"
            if st == "approved" && (AP.str(it["role"]) != "psd_sister" || sisterCard) {
                a["name"] = it["approved_name"] ?? a["name"] ?? ""; a["path"] = it["approved_path"] ?? a["path"] ?? ""
                if AP.str(a["source"]) == "local" { a["dir"] = AP.dir(AP.str(it["approved_path"])) }
                a["already_approved"] = true
            }
            if st == "rolled_back" { a["already_approved"] = false }
            saveAsset(a)
        }
    }

    private func approvePrepare() throws -> J {
        guard let s = sync({ session }) else { throw APError("Open or start a session first.") }
        let probs = APBackend.setupProblems(s["setup"] as? J ?? [:])
        if !probs.isEmpty { throw APError("Setup isn't complete: " + probs.joined(separator: " ")) }
        let targets = summaryTargets()
        if targets.isEmpty { throw APError("Nothing is staged yet: mark the approved files VERIFIED first.") }
        let setup = s["setup"] as? J ?? [:], id = AP.str(s["id"])
        return try start("prepare") { [unowned self] job in
            var res = self.txn.prepare(session: id, setup: setup, targets: targets, job: job)
            let tid = AP.str((res["txn"] as? J)?["id"])
            self.syncTxn(tid)
            res["clashes"] = self.nameClashes(tid)
            return res
        }
    }

    private func processRun(_ p: J) throws -> J {
        let tid = AP.str(p["txn_id"]), key = "process:" + tid
        var rec = store.kv(key) as? J ?? [:]
        var dirs = rec["dirs"] as? J ?? [:]
        for (k, v) in p["dirs"] as? J ?? [:] { dirs[k] = AP.strip(AP.str(v)) }
        let mode = AP.str(p["final_mode"]).isEmpty ? (AP.str(rec["mode"]).isEmpty ? "new" : AP.str(rec["mode"])) : AP.str(p["final_mode"])
        let dele = p["delete_originals"] as? J ?? rec["delete"] as? J ?? [:]
        guard ["new", "merge"].contains(mode) else { throw APError("Unknown mode.") }
        let hasPDF = txn.items(tid).contains { AP.str($0["file_type"]) == "pdf" }
        var steps = ["final"]
        if hasPDF { steps.append("pdfs") }
        steps += ["job", "drive"].filter { !AP.str(dirs[$0]).isEmpty }
        let labels = ["final": "PSD/PSB folder", "pdfs": "PDF folder", "job": "Job folder", "drive": "Transfer drive"]
        for st in steps {
            let chk = processCheck(["step": st, "dir": AP.str(dirs[st]), "dirs": dirs])
            if !AP.truthy(chk["ok"]) && !(st == "final" && !AP.str(rec["collection_id"]).isEmpty) { throw APError("\(labels[st]!): \(AP.str(chk["problem"]))") }
        }
        rec["dirs"] = dirs; rec["mode"] = mode; rec["delete"] = dele
        store.setKV(key, rec)
        var s = settings
        s["final_dir"] = AP.str(dirs["final"]).isEmpty ? (s["final_dir"] ?? "") : dirs["final"]!
        s["final_default"] = "dir"
        var cd = s["copy_dirs"] as? J ?? [:]
        cd["job"] = AP.str(dirs["job"]); cd["drives"] = AP.str(dirs["drive"])
        if !AP.str(dirs["pdfs"]).isEmpty { cd["pdfs"] = AP.str(dirs["pdfs"]) }
        s["copy_dirs"] = cd
        store.saveSettings(s)
        let sid = self.sid
        return try start("process") { [unowned self] job in
            var out: J = ["txn_id": tid, "dirs": dirs]
            job.diag("Step 1 of 3: rename and write the metadata")
            let appr = try self.txn.commit(tid, job: job)
            out["approval"] = appr
            self.syncTxn(tid)
            if !((appr["items"] as? [J]) ?? []).contains(where: { AP.str($0["status"]) == "approved" }) {
                out["collect"] = NSNull(); out["copy"] = NSNull()
                rec["incomplete"] = true; self.store.setKV(key, rec)
                return out
            }
            job.diag("Step 2 of 3: Final Files\(hasPDF ? " and the PDF folder" : "")")
            let plan = self.collect.plan(sid, parent: AP.str(dirs["final"]), txnIDs: [tid], pdfDir: AP.str(dirs["pdfs"]).isEmpty ? nil : AP.str(dirs["pdfs"]), includePSB: true)
            let rows = (plan["rows"] as? [J] ?? []).filter { AP.truthy($0["include"]) }
            let col = try self.collect.run(sid, parent: AP.str(dirs["final"]), mode: mode, rows: rows, job: job,
                                           collectionID: AP.str(rec["collection_id"]).isEmpty ? nil : AP.str(rec["collection_id"]), deleteOriginals: dele)
            rec["collection_id"] = AP.str(col["collection_id"]); self.store.setKV(key, rec)
            for r in col["results"] as? [J] ?? [] where ["done", "present"].contains(AP.str(r["state"])) && (AP.str(r["action"]) == "move" || AP.truthy(r["original_removed"])) {
                for a0 in self.assets().values where AP.str(a0["last_item"]) == AP.str(r["item"]) && AP.str(a0["source"]) == "local" {
                    var a = a0; a["path"] = AP.str(r["dest"]); a["dir"] = AP.dir(AP.str(r["dest"])); self.saveAsset(a)
                }
            }
            out["collect"] = col
            let targets: J = ["job": AP.str(dirs["job"]), "drive": AP.str(dirs["drive"])]
            var copyRes: J? = nil
            if !AP.str(dirs["job"]).isEmpty || !AP.str(dirs["drive"]).isEmpty {
                job.diag("Step 3 of 3: copies to the job folder and the transfer drive")
                let srcs = (col["results"] as? [J] ?? []).filter { ["done", "present"].contains(AP.str($0["state"])) && AP.isFile(AP.str($0["dest"])) }.map { AP.str($0["dest"]) }
                copyRes = self.collect.copyFiles(sid, sources: srcs, sub: AP.base(AP.str(col["folder"])), targets: targets, job: job)
            }
            out["copy"] = copyRes ?? NSNull()
            let badApproval = ((appr["items"] as? [J]) ?? []).contains { ["failed", "attention", "processing"].contains(AP.str($0["status"])) }
            let badCollect = (col["results"] as? [J] ?? []).contains { ["failed", "unavailable"].contains(AP.str($0["state"])) }
            let badCopy = (copyRes?["results"] as? [J] ?? []).contains { (AP.int($0["failed"]) ?? 0) > 0 }
            rec["incomplete"] = badApproval || badCollect || badCopy
            self.store.setKV(key, rec)
            job.msg("Done", 1)
            return out
        }
    }

    // MARK: preview, open, reveal

    private func preview(_ id: String) -> J {
        guard let a = try? asset(id) else { return ["data_url": NSNull()] }
        var data: Data? = nil
        if AP.str(a["source"]) == "elvis" {
            if let c = elvisClient(), let hit = try? c.getAsset(AP.str(a["elvis_id"])), let t = try? c.thumbnail(hit) { data = t.0 }
        } else if AP.isFile(AP.str(a["path"])) {
            data = services.picture(AP.str(a["path"]), maxPixels: 600)
        }
        guard let d = data, !d.isEmpty else { return ["data_url": NSNull()] }
        return ["data_url": "data:image/jpeg;base64," + d.base64EncodedString()]
    }

    private func openAsset(_ id: String) throws -> J {
        let a = try asset(id)
        let typ = AP.str(a["type"])
        if AP.str(a["source"]) == "local" {
            guard AP.isFile(AP.str(a["path"])) else { throw APError("The file isn't available (drive disconnected?).") }
            try services.openFile(AP.str(a["path"]), photoshop: typ == "psd" || typ == "psb", preview: typ == "jpg")
            return ["opened": AP.str(a["path"])]
        }
        return try start("open") { [unowned self] job in
            guard let c = self.elvisClient() else { throw APError("Elvis isn't reachable: \(self.elvisError ?? "")") }
            let hit = try c.getAsset(AP.str(a["elvis_id"]))
            let n = APElvis.normalize(hit)
            let folder = AP.join(AP.join(self.txn.stagingRoot(), "Opened from Elvis"), AP.str(a["elvis_id"]).replacingOccurrences(of: "/", with: "_"))
            let want = AP.join(folder, AP.str(n["name"]))
            var dest = want
            if !(AP.isFile(want) && AP.lstat(want)?.size == AP.i64(n["size"]) && AP.sha256(want) == AP.str(self.store.kv("opened:" + want))) {
                job.msg("Downloading \(AP.str(n["name"]))")
                try self.services.makeFolders([folder])
                dest = try c.download(hit, folder: folder, name: AP.str(n["name"]),
                                      progress: { d, t in job.msg("Downloading \(AP.str(n["name"]))", t > 0 ? Double(d) / Double(t) : 0) }, cancelled: { job.cancelled })
                self.store.setKV("opened:" + dest, AP.orNull(AP.sha256(dest)))
            }
            try self.services.openFile(dest, photoshop: typ == "psd" || typ == "psb", preview: typ == "jpg")
            return ["opened": dest]
        }
    }

    private func revealAsset(_ id: String) throws -> J {
        let a = try asset(id)
        if AP.str(a["source"]) == "local" {
            guard AP.exists(AP.str(a["path"])) else { throw APError("The file isn't available (drive disconnected?).") }
            services.reveal(AP.str(a["path"]), open: false)
            return ["revealed": AP.str(a["path"])]
        }
        let copied = services.copyText(AP.str(a["path"]))
        return ["elvis_path": AP.str(a["path"]), "folder": AP.str(a["dir"]), "copied": copied]
    }

    // MARK: audit trail

    private func audit(_ p: J) -> J {
        let kind = AP.str(p["kind"]).isEmpty ? "transactions" : AP.str(p["kind"])
        let lim = AP.int(p["limit"]) ?? 500
        switch kind {
        case "transactions":
            let rows: [J] = store.ordered("txns").reversed().prefix(lim).map { t in
                var r = J()
                for k in ["id", "session_id", "created", "property", "terminal", "approval_date", "initials", "state"] { r[k] = t[k] ?? NSNull() }
                r["items"] = txn.items(AP.str(t["id"])).map { i -> J in
                    var v = txn.view(i)
                    v["original_hash"] = i["original_hash"] ?? NSNull(); v["approved_hash"] = i["approved_hash"] ?? NSNull()
                    v["backup_hash"] = i["backup_hash"] ?? NSNull(); v["original_path"] = i["original_path"] ?? NSNull()
                    v["psb"] = (i["data"] as? J)?["psb"] ?? NSNull()
                    return v
                }
                return r
            }
            return ["rows": rows]
        case "journal":
            let t = AP.str(p["txn_id"])
            return ["rows": store.auditRows("journal", limit: lim, filter: t.isEmpty ? nil : { AP.str($0["txn_id"]) == t })]
        case "events": return ["rows": store.auditRows("event", limit: lim)]
        case "verifications": return ["rows": store.auditRows("verification", limit: lim)]
        case "rollbacks": return ["rows": store.auditRows("rollback", limit: lim)]
        case "collections":
            let items = store.auditRows("collection_item", limit: 20000)
            let rows: [J] = store.ordered("collections").reversed().prefix(lim).map { c in
                var r = c
                r["items"] = Array(items.filter { AP.str($0["collection_id"]) == AP.str(c["id"]) }.reversed())
                return r
            }
            return ["rows": rows]
        default: return ["rows": [Any]()]
        }
    }

    // MARK: Elvis settings tools

    private func elvisDiscover(_ p: J) throws -> J {
        guard let c = elvisClient(reenter: AP.truthy(p["reenter"])) else { throw APError(elvisError ?? "Elvis isn't reachable.") }
        let q = AP.strip(AP.str(p["query"]))
        if q.isEmpty { throw APError("Enter part of an asset's file name.") }
        var hits = try c.findByName(q).0
        if hits.isEmpty {
            let d = try c.search("filename:*\(APElvis.esc(q))*", num: 5, fields: "all")
            hits = d["hits"] as? [J] ?? []
        }
        guard var h = hits.first else { throw APError("No asset found for \u{201C}\(q)\u{201D}.") }
        if APElvis.meta(h)["assetPath"] == nil || APElvis.meta(h).count < 12 {
            if let x = (try c.search("id:" + APElvis.esc(AP.str(h["id"])), num: 1, fields: "all")["hits"] as? [J])?.first { h = x }
        }
        let md = APElvis.meta(h)
        var interesting = J()
        for (k, v) in md where k.range(of: "status|approv|comment|state|final|rating|star|archive|reserv", options: [.regularExpression, .caseInsensitive]) != nil {
            interesting[k] = AP.str(APElvis.val(v))
        }
        func pick(_ pats: [String], avoid: String? = nil) -> String {
            for pat in pats {
                for k in interesting.keys.sorted() where k.range(of: pat, options: [.regularExpression, .caseInsensitive]) != nil {
                    if let a = avoid, k.range(of: a, options: [.regularExpression, .caseInsensitive]) != nil { continue }
                    return k
                }
            }
            return ""
        }
        let guess: J = ["approval_comment": pick(["approv.*comment", "comment"]), "approval_state": pick(["approv.*(state|status)", "approval"]),
                        "status": pick(["^(cf_)?status$", "status"], avoid: "approv"),
                        "rating": md["rating"] != nil ? "rating" : pick(["^rating$", "rating", "star"]),
                        "archive_reserved": pick(["archive.*reserv", "reserv", "archive"])]
        let conf = settings["elvis_fields"] as? J ?? [:]
        var unconfirmed: [J] = [], emptyHere: [J] = []
        var lower: [String: String] = [:]
        for k in md.keys { lower[k.lowercased()] = k }
        for k in APElvis.fieldKeys {
            let nm = AP.str(conf[k])
            if nm.isEmpty || md[nm] != nil { continue }
            var row: J = ["key": k, "label": APElvis.fieldLabels[k] ?? k, "name": nm]
            if let sample = try c.fieldSample(nm) { row["example"] = sample; emptyHere.append(row); continue }
            var alt = lower[nm.lowercased()]
            if alt == nil { alt = try c.fieldCaseMatch(nm) }
            if let a = alt, a != nm { row["suggest"] = a }
            unconfirmed.append(row)
        }
        return ["asset": APElvis.sval(md["assetPath"]), "server_version": AP.orNull(c.serverVersion), "fields": interesting, "guess": guess,
                "all_field_count": md.count, "all_fields": md.keys.sorted(), "unconfirmed": unconfirmed, "empty_here": emptyHere]
    }

    /// alpha.167 (user): no Elvis login is kept by Approved - PhotoLab logs in (and keeps the login in memory only).
    private func loginSave(_ p: J) throws -> J {
        elvisLock.lock(); elvis = nil; elvisLock.unlock()
        guard let c = elvisClient() else { return ["saved": false, "tested": true, "ok": false, "message": elvisError ?? "PhotoLab is not logged in to Elvis."] }
        return ["saved": false, "tested": true, "ok": true, "message": "Approved uses PhotoLab's Elvis login\(c.username.map { " (" + $0 + ")" } ?? ""). Nothing is kept here."]
    }

    private func elvisTest(_ p: J) throws -> J {
        let s = settings
        let f = s["elvis_fields"] as? J ?? [:]
        let missing = APElvis.requiredKeys.filter { AP.str(f[$0]).isEmpty }.map { APElvis.fieldLabels[$0] ?? $0 }
        if !missing.isEmpty { throw APError("Fill in the Elvis field names first: \(missing.joined(separator: ", ")). (Archive Reserved may be left empty if it isn't used.)") }
        let active = APElvis.fieldKeys.filter { !AP.str(f[$0]).isEmpty }
        let flist = active.map { AP.str(f[$0]) }.joined(separator: ",")
        return try start("elvis_test") { [unowned self] job in
            var steps: [[String]] = []
            guard let c = self.elvisClient(reenter: true) else { throw APError(self.elvisError ?? "Elvis isn't reachable.") }
            steps.append(["Signed in", "Elvis \(c.serverVersion ?? "?")"])
            c.allowedFields = Set(active.map { AP.str(f[$0]) })
            let q = AP.strip(AP.str(p["query"]))
            if q.isEmpty { throw APError("Type the file name of the scratch asset first.") }
            let (hits, near, err) = try c.findByName(q)
            func whereOf(_ h: J) -> String { let m = APElvis.meta(h); let a = APElvis.sval(m["assetPath"]); return a.isEmpty ? APElvis.hitName(h) : a }
            if hits.count > 1 { throw APError("\(hits.count) assets are named \u{201C}\(q)\u{201D}. Type the full Elvis path of the one to use, for example \(whereOf(hits[0])). Found: \(hits.prefix(6).map(whereOf).joined(separator: "; "))") }
            guard let first = hits.first else {
                var msg = "Elvis returned no asset named \u{201C}\(q)\u{201D}."
                if !near.isEmpty { msg += " Similar names: " + near.prefix(5).map(whereOf).joined(separator: "; ") + ". Type one of them exactly, or its full path." }
                else { msg += " Nothing similar was found either. Check that this login can see the asset, or type its full Elvis path (starting with /)." }
                if let e = err { msg += " (Elvis said: \(e))" }
                throw APError(msg)
            }
            let aid = AP.str(first["id"])
            steps.append(["Scratch asset found", whereOf(first)])
            let hit = try c.getAsset(aid, fields: flist)
            let name = APElvis.hitName(hit)
            if APNames.hasApprovalSuffix(name) { throw APError("Use a scratch asset that doesn't already end in an approval suffix.") }
            func read() throws -> J {
                let m = APElvis.meta(try c.getAsset(aid, fields: flist))
                var o = J(); for k in active { o[k] = AP.orNull(APElvis.val(m[AP.str(f[k])])) }; return o
            }
            let orig = try read()
            steps.append(["Scratch asset", "\(name) (original values \(AP.json(orig)))"])
            // alpha.167 (user): PhotoLab's one question for the whole test (the test values, the test suffix, and back)
            let wantTest = APElvis.wanted(s["elvis_values"] as? J ?? [:], "Approved by Test Terminal for Test on 01/01/2000.\nSecond line.")
            var testSet = J(), testBools = J()
            for k in active {
                testSet[AP.str(f[k])] = APElvis.coerce(k, wantTest[k] ?? "", [])
                if k == "archive_reserved" { testBools[AP.str(f[k])] = APElvis.coerce(k, wantTest[k] ?? "", [k]) }
            }
            let zz = try APNames.approvedName(name, "ZZ")
            var pfItems: [(id: String, set: J, name: String?)] = [(id: aid, set: testSet, name: zz)]
            if !testBools.isEmpty { pfItems.append((id: aid, set: testBools, name: nil)) }
            let pf = try c.preflight("Test Elvis on the scratch asset \(name) (and put everything back)", pfItems)
            if !pf.allowed.contains(aid) { throw APError("Not tested: " + (pf.refused.first ?? "you chose not to, in PhotoLab's confirmation.")) }
            steps.append(["Confirmed in PhotoLab", "test values and the test suffix on \(name), then back"])
            if !active.contains("archive_reserved") { steps.append(["Archive Reserved", "not used (no field name in Settings)"]) }
            let wantAll = APElvis.wanted(s["elvis_values"] as? J ?? [:], "Approved by Test Terminal for Test on 01/01/2000.\nSecond line.")
            var problems: [String] = [], boolFields: [String] = [], changed = Set<String>()
            for k in active {
                job.msg("Writing \(APElvis.fieldLabels[k] ?? k)")
                let label = "\(APElvis.fieldLabels[k] ?? k) (\(AP.str(f[k])))"
                let tries: [[String]] = k == "archive_reserved" ? [[], [k]] : [[]]
                var lastErr: Error? = nil, nowV: Any? = nil, took = false
                for bools in tries {
                    do { try c.updateMetadata(aid, [AP.str(f[k]): APElvis.coerce(k, wantAll[k] ?? "", bools)]); lastErr = nil } catch { lastErr = error }
                    nowV = (try? read())?[k]
                    if !APElvis.sameValue(nowV, orig[k]) { changed.insert(k) }
                    if lastErr == nil && APElvis.sameValue(nowV, wantAll[k]) {
                        took = true
                        if !bools.isEmpty { boolFields.append(k); steps.append([APElvis.fieldLabels[k] ?? k, "this server needs a real true/false value; Approved will send that"]) }
                        break
                    }
                    if let e = lastErr, APElvis.isPermissionError(e) { break }
                }
                if took { continue }
                if let e = lastErr, APElvis.isPermissionError(e) {
                    problems.append("Elvis refused to edit \(label) (Elvis said: \(e)). Elvis gives this answer when the field name isn't exactly right (names are case-sensitive) as well as when this login may not edit the field. Set a value for it on any asset in Elvis, type that asset's name in Settings and press Find the fields; the exact name is shown with its value.")
                } else if let e = lastErr {
                    problems.append("Elvis refused to write \(label): \(e)")
                } else {
                    problems.append("\(APElvis.fieldLabels[k] ?? k) is \u{201C}\(AP.str(APElvis.val(nowV)))\u{201D} after writing \u{201C}\(AP.str(wantAll[k]))\u{201D} (is \u{201C}\(AP.str(f[k]))\u{201D} the right field?)")
                }
            }
            steps.append(["Fields written and read back", problems.isEmpty ? "ok" : problems.joined(separator: "; ")])
            var left: [String] = []
            for k in APElvis.fieldKeys where changed.contains(k) {
                let back: Any = AP.isNull(orig[k]) ? "" : orig[k]!
                do { try c.updateMetadata(aid, [AP.str(f[k]): APElvis.coerce(k, back, boolFields)]) } catch {
                    left.append("\(APElvis.fieldLabels[k] ?? k) (\(AP.str(f[k]))): set it back to \u{201C}\(AP.str(back))\u{201D} (\(error))"); continue
                }
                let nv = (try? read())?[k]
                if !APElvis.sameValue(nv, back) { left.append("\(APElvis.fieldLabels[k] ?? k) (\(AP.str(f[k]))): is \u{201C}\(AP.str(APElvis.val(nv)))\u{201D}, set it back to \u{201C}\(AP.str(back))\u{201D}") }
            }
            if !left.isEmpty {
                problems.append("These test values could NOT be put back on the scratch asset; fix them by hand: " + left.joined(separator: "; "))
                steps.append(["Original values restored", "NOT restored: " + left.joined(separator: "; ")])
            } else { steps.append(["Original values restored", changed.isEmpty ? "ok (nothing had changed)" : "ok"]) }
            job.msg("Renaming with a test suffix and back")
            do {
                let tmp = try APNames.approvedName(name, "ZZ")
                try c.renameAsset(aid, tmp)
                try c.renameAsset(aid, name)
                steps.append(["Renamed with a test suffix and back", "ok"])
            } catch {
                problems.append("Rename test failed: \(error)")
                if let now = try? c.getAsset(aid), APElvis.hitName(now) != name { problems.append("The scratch asset is now called \(APElvis.hitName(now)); rename it back by hand.") }
            }
            do {
                let n = try c.originalStart(hit)
                steps.append(["Original downloadable", "\(n) bytes received"])
                let t = try c.thumbnail(hit)
                steps.append(["Thumbnail", "\(t.0.count) bytes"])
            } catch { problems.append("Download/thumbnail check failed: \(error)") }
            let ok = problems.isEmpty
            if ok {
                var ns = self.settings
                ns["elvis_bool_fields"] = boolFields
                ns["elvis_verified"] = ["at": AP.now(), "server_version": c.serverVersion ?? "", "fields": f, "asset": name] as J
                self.store.saveSettings(ns)
            }
            self.store.event("Elvis self-test \(ok ? "passed" : "FAILED")", level: ok ? "info" : "error")
            return ["ok": ok, "problems": problems, "steps": steps] as J
        }
    }

    // MARK: dispatch

    func handle(_ method: String, _ p: J) throws -> Any {
        switch method {
        case "init":
            return ["version": PluginKit.shared.version, "settings": settings, "exiftool": writerInfo(), "sessions": sessionList(),
                    "interrupted": txn.interrupted(), "session": sessionView() ?? NSNull()] as J
        case "settings_get": return ["settings": settings, "defaults": APStore.defaults, "exiftool": writerInfo()] as J
        case "settings_save": return try settingsSave(p["settings"] as? J ?? [:])
        case "session_new": return sessionNew(p["name"] as? String)
        case "session_list": return ["sessions": sessionList()] as J
        case "session_open": return sessionOpen(AP.str(p["id"]))
        case "session_get": return sessionView() ?? NSNull()
        case "session_rename":
            guard var s = sync({ session }) else { throw APError("Open or start a session first.") }
            let n = AP.strip(AP.str(p["name"]))
            if !n.isEmpty { s["name"] = n }
            sync { session = s }
            saveSession()
            return sessionView() ?? NSNull()
        case "setup_save": return try setupSave(p["setup"] as? J ?? [:])
        case "drives": return ["drives": drives()] as J
        case "dir_list": return try dirList(p)
        case "search_start": return try searchStart(p)
        case "search_poll": return searchPoll()
        case "search_cancel": sync { searchJob }?.cancel = true; return ["ok": true] as J
        case "verify": return try verify(p)
        case "remove_asset": return try removeAsset(p)
        case "staging": return staging()
        case "process_check": return processCheck(p)
        case "process_run": return try processRun(p)
        case "approve_prepare": return try approvePrepare()
        case "approve_commit":
            let tid = AP.str(p["txn_id"]), only = (p["only"] as? [Any]).map { Set($0.map { AP.str($0) }) }
            return try start("approve") { [unowned self] job in
                let r = try self.txn.commit(tid, job: job, only: only)
                self.syncTxn(tid)
                return r
            }
        case "txn_get": return txn.summary(AP.str(p["txn_id"]))
        case "interrupted": return ["items": txn.interrupted()] as J
        case "resume":
            let iid = AP.str(p["item_id"])
            return try start("resume") { [unowned self] job in
                let r = try self.txn.resume(iid, job: job)
                self.syncTxn(AP.str((r["txn"] as? J)?["id"]))
                return r
            }
        case "backups_summary":
            let d = p["older_than_days"] == nil ? AP.dbl(settings["purge_days"]) : AP.dbl(p["older_than_days"])
            return collect.purgeSummary(d)
        case "backups_purge":
            guard AP.truthy(p["confirm"]) else { throw APError("Confirm the purge first.") }
            let days = AP.dbl(p["older_than_days"])
            let ids = (p["session_ids"] as? [Any]).map { $0.map { AP.str($0) } }
            if let d = days { var s = settings; s["purge_days"] = Int(d); store.saveSettings(s) }
            return try start("purge") { [unowned self] job in try self.collect.purge(job: job, days: ids == nil ? days : nil, sessionIDs: ids) }
        case "rollback_plan": return ["plans": txn.rollbackPlan(AP.str(p["txn_id"]))] as J
        case "rollback":
            let tid = AP.str(p["txn_id"]), choices = p["choices"] as? J
            return try start("rollback") { [unowned self] job in
                let r = self.txn.rollback(tid, choices: choices, job: job)
                self.syncTxn(tid)
                return r
            }
        case "reveal_folder":
            let path = AP.str(p["path"])
            guard AP.isDir(path) else { throw APError("That folder isn't there.") }
            services.reveal(path, open: true)
            return ["ok": true] as J
        case "audit": return audit(p)
        case "preview": return preview(AP.str(p["asset_id"]))
        case "open_asset": return try openAsset(AP.str(p["asset_id"]))
        case "reveal_asset": return try revealAsset(AP.str(p["asset_id"]))
        case "elvis_discover": return try elvisDiscover(p)
        case "login_status":
            return services.loginStatus("Elvis")
        case "login_save": return try loginSave(p)
        case "elvis_test": return try elvisTest(p)
        case "job_poll": return try jobPoll(p)
        case "job_cancel": sync { runs[AP.str(p["job"])] }?.job.cancel(); return ["ok": true] as J
        default: throw APError("unknown command \(method)")
        }
    }
}
