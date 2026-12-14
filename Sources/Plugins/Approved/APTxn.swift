// APTxn.swift - Approved plugin: the approval engine (the app's txn.py), on PhotoLab.
//
// Prepare (nothing changes): every file is checked (a real file, not a link; readable; the new name free; space),
// fingerprinted (SHA-256), its metadata read (PhotoLab's reader) and BACKED UP: PhotoLab's checked copy into the
// backup folder, then the copy's SHA-256 compared with the original's.
// Commit: the file is checked again against its fingerprint; PhotoLab's metadata writer adds the 5-star rating and
// Special Instructions (its own way: a copy beside the file, every value read back, the picture data proven
// unchanged - PSD and PDF always - then swapped in; Finder tags and dates kept). Approved then checks the result
// itself, independently: the rating and text read back, every OTHER field unchanged, and the picture data compared
// with the backup's (JPEG and PSD: everything but the metadata blocks; PDF: the original is an unchanged prefix).
// Only then does PhotoLab rename it (never over another file). A PSB gets the new name only.
// Every step is written to the audit trail before and after it happens; state.json is saved before anything changes,
// so an interruption is found at the next start and resumed safely.

import Foundation

final class APTxn {
    static let statusLabels = ["prepared": "Prepared", "processing": "Processing", "approved": "Successfully approved", "failed": "Failed",
                               "attention": "Requires attention", "blocked": "Requires attention", "rolled_back": "Rolled back",
                               "not_processed": "Not processed"]
    static let stepText = ["metadata": "metadata write", "rename": "rename", "backup": "backup", "capture": "current values read",
                           "elvis": "Elvis", "rollback": "roll back"]
    var noAutoRetry = false
    var retryDelay = 2.0

    let store: APStore
    let services: APServices
    let elvisFn: () -> APElvis?
    private var job: APJob?

    init(store: APStore, services: APServices, elvis: @escaping () -> APElvis?) {
        self.store = store; self.services = services; self.elvisFn = elvis
    }

    var settings: J { return store.sync { store.settings } }

    func backupRoot() -> String {
        let s = AP.str(settings["backup_dir"])
        return s.isEmpty ? AP.join(APStore.dir, "Backups") : AP.expand(s)
    }
    func stagingRoot() -> String {
        let s = AP.str(settings["staging_dir"])
        return s.isEmpty ? AP.join(APStore.dir, "Elvis downloads") : AP.expand(s)
    }

    private func diag(_ t: String) { job?.diag(t) }

    // MARK: records

    func item(_ id: String) -> J? { return store.get("items", id) }
    func items(_ txnID: String) -> [J] { return store.ordered("items").filter { AP.str($0["txn_id"]) == txnID } }
    func txn(_ id: String) -> J? { return store.get("txns", id) }
    func save(_ it: J) { var x = it; x["updated"] = AP.now(); store.put("items", AP.str(x["id"]), x) }
    func saveTxn(_ id: String, _ f: (inout J) -> Void) {
        guard var t = txn(id) else { return }
        f(&t)
        t["updated"] = AP.now()
        store.put("txns", id, t)
    }
    private func dataOf(_ it: J) -> J { return it["data"] as? J ?? [:] }
    private func setData(_ it: inout J, _ k: String, _ v: Any?) { var d = dataOf(it); d[k] = v ?? NSNull(); it["data"] = d }
    private func steps(_ it: J) -> J { return it["steps"] as? J ?? [:] }

    func journal(_ it: J, _ step: String, _ state: String, _ detail: Any? = nil) {
        store.audit("journal", ["txn_id": AP.str(it["txn_id"]), "item_id": AP.str(it["id"]), "step": step, "state": state,
                                "detail": detail.map { AP.json($0) } ?? ""])
    }

    func setStatus(_ it: inout J, _ status: String, _ error: String? = nil) {
        it["status"] = status
        it["error"] = AP.orNull(error)
        if status != "processing" {
            diag("  \(AP.str(it["original_name"])): \(APTxn.statusLabels[status] ?? status)\(error.map { " - " + $0 } ?? "")")
        }
        save(it)
        journal(it, "status", status, ["error": AP.orNull(error)] as J)
        store.flush()
    }

    func step(_ it: inout J, _ name: String, _ state: String, _ detail: J? = nil) {
        var extra = ""
        if let d = detail {
            if let p = d["problems"] as? [Any], !p.isEmpty { extra = " (" + p.map { AP.str($0) }.joined(separator: "; ") + ")" }
            else if !AP.str(d["error"]).isEmpty { extra = " (" + AP.str(d["error"]) + ")" }
            else if !AP.str(d["to"]).isEmpty { extra = " -> " + AP.base(AP.str(d["to"])) }
            else if AP.truthy(d["already"]) || AP.truthy(d["reverified"]) { extra = " (already on the file\(AP.truthy(d["reverified"]) ? ", checked again" : ""))" }
        }
        diag("  \(AP.str(it["original_name"])): \(APTxn.stepText[name] ?? name) \(state)\(extra)")
        var s = steps(it); s[name] = state; it["steps"] = s
        journal(it, name, state, detail)
        save(it)
        if state == "begin" { store.flush() }
    }

    private func block(_ it: inout J, _ reason: String) {
        var d = dataOf(it)
        var r = AP.strs(d["reasons"]); r.append(reason); d["reasons"] = r
        it["data"] = d
        setStatus(&it, "blocked", r.joined(separator: "; "))
    }

    // MARK: prepare

    /// targets: [{asset, psb_link?, rename_psb?, after?, twin_missing?, example?}]. Nothing is changed in any original.
    func prepare(session: String, setup: J, targets: [J], job: APJob) -> J {
        self.job = job; defer { self.job = nil }
        let initials = AP.str(setup["initials"])
        let text = APNames.approvalText(terminal: AP.str(setup["terminal"]), property: AP.str(setup["property"]), date: AP.str(setup["date"]),
                                        notes: AP.str(setup["notes"]))
        let tid = AP.newID("T")
        let loc = targets.compactMap { $0["asset"] as? J }.filter { AP.str($0["source"]) == "local" && AP.str($0["type"]) != "psb" }
        job.plan(files: loc.count, bytes: loc.reduce(Int64(0)) { $0 + (AP.i64($1["size"]) ?? 0) })
        store.put("txns", tid, ["id": tid, "session_id": session, "created": AP.now(), "updated": AP.now(), "property": AP.str(setup["property"]),
                                "terminal": AP.str(setup["terminal"]), "approval_date": AP.str(setup["date"]), "notes": AP.str(setup["notes"]),
                                "initials": initials, "special_text": text, "state": "preparing", "data": ["suffix": APNames.suffix(initials)]])
        store.event("Prepare started for \(targets.count) asset(s)", txn: tid)
        var planned = Set<String>()
        var backupNeed: [String: Int64] = [:]
        var byAsset: [String: J] = [:]
        let n = Double(max(1, targets.count))
        for (i, t) in targets.enumerated() {
            if job.cancelled { break }
            guard let a = t["asset"] as? J else { continue }
            job.msg("Checking \(AP.str(a["name"]))", Double(i) / n)
            var it = newItem(tid, a, t["psb_link"] as? J)
            let dep: J? = AP.str(t["after"]).isEmpty ? nil : byAsset[AP.str(t["after"])].flatMap { item(AP.str($0["id"])) }
            if !AP.str(t["twin_missing"]).isEmpty {
                block(&it, "PSB without its flat PSD twin: \(AP.str(t["twin_missing"])) Make a flat PSD of it in the same folder (for example \(AP.str(t["example"]).isEmpty ? "NAME_Flat.psd" : AP.str(t["example"]))), then search again. Nothing was changed.")
            } else if let d = dep, !depOK(d, prepared: true) {
                block(&it, "Not prepared because its twin \(AP.str(d["original_name"])) can't be approved: \(AP.str(d["error"]).isEmpty ? AP.str(d["status"]) : AP.str(d["error"]))")
            } else if AP.str(it["role"]) == "elvis" {
                if let d = dep { setData(&it, "depends_on", AP.str(d["id"])) }
                prepareElvis(&it, a, initials: initials, text: text)
            } else if AP.str(it["role"]) == "psb_offline" {
                var d = dataOf(it); d["reasons"] = ["PSB: no flattened PSD twin was supplied. The PSB is never modified; local approval is incomplete until a PSD is there."]
                it["data"] = d
                setStatus(&it, "attention", AP.strs(d["reasons"]).first)
            } else {
                prepareLocal(&it, a, initials: initials, text: text, planned: &planned, need: &backupNeed, job: job,
                             span: (Double(i) / n, Double(i + 1) / n))
            }
            byAsset[AP.str(a["id"])] = it
            if let link = t["psb_link"] as? J, !AP.str(link["psd_asset_id"]).isEmpty { byAsset[AP.str(link["psd_asset_id"])] = it }
            if AP.truthy(t["rename_psb"]) {
                var pit = newItem(tid, a, nil, role: "psb_rename")
                let cur = item(AP.str(it["id"])) ?? it
                if !depOK(cur, prepared: true) {
                    block(&pit, "The PSB is not renamed because its flat PSD twin \(AP.str(cur["original_name"])) can't be approved: \(AP.str(cur["error"]).isEmpty ? AP.str(cur["status"]) : AP.str(cur["error"]))")
                } else {
                    preparePSBRename(&pit, initials: initials, planned: &planned, dep: cur)
                }
            }
        }
        let ok = items(tid).contains { AP.str($0["status"]) == "prepared" }
        saveTxn(tid) { $0["state"] = ok ? "prepared" : "blocked" }
        store.flush()
        job.msg("Prepared", 1)
        return summary(tid)
    }

    private func newItem(_ tid: String, _ a: J, _ link: J?, role r0: String? = nil) -> J {
        let kind = AP.str(a["type"])
        var role = r0 ?? (AP.str(a["source"]) == "elvis" ? "elvis" : "local")
        if r0 == nil && AP.str(a["source"]) == "local" && kind == "psb" { role = link != nil ? "psd_sister" : "psb_offline" }
        var it: J = ["id": AP.newID("I"), "txn_id": tid, "asset_id": AP.str(a["id"]), "role": role, "kind": AP.str(a["source"]),
                     "file_type": kind, "original_name": AP.str(a["name"]), "approved_name": NSNull(), "original_path": AP.str(a["path"]),
                     "approved_path": NSNull(), "original_hash": NSNull(), "approved_hash": NSNull(), "size": a["size"] ?? NSNull(),
                     "backup_path": NSNull(), "backup_hash": NSNull(), "orig_meta": J(), "new_meta": J(), "elvis_id": a["elvis_id"] ?? NSNull(),
                     "psb_path": NSNull(), "psb_hash": NSNull(), "status": "prepared", "error": NSNull(), "steps": J(),
                     "data": ["warnings": [String](), "reasons": [String]()], "updated": AP.now()]
        if role == "psd_sister", let l = link {
            it["original_path"] = AP.str(l["psd_path"]); it["original_name"] = AP.base(AP.str(l["psd_path"]))
            it["psb_path"] = AP.str(a["path"]); it["psb_hash"] = a["hash"] ?? NSNull(); it["file_type"] = "psd"
            var d = dataOf(it); d["psb"] = ["path": AP.str(a["path"]), "name": AP.str(a["name"]), "link": l]; it["data"] = d
            if !AP.str(l["psd_asset_id"]).isEmpty { it["asset_id"] = AP.str(l["psd_asset_id"]) }
            it["size"] = AP.lstat(AP.str(l["psd_path"])).map { NSNumber(value: $0.size) } ?? NSNull()
        }
        if role == "psb_offline" || role == "psb_rename" { it["psb_path"] = AP.str(a["path"]) }
        save(it)
        return it
    }

    func depOK(_ dep: J, prepared: Bool = false) -> Bool {
        if AP.truthy(dataOf(dep)["already_complete"]) || AP.str(dep["status"]) == "approved" { return true }
        return prepared && AP.str(dep["status"]) == "prepared"
    }

    private func prepareLocal(_ it: inout J, _ a: J, initials: String, text: String, planned: inout Set<String>, need: inout [String: Int64],
                              job: APJob, span: (Double, Double)) {
        let path = AP.str(it["original_path"]), kind = AP.str(it["file_type"]), name = AP.base(path)
        guard let st = AP.lstat(path) else { return block(&it, "The file isn't available (drive disconnected or moved): \(path)") }
        if st.isLink { return block(&it, "This is a symbolic link to another file, not the file itself. Search for and approve the real file (\(AP.realPath(path))); nothing was changed.") }
        if !st.isFile { return block(&it, "The file isn't available (drive disconnected or moved): \(path)") }
        if access(path, R_OK) != 0 { return block(&it, "The file can't be read.") }
        if !AP.canWrite(AP.dir(path)) || !AP.canWrite(path) { return block(&it, "No permission to modify this file or its folder.") }
        let suffixed = APNames.hasApprovalSuffix(name)
        if kind == "psd" || kind == "psb" {
            let h = APNames.header(path)
            if !h.valid { return block(&it, "Not a valid Photoshop file: \(h.error)") }
            if kind == "psd" && h.isPSB { return block(&it, "This file is a PSB (large document) with a .psd extension; it is never modified.") }
            if kind == "psb" { return block(&it, "PSB files are never modified by Approved.") }
        }
        let newName: String, newPath: String
        if suffixed {
            newName = name; newPath = path
            setData(&it, "complete_only", true)
        } else {
            newName = (try? APNames.approvedName(name, initials)) ?? name
            newPath = AP.join(AP.dir(path), newName)
            if AP.exists(newPath) || planned.contains(newPath) { return block(&it, "Naming conflict: \(newName) already exists in that folder. Nothing is overwritten.") }
            planned.insert(newPath)
        }
        it["approved_name"] = newName; it["approved_path"] = newPath
        it["size"] = NSNumber(value: st.size)
        setData(&it, "mtime", st.mtime)
        if let free = AP.freeSpace(AP.dir(path)), Double(free) < Double(st.size) * 1.05 + 4 * 1048576 {
            return block(&it, "Not enough free space beside the file for the metadata write.")
        }
        let broot = backupRoot()
        let key = AP.device(broot).map { "\($0)" } ?? broot
        need[key, default: 0] += st.size
        if let free = AP.freeSpace(AP.isDir(broot) ? broot : AP.dir(broot)), Double(free) < Double(need[key]!) * 1.02 + 4 * 1048576 {
            return block(&it, "Not enough space for the backup in \(broot). Choose another backup location in Settings.")
        }
        // fingerprint and the current metadata
        let (lo, hi) = span
        job.msg("Fingerprinting \(name)", lo)
        job.beginFile(name, st.size)
        guard let h = AP.sha256(path, progress: { d, t in
            job.msg("Fingerprinting \(name)", lo + (hi - lo) * 0.3 * Double(d) / Double(max(t, 1))); job.progress(d, t, "Checksum")
        }, cancelled: { job.cancelled }) else {
            job.endFile(ok: false)
            return block(&it, job.cancelled ? "Cancelled during preparation." : "The file can't be read to checksum it.")
        }
        it["original_hash"] = h
        let psb = dataOf(it)["psb"] as? J
        let expect = AP.str(it["role"]) == "psd_sister" ? AP.str((psb?["link"] as? J)?["psd_hash"]) : AP.str(a["hash"])
        if !expect.isEmpty && expect != h {
            job.endFile(ok: false)
            return block(&it, AP.str(it["role"]) != "psd_sister" ? "The file changed since it was found (checksum differs). Search again."
                : "The flat PSD changed since it was found. Search again.")
        }
        guard let rec = services.metaRead([path])[path] else {
            job.endFile(ok: false)
            return block(&it, "PhotoLab couldn't read the file's metadata, so it won't be written.")
        }
        let rating = AP.int(rec["rating"]) ?? 0
        let instr = AP.str(rec["instructions"])
        var only: J = ["rating": true, "instructions": true]
        if suffixed {
            let hasInstr = instr.lowercased().contains("approved by")
            let needRating = rating != 5
            let missing = (needRating ? ["5-star rating"] : []) + (hasInstr ? [] : ["Special Instructions"])
            if missing.isEmpty {
                job.endFile(ok: true, note: "already complete")
                setData(&it, "already_complete", true)
                return block(&it, "Already approved: the name has the approval suffix and the file already carries the 5-star rating and Special Instructions. Nothing to add.")
            }
            only = ["rating": needRating, "instructions": !hasInstr]
            var d = dataOf(it); d["missing"] = missing
            d["reasons"] = AP.strs(d["reasons"]) + ["Already named as approved; will add only what is missing: \(missing.joined(separator: ", "))."]
            it["data"] = d
        }
        var warnings = AP.strs(dataOf(it)["warnings"])
        if kind == "pdf" { warnings.append("PDF: Special Instructions and the rating are written into the PDF's XMP (PDFs have no IPTC block).") }
        if AP.truthy(only["instructions"]) && text.utf8.count > 256 && kind != "pdf" {
            warnings.append("Special Instructions is \(text.utf8.count) bytes; the IPTC copy is limited to 256 and will be cut off. The XMP copy and the Elvis Approval Comment keep the full text.")
        }
        setData(&it, "warnings", warnings)
        it["orig_meta"] = ["key": ["rating": rating, "instructions": instr], "record": rec, "text": text, "only": only,
                           "digest": AP.orNull(APVerify.pictureDigest(path, kind))]
        // the verified backup (a new file, through PhotoLab; kept until purged)
        let bdir = AP.join(AP.join(broot, AP.str(it["txn_id"])), AP.str(it["id"]))
        job.msg("Backing up \(name)", lo + (hi - lo) * 0.3)
        journal(it, "backup", "begin", ["to": AP.join(bdir, name)] as J)
        do { try services.makeFolders([bdir]) } catch {
            job.endFile(ok: false)
            return block(&it, "The backup folder couldn't be made: \(error)")
        }
        let r = services.copy([path], into: bdir, conflict: "keepBoth", progress: { d, t in
            job.msg("Backing up \(name)", lo + (hi - lo) * (0.3 + 0.6 * Double(d) / Double(max(t, 1)))); job.progress(d, t, "Copying backup")
        }, cancelled: { job.cancelled })
        guard let done = (r["done"] as? [J])?.first, !AP.str(done["to"]).isEmpty else {
            job.endFile(ok: false, note: "backup failed")
            let why = AP.str(((r["failed"] as? [J])?.first)?["why"])
            return block(&it, "The backup couldn't be made\(why.isEmpty ? "" : ": " + why). Nothing was changed.")
        }
        let bpath = AP.str(done["to"])
        job.msg("Checking the backup of \(name)", lo + (hi - lo) * 0.9)
        let bh = AP.sha256(bpath, progress: { d, t in job.progress(d, t, "Verifying backup") }, cancelled: { job.cancelled })
        if bh != h {
            job.endFile(ok: false, note: "backup verification failed")
            return block(&it, "Backup verification failed (its checksum differs from the original's). Nothing was changed.")
        }
        diag("  Backup verified (SHA-256 \(h.prefix(12))...)")
        it["backup_path"] = bpath; it["backup_hash"] = h
        step(&it, "backup", "done", ["path": bpath, "sha256": h])
        job.endFile(ok: true)
    }

    private func preparePSBRename(_ it: inout J, initials: String, planned: inout Set<String>, dep: J) {
        let path = AP.str(it["original_path"]), name = AP.base(path)
        setData(&it, "depends_on", AP.str(dep["id"]))
        setData(&it, "twin", ["name": AP.str(dep["approved_name"]).isEmpty ? AP.str(dep["original_name"]) : AP.str(dep["approved_name"]),
                              "path": AP.str(dep["approved_path"]).isEmpty ? AP.str(dep["original_path"]) : AP.str(dep["approved_path"])] as J)
        guard let st = AP.lstat(path) else { return block(&it, "The PSB isn't available (drive disconnected or moved): \(path)") }
        if st.isLink { return block(&it, "This PSB is a symbolic link, not the file itself; nothing was changed.") }
        if !st.isFile { return block(&it, "The PSB isn't available (drive disconnected or moved): \(path)") }
        if !AP.canWrite(AP.dir(path)) { return block(&it, "No permission to rename files in this folder.") }
        if APNames.hasApprovalSuffix(name) {
            setData(&it, "already_complete", true)
            return block(&it, "This PSB already has the approval suffix; nothing to do.")
        }
        let h = APNames.header(path)
        if !h.valid { return block(&it, "Not a valid Photoshop file: \(h.error)") }
        let newName = (try? APNames.approvedName(name, initials)) ?? name
        let newPath = AP.join(AP.dir(path), newName)
        if AP.exists(newPath) || planned.contains(newPath) { return block(&it, "Naming conflict: \(newName) already exists in that folder. Nothing is overwritten.") }
        planned.insert(newPath)
        it["approved_name"] = newName; it["approved_path"] = newPath; it["size"] = NSNumber(value: st.size)
        setData(&it, "mtime", st.mtime)
        var d = dataOf(it)
        d["reasons"] = AP.strs(d["reasons"]) + ["PSB: renamed only. Its pixels and metadata are not changed; the metadata goes on the flat PSD \(AP.str((d["twin"] as? J)?["name"]))."]
        it["data"] = d
        it["orig_meta"] = ["rename_only": true]
        step(&it, "capture", "done", ["size": NSNumber(value: st.size)])
    }

    private func prepareElvis(_ it: inout J, _ a: J, initials: String, text: String) {
        let s = settings
        let f = s["elvis_fields"] as? J ?? [:]
        if AP.isNull(s["elvis_verified"]) { return block(&it, "Elvis isn't verified yet: run Settings > Test Elvis against a scratch asset first.") }
        if !APElvis.requiredKeys.allSatisfy({ !AP.str(f[$0]).isEmpty }) {
            return block(&it, "The Elvis field names (Status, Approval state, Approval Comment, Star rating) aren't all set in Settings.")
        }
        guard let c = elvisFn() else { return block(&it, "Elvis isn't set up or isn't reachable.") }
        let active = APElvis.fieldKeys.filter { !AP.str(f[$0]).isEmpty }
        do {
            let hit = try c.getAsset(AP.str(a["elvis_id"]), fields: active.map { AP.str(f[$0]) }.joined(separator: ","))
            let md = APElvis.meta(hit)
            let name = APElvis.hitName(hit).isEmpty ? AP.str(a["name"]) : APElvis.hitName(hit)
            let folder = APElvis.sval(md["folderPath"]).isEmpty ? AP.str(a["dir"]) : APElvis.sval(md["folderPath"])
            var current = J()
            for k in active { current[k] = AP.orNull(APElvis.val(md[AP.str(f[k])])) }
            let want = APElvis.wanted(s["elvis_values"] as? J ?? [:], text)
            let apath = APElvis.sval(md["assetPath"]).isEmpty ? AP.str(a["path"]) : APElvis.sval(md["assetPath"])
            if APNames.hasApprovalSuffix(name) {
                let missing = active.filter { !APElvis.fieldOK($0, current[$0], want[$0], looseComment: true) }
                if missing.isEmpty {
                    setData(&it, "already_complete", true)
                    return block(&it, "Already approved: the name has the approval suffix and Status, Approval state, Approval Comment, star rating and Archive Reserved are all set. Nothing to add.")
                }
                var d = dataOf(it)
                d["complete_only"] = true
                d["missing"] = missing.map { APElvis.fieldLabels[$0] ?? $0 }
                d["reasons"] = AP.strs(d["reasons"]) + ["Already named as approved; will add only what is missing: \(AP.strs(d["missing"]).joined(separator: ", "))."]
                it["data"] = d
                it["original_name"] = name; it["approved_name"] = name; it["original_path"] = apath; it["approved_path"] = apath
            } else {
                let newName = (try? APNames.approvedName(name, initials)) ?? name
                let clash = try c.existingNames(folder, [newName])
                if !clash.isEmpty { return block(&it, "Naming conflict in Elvis: \(newName) already exists in \(folder).") }
                it["original_name"] = name; it["approved_name"] = newName; it["original_path"] = apath
                it["approved_path"] = (folder.hasSuffix("/") ? String(folder.dropLast()) : folder) + "/" + newName
            }
            it["orig_meta"] = ["fields": current, "field_names": f, "filename": name, "assetPath": AP.str(it["original_path"]), "text": text,
                               "folder": folder, "complete_only": AP.truthy(dataOf(it)["complete_only"])]
            step(&it, "capture", "done", ["fields": current])
        } catch {
            block(&it, "Elvis: \(error)")
        }
    }

    // MARK: views

    func summary(_ tid: String) -> J {
        let t = txn(tid) ?? [:]
        var tv = J()
        for k in ["id", "session_id", "created", "property", "terminal", "approval_date", "notes", "initials", "special_text", "state"] { tv[k] = t[k] ?? NSNull() }
        return ["txn": tv, "items": items(tid).map { view($0) }]
    }

    func view(_ it: J) -> J {
        let d = dataOf(it)
        var v: J = ["id": AP.str(it["id"]), "asset_id": AP.str(it["asset_id"]), "role": AP.str(it["role"]), "kind": AP.str(it["kind"]),
                    "type": AP.str(it["file_type"]), "from_name": AP.str(it["original_name"]), "to_name": it["approved_name"] ?? NSNull(),
                    "path": AP.str(it["original_path"]), "approved_path": it["approved_path"] ?? NSNull(), "status": AP.str(it["status"]),
                    "label": APTxn.statusLabels[AP.str(it["status"])] ?? AP.str(it["status"]), "error": it["error"] ?? NSNull(),
                    "warnings": AP.strs(d["warnings"]), "reasons": AP.strs(d["reasons"]), "backup_path": it["backup_path"] ?? NSNull(),
                    "steps": steps(it), "psb_path": it["psb_path"] ?? NSNull(), "size": it["size"] ?? NSNull(),
                    "missing": AP.truthy(d["complete_only"]) ? (d["missing"] ?? NSNull()) : NSNull()]
        if AP.str(it["role"]) == "psb_rename" {
            v["rename_only"] = true
            v["twin"] = d["twin"] ?? NSNull()
            return v
        }
        let om = it["orig_meta"] as? J ?? [:]
        if AP.str(it["role"]) == "elvis" {
            let f = om["fields"] as? J ?? [:], vals = settings["elvis_values"] as? J ?? [:]
            let names = om["field_names"] as? J ?? [:]
            v["elvis"] = ["status": [f["status"] ?? NSNull(), vals["status"] ?? "Final"],
                          "approval_state": [f["approval_state"] ?? NSNull(), vals["approval_state"] ?? "Approved"],
                          "comment": [f["approval_comment"] ?? NSNull(), om["text"] ?? NSNull()],
                          "rating": [f["rating"] ?? NSNull(), vals["rating"] ?? 5],
                          "archive_reserved": AP.str(names["archive_reserved"]).isEmpty ? NSNull() as Any : [f["archive_reserved"] ?? NSNull(), vals["archive_reserved"] ?? "True"] as Any] as J
        } else {
            let key = om["key"] as? J ?? [:]
            v["rating"] = [key["rating"] ?? NSNull(), 5]
            v["special"] = [key["instructions"] ?? NSNull(), om["text"] ?? NSNull()]
        }
        return v
    }

    // MARK: commit

    func commit(_ tid: String, job: APJob, only: Set<String>? = nil) throws -> J {
        guard txn(tid) != nil else { throw APError("Unknown approval.") }
        self.job = job; defer { self.job = nil }
        saveTxn(tid) { $0["state"] = "committing" }
        let todo = items(tid).filter { (only == nil || only!.contains(AP.str($0["id"]))) && ["prepared", "failed", "processing", "attention"].contains(AP.str($0["status"])) && AP.str($0["role"]) != "psb_offline" }
        let n = Double(max(1, todo.count))
        job.diag("Approving \(todo.count) item(s)")
        preflightElvis(todo, back: false, job: job)
        for (k, it0) in todo.enumerated() {
            if job.cancelled { break }
            guard var it = item(AP.str(it0["id"])) else { continue }
            job.msg("Approving \(AP.str(it["original_name"]))", Double(k) / n)
            job.diag("\(AP.str(it["role"]) == "elvis" ? "Elvis:" : "File:") \(AP.str(it["original_path"])) (\(AP.str(it["role"]).replacingOccurrences(of: "_", with: " ")))")
            advance(&it, job: job, span: (Double(k) / n, Double(k + 1) / n))
        }
        // One automatic retry of failed items (often transient: a volume waking up, a file busy); the first error stays in the audit trail.
        if !job.cancelled && !noAutoRetry {
            let failed = todo.compactMap { item(AP.str($0["id"])) }.filter { AP.str($0["status"]) == "failed" }
            if !failed.isEmpty {
                for f in failed { store.event("First attempt failed for \(AP.str(f["original_name"])): \(AP.str(f["error"])) (retrying automatically)", level: "warning", txn: tid) }
                Thread.sleep(forTimeInterval: retryDelay)
                job.diag("Automatic retry of \(failed.count) item(s)")
                for f in failed {
                    if job.cancelled { break }
                    guard var it = item(AP.str(f["id"])) else { continue }
                    job.msg("Retrying \(AP.str(it["original_name"]))", 0.95)
                    advance(&it, job: job, span: (0.95, 1))
                    if AP.str(item(AP.str(f["id"]))?["status"]) == "approved" {
                        store.event("\(AP.str(f["original_name"])) succeeded on the automatic retry (first error: \(AP.str(f["error"])))", txn: tid)
                    }
                }
            }
        }
        finish(tid)
        job.msg("Done", 1)
        return summary(tid)
    }

    func finish(_ tid: String) {
        let sts = items(tid).map { AP.str($0["status"]) }
        var state = "prepared"
        if !sts.isEmpty && sts.allSatisfy({ $0 == "approved" }) { state = "committed" }
        else if sts.contains("approved") { state = "partial" }
        else if sts.contains(where: { ["failed", "attention", "blocked"].contains($0) }) { state = sts.contains("prepared") ? "partial" : "failed" }
        saveTxn(tid) { $0["state"] = state }
        store.event("Approval \(tid): \(state)", txn: tid)
        store.flush()
    }

    func advance(_ it: inout J, job: APJob, span: (Double, Double), deep: Bool? = nil) {
        setStatus(&it, "processing")
        let role = AP.str(it["role"])
        if role == "psb_rename" { return advancePSBRename(&it) }
        let depID = AP.str(dataOf(it)["depends_on"])
        if !depID.isEmpty && role == "elvis", let dep = item(depID), !depOK(dep) {
            return setStatus(&it, "failed", "Waiting for its flat PSD \(AP.str(dep["original_name"])) to be approved first; this PSB was not changed. Retry once the flat PSD is approved.")
        }
        if role == "elvis" { advanceElvis(&it) } else { advanceLocal(&it, job: job, span: span, deep: deep) }
    }

    // MARK: local files

    func diagnoseLocal(_ it: J, deep: Bool) -> J {
        let orig = AP.str(it["original_path"]), appr = AP.str(it["approved_path"])
        var d: J = ["orig_exists": AP.exists(orig), "appr_exists": !appr.isEmpty && AP.exists(appr)]
        let oe = AP.truthy(d["orig_exists"]), ae = AP.truthy(d["appr_exists"])
        d["conflict"] = oe && ae && orig != appr
        let cur: String? = ae ? appr : oe ? orig : nil
        d["current"] = AP.orNull(cur)
        let bp = AP.str(it["backup_path"])
        let size = AP.i64(it["size"]) ?? -1
        var bok = !bp.isEmpty && AP.lstat(bp)?.isFile == true && AP.lstat(bp)?.size == size
        if bok && deep { bok = AP.sha256(bp) == AP.str(it["original_hash"]) }
        d["backup_ok"] = bok
        d["meta_applied"] = NSNull(); d["unmodified"] = NSNull()
        if let c = cur, !AP.truthy(d["conflict"]) {
            let om = it["orig_meta"] as? J ?? [:]
            let only = om["only"] as? J ?? [:]
            if let rec = services.metaRead([c])[c] {
                let ratingOK = AP.int(rec["rating"]) == 5
                let instrOK = !AP.truthy(only["instructions"]) || APVerify.sameInstructions(AP.str(rec["instructions"]), AP.str(om["text"]))
                d["meta_applied"] = ratingOK && instrOK
            }
            if !AP.truthy(d["meta_applied"]), let st = AP.lstat(c) {
                d["now"] = ["size": NSNumber(value: st.size), "mtime": st.mtime] as J
                let mt = AP.dbl(dataOf(it)["mtime"]) ?? -1
                if deep { d["unmodified"] = AP.sha256(c) == AP.str(it["original_hash"]) }
                else if st.size == size && abs(st.mtime - mt) < 1e-3 { d["unmodified"] = true }
                else if st.size == size && !AP.str(it["original_hash"]).isEmpty {
                    // Only the date moved (iCloud, Finder, Photo Mechanic...): the content decides.
                    let same = AP.sha256(c) == AP.str(it["original_hash"])
                    d["unmodified"] = same; d["date_only"] = same
                } else { d["unmodified"] = false }
            }
        }
        return d
    }

    private func advanceLocal(_ it: inout J, job: APJob, span: (Double, Double), deep deep0: Bool?) {
        let om = it["orig_meta"] as? J ?? [:]
        let st = steps(it)
        let deep = deep0 ?? (AP.str(st["metadata"]) == "begin" || AP.str(st["rename"]) == "begin")
        let d = diagnoseLocal(it, deep: deep)
        if AP.truthy(d["conflict"]) { return setStatus(&it, "attention", "Both \(AP.str(it["original_name"])) and \(AP.str(it["approved_name"])) exist; nothing was changed. Resolve this by hand.") }
        guard let cur = d["current"] as? String else { return setStatus(&it, "attention", "The file is missing (drive disconnected?). Reconnect it and retry.") }
        if !AP.truthy(d["backup_ok"]) { return setStatus(&it, "attention", "The verified backup is missing or doesn't match; the file is not modified until a good backup exists.") }
        let kind = AP.str(it["file_type"]), text = AP.str(om["text"])
        let only = om["only"] as? J ?? ["rating": true, "instructions": true]
        if !AP.truthy(d["meta_applied"]) {
            if AP.truthy(d["date_only"]) { diag("  \(AP.str(it["original_name"])): modification date changed since Prepare, content identical (SHA-256 checked); continuing") }
            if !(d["unmodified"] as? Bool ?? false) {
                let now = d["now"] as? J ?? [:]
                let what = (AP.i64(now["size"]) != nil && AP.i64(now["size"]) != AP.i64(it["size"]))
                    ? "size \(AP.str(it["size"])) -> \(AP.str(now["size"])) bytes" : "same size, different content (SHA-256)"
                return setStatus(&it, "attention", "The file's content changed after it was checked and backed up (\(what)), so nothing was written. Another program may have saved it (an editor, Photo Mechanic, iCloud). Check the file, then stage it again. The checked original is safe in the backup.")
            }
            step(&it, "metadata", "begin", ["file": cur])
            job.msg("Writing metadata: \(AP.str(it["original_name"]))", span.0 + (span.1 - span.0) * 0.1)
            var w: J = ["path": cur]
            if AP.truthy(only["rating"]) { w["rating"] = 5 }
            if AP.truthy(only["instructions"]) { w["set"] = ["instructions": text] }
            let r = services.metaWrite([w])
            let failed = (r["failed"] as? [J])?.first
            if !AP.str(r["error"]).isEmpty || failed != nil || !AP.strs(r["done"]).contains(cur) {
                let why = !AP.str(r["error"]).isEmpty ? AP.str(r["error"]) : AP.str(failed?["why"]).isEmpty ? "PhotoLab did not write it" : AP.str(failed?["why"])
                step(&it, "metadata", "failed", ["error": why])
                return setStatus(&it, "failed", "Metadata write failed: \(why). The file is unchanged.")
            }
            let (ok, problems) = APVerify.check(cur, kind: kind, it: it, services: services)
            it["new_meta"] = ["verified": ok, "problems": problems, "notes": AP.strs(r["notes"])] as J
            if !ok {
                step(&it, "metadata", "failed", ["problems": problems])
                return setStatus(&it, "failed", "Verification after the metadata write failed: \(problems.joined(separator: "; ")). The original is safe in the backup (\(AP.str(it["backup_path"]))).")
            }
            step(&it, "metadata", "done", ["verified": true])
        } else if ["begin", "failed"].contains(AP.str(st["metadata"])) {
            // On the file, but its check failed or never finished (an interruption): check it all again.
            let (ok, problems) = APVerify.check(cur, kind: kind, it: it, services: services)
            it["new_meta"] = ["verified": ok, "problems": problems, "reverified": true] as J
            if !ok {
                step(&it, "metadata", "failed", ["problems": problems, "reverified": true])
                return setStatus(&it, "attention", "The written file did not pass verification: \(problems.joined(separator: "; ")). It was not renamed or marked approved. The original is safe in the backup (\(AP.str(it["backup_path"]))).")
            }
            step(&it, "metadata", "done", ["reverified": true])
        } else {
            step(&it, "metadata", "done", ["already": true])
        }
        // rename (PhotoLab: never over another file); skipped when the file already carried the approval name
        let appr = AP.str(it["approved_path"])
        if !AP.truthy(d["appr_exists"]) && cur != appr {
            step(&it, "rename", "begin", ["from": cur, "to": appr])
            do {
                let to = try services.renameFile(cur, AP.str(it["approved_name"]))
                if to != appr || AP.exists(cur) || !AP.exists(appr) {
                    step(&it, "rename", "failed", ["error": "verification"])
                    return setStatus(&it, "failed", "Rename could not be confirmed.")
                }
            } catch {
                step(&it, "rename", "failed", ["error": "\(error)"])
                return setStatus(&it, "failed", "Rename failed: \(error). Metadata is already written; retry will only rename.")
            }
            services.foldersChanged([AP.dir(appr)])
        }
        step(&it, "rename", "done")
        job.msg("Fingerprinting approved file", span.0 + (span.1 - span.0) * 0.8)
        guard let ah = AP.sha256(appr, cancelled: { job.cancelled }), let ast = AP.lstat(appr) else {
            return setStatus(&it, "attention", "Approved, but the final checksum couldn't be read.")
        }
        it["approved_hash"] = ah
        it["approved_size"] = NSNumber(value: ast.size)
        setStatus(&it, "approved")
        store.event("Approved \(AP.str(it["original_name"])) -> \(AP.str(it["approved_name"]))", txn: AP.str(it["txn_id"]))
    }

    private func advancePSBRename(_ it: inout J) {
        let depID = AP.str(dataOf(it)["depends_on"])
        if !depID.isEmpty, let dep = item(depID), !depOK(dep) {
            return setStatus(&it, "failed", "Waiting for its flat PSD \(AP.str(dep["original_name"])) to be approved first; the PSB was not renamed. Retry once the flat PSD is approved.")
        }
        let orig = AP.str(it["original_path"]), appr = AP.str(it["approved_path"])
        let oe = AP.exists(orig), ae = AP.exists(appr)
        if oe && ae { return setStatus(&it, "attention", "Both \(AP.str(it["original_name"])) and \(AP.str(it["approved_name"])) exist; nothing was changed. Resolve this by hand.") }
        if !oe && !ae { return setStatus(&it, "attention", "The PSB is missing (drive disconnected?). Reconnect it and retry.") }
        if oe {
            guard let st = AP.lstat(orig), st.size == AP.i64(it["size"]), abs(st.mtime - (AP.dbl(dataOf(it)["mtime"]) ?? -1)) <= 1e-3 else {
                return setStatus(&it, "attention", "The PSB changed since it was checked; it was not renamed. Search again.")
            }
            step(&it, "rename", "begin", ["from": orig, "to": appr])
            do { _ = try services.renameFile(orig, AP.str(it["approved_name"])) } catch {
                step(&it, "rename", "failed", ["error": "\(error)"])
                return setStatus(&it, "failed", "Rename failed: \(error). The PSB is unchanged.")
            }
            services.foldersChanged([AP.dir(appr)])
        }
        if AP.exists(orig) || AP.lstat(appr)?.size != AP.i64(it["size"]) {
            step(&it, "rename", "failed", ["error": "verification"])
            return setStatus(&it, "failed", "The PSB rename could not be confirmed.")
        }
        step(&it, "rename", "done")
        setStatus(&it, "approved")
        store.event("PSB renamed \(AP.str(it["original_name"])) -> \(AP.str(it["approved_name"])) (file not changed)", txn: AP.str(it["txn_id"]))
    }

    // MARK: Elvis

    func diagnoseElvis(_ it: J, _ c: APElvis) throws -> J {
        let om = it["orig_meta"] as? J ?? [:]
        let fn = om["field_names"] as? J ?? [:]
        let hit = try c.getAsset(AP.str(it["elvis_id"]), fields: APElvis.fieldKeys.compactMap { AP.str(fn[$0]).isEmpty ? nil : AP.str(fn[$0]) }.joined(separator: ","))
        let md = APElvis.meta(hit)
        let want = APElvis.wanted(settings["elvis_values"] as? J ?? [:], AP.str(om["text"]))
        let loose = AP.truthy(om["complete_only"])
        var ok = J()
        for k in APElvis.fieldKeys { ok[k] = AP.str(fn[k]).isEmpty ? true : APElvis.fieldOK(k, APElvis.val(md[AP.str(fn[k])]), want[k], looseComment: loose) }
        let name = APElvis.hitName(hit)
        return ["filename": name, "ok": ok, "meta_ok": ok.values.allSatisfy { ($0 as? Bool) == true },
                "renamed": name == AP.str(it["approved_name"]), "still_original": name == AP.str(it["original_name"])]
    }

    /// alpha.167 (user): PhotoLab's one question for the Elvis assets of a run - the approval values and names (or,
    /// `back`, the original ones) - before any is changed. Writes it confirmed then go through without asking again;
    /// what PhotoLab refuses (an archived asset, a field it may not write) fails on its own with PhotoLab's reason.
    private func preflightElvis(_ todo: [J], back: Bool, job: APJob) {
        let els = todo.filter { AP.str($0["role"]) == "elvis" }
        guard !els.isEmpty, let c = elvisFn() else { return }
        let boolf = AP.strs(settings["elvis_bool_fields"])
        var list: [(id: String, set: J, name: String?)] = []
        for it in els {
            let om = it["orig_meta"] as? J ?? [:]
            let fn = om["field_names"] as? J ?? [:]
            c.allowedFields.formUnion(fn.values.map { AP.str($0) }.filter { !$0.isEmpty })
            let want = APElvis.wanted(settings["elvis_values"] as? J ?? [:], AP.str(om["text"]))
            let orig = om["fields"] as? J ?? [:]
            var set = J()
            for k in APElvis.fieldKeys where !AP.str(fn[k]).isEmpty {
                if back {
                    guard let o = orig[k] else { continue }
                    set[AP.str(fn[k])] = APElvis.coerce(k, AP.isNull(o) ? "" : o, boolf)
                } else {
                    set[AP.str(fn[k])] = APElvis.coerce(k, want[k] ?? "", boolf)
                }
            }
            let from = AP.str(it["original_name"]), to = AP.str(it["approved_name"])
            list.append((id: AP.str(it["elvis_id"]), set: set, name: from == to ? nil : (back ? from : to)))
        }
        do {
            let r = try c.preflight(back ? "Put \(list.count) Elvis asset(s) back as they were" : "Approve \(list.count) asset(s) in Elvis", list)
            if r.allowed.isEmpty { job.diag("PhotoLab: not confirmed - nothing is changed in Elvis") }
            for w in r.refused { job.diag("PhotoLab leaves alone: \(w)") }
        } catch {
            job.diag("PhotoLab's check before changing Elvis: \(error)")
        }
    }

    private func advanceElvis(_ it: inout J) {
        guard let c = elvisFn() else { return setStatus(&it, "failed", "Elvis isn't reachable/signed in.") }
        let om = it["orig_meta"] as? J ?? [:]
        let fn = om["field_names"] as? J ?? [:]
        c.allowedFields = Set(fn.values.map { AP.str($0) }.filter { !$0.isEmpty })
        let want = APElvis.wanted(settings["elvis_values"] as? J ?? [:], AP.str(om["text"]))
        let boolf = AP.strs(settings["elvis_bool_fields"])
        do {
            var d = try diagnoseElvis(it, c)
            if !AP.truthy(d["renamed"]) && !AP.truthy(d["still_original"]) {
                return setStatus(&it, "attention", "The Elvis asset is now called \(AP.str(d["filename"])), which is neither the original nor the approved name. Nothing was changed.")
            }
            if !AP.truthy(d["meta_ok"]) {
                step(&it, "metadata", "begin")
                let okm = d["ok"] as? J ?? [:]
                var upd = J()
                for k in APElvis.fieldKeys where !AP.str(fn[k]).isEmpty && !AP.truthy(okm[k]) { upd[AP.str(fn[k])] = APElvis.coerce(k, want[k] ?? "", boolf) }
                try c.updateMetadata(AP.str(it["elvis_id"]), upd)
                d = try diagnoseElvis(it, c)           // never trust the request: read it back
                if !AP.truthy(d["meta_ok"]) {
                    step(&it, "metadata", "failed", ["ok": d["ok"] ?? J()])
                    let okm2 = d["ok"] as? J ?? [:]
                    let bad = APElvis.fieldKeys.filter { !AP.truthy(okm2[$0]) }.map { APElvis.fieldLabels[$0] ?? $0 }.joined(separator: ", ")
                    return setStatus(&it, "failed", "Elvis accepted the update but these didn't take effect (read-back differs): \(bad). Previous values are recorded; retry is safe.")
                }
            }
            step(&it, "metadata", "done")
            if !AP.truthy(d["renamed"]) {
                step(&it, "rename", "begin")
                try c.renameAsset(AP.str(it["elvis_id"]), AP.str(it["approved_name"]))
                d = try diagnoseElvis(it, c)
                if !AP.truthy(d["renamed"]) {
                    step(&it, "rename", "failed")
                    return setStatus(&it, "attention", "Elvis metadata is updated but the rename didn't take effect. Retry will only rename.")
                }
            }
            step(&it, "rename", "done")
            it["new_meta"] = ["filename": AP.str(d["filename"]), "verified": true] as J
            setStatus(&it, "approved")
            store.event("Elvis approved \(AP.str(it["original_name"])) -> \(AP.str(it["approved_name"]))", txn: AP.str(it["txn_id"]))
        } catch {
            step(&it, "elvis", "failed", ["error": "\(error)"])
            setStatus(&it, AP.str(steps(it)["metadata"]) == "done" ? "attention" : "failed", "Elvis: \(error). Retry is safe; completed steps aren't repeated.")
        }
    }

    // MARK: interruptions

    func interrupted() -> [J] {
        return store.ordered("items").filter { AP.str($0["status"]) == "processing" }.map { it in
            var info: J = ["item": view(it), "txn_id": AP.str(it["txn_id"])]
            switch AP.str(it["role"]) {
            case "psb_rename": info["facts"] = ["orig_exists": AP.exists(AP.str(it["original_path"])), "appr_exists": AP.exists(AP.str(it["approved_path"]))] as J
            case "elvis":
                if let c = elvisFn(), let d = try? diagnoseElvis(it, c) { info["facts"] = ["filename": AP.str(d["filename"]), "renamed": d["renamed"] ?? false, "metadata_set": d["meta_ok"] ?? false] as J }
                else { info["facts"] = ["error": "Elvis not reachable"] as J }
            default:
                let d = diagnoseLocal(it, deep: false)
                info["facts"] = ["original_name_there": d["orig_exists"] ?? false, "approved_name_there": d["appr_exists"] ?? false,
                                 "backup_ok": d["backup_ok"] ?? false, "metadata_written": d["meta_applied"] ?? NSNull()] as J
            }
            return info
        }
    }

    func resume(_ itemID: String, job: APJob) throws -> J {
        guard var it = item(itemID) else { throw APError("Unknown item.") }
        self.job = job; defer { self.job = nil }
        job.diag("Resuming \(AP.str(it["original_path"]))")
        if ["elvis", "psb_rename"].contains(AP.str(it["role"])) { advance(&it, job: job, span: (0, 1)) }
        else { advance(&it, job: job, span: (0, 1), deep: true) }
        finish(AP.str(it["txn_id"]))
        return summary(AP.str(it["txn_id"]))
    }

    // MARK: roll back (never deletes or overwrites)

    func rollbackPlan(_ tid: String) -> [J] {
        var plans: [J] = []
        for it in items(tid) where AP.str(it["status"]) == "approved" {
            let d = dataOf(it), id = AP.str(it["id"])
            switch AP.str(it["role"]) {
            case "elvis":
                plans.append(["item": id, "kind": "elvis", "name": AP.str(it["approved_name"]), "restore_name": AP.str(it["original_name"]),
                              "text": "Put the Elvis fields and the asset name back to their original values. Nothing is deleted."])
            case "psb_rename":
                let back = AP.join(AP.dir(AP.str(it["approved_path"])), AP.str(it["original_name"]))
                plans.append(["item": id, "kind": "psb_rename", "name": AP.str(it["approved_name"]), "dest": back,
                              "text": "Rename the PSB back to \(AP.str(it["original_name"])). Nothing is copied, changed or deleted."])
            default:
                if !AP.str(d["backup_purged"]).isEmpty {
                    plans.append(["item": id, "kind": "purged", "name": AP.str(it["approved_name"]), "unavailable": true,
                                  "text": "The backup of the original was purged on \(AP.str(d["backup_purged"])), so this can't be rolled back."])
                } else {
                    let origin = AP.str(d["origin_dir"]).isEmpty ? AP.dir(AP.str(it["approved_path"])) : AP.str(d["origin_dir"])
                    let folder = AP.join(origin, "Approved Restored")
                    plans.append(["item": id, "kind": "local", "name": AP.str(it["approved_name"]), "approved_path": AP.str(it["approved_path"]),
                                  "dest": AP.join(folder, AP.str(it["original_name"])),
                                  "text": "Create a restored copy of the original from the verified backup (a free name if one is there already). The approved file stays exactly where it is."])
                }
            }
        }
        return plans
    }

    func rollback(_ tid: String, choices: J?, job: APJob) -> J {
        self.job = job; defer { self.job = nil }
        var results: [J] = []
        let plans = rollbackPlan(tid)
        let chosen = plans.filter { AP.str($0["kind"]) == "elvis" && (choices == nil || choices![AP.str($0["item"])] != nil) }
        preflightElvis(chosen.compactMap { item(AP.str($0["item"])) }, back: true, job: job)
        let loc = plans.filter { AP.str($0["kind"]) == "local" && (choices == nil || choices![AP.str($0["item"])] != nil) }
        job.plan(files: loc.count, bytes: loc.reduce(Int64(0)) { $0 + (AP.lstat(AP.str(item(AP.str($1["item"]))?["backup_path"]))?.size ?? 0) })
        for p in plans {
            let iid = AP.str(p["item"])
            if AP.truthy(p["unavailable"]) || (choices != nil && choices![iid] == nil) { continue }
            guard var it = item(iid) else { continue }
            let rid = AP.newID("R")
            store.audit("rollback", ["id": rid, "txn_id": tid, "item_id": iid, "state": "begin", "restored_path": "", "detail": ""])
            do {
                let res: J
                switch AP.str(it["role"]) {
                case "elvis": res = try rollbackElvis(it)
                case "psb_rename": res = try rollbackPSB(it, AP.str(p["dest"]))
                default: res = try rollbackLocal(it, AP.dir(AP.str(p["dest"])), job: job)
                }
                store.audit("rollback", ["id": rid, "txn_id": tid, "item_id": iid, "state": "done", "restored_path": AP.str(res["restored_path"]), "detail": AP.json(res)])
                let complete = res["complete"] as? Bool ?? true
                setStatus(&it, complete ? "rolled_back" : "attention", complete ? nil : AP.str(res["note"]))
                var r = res; r["item"] = iid; r["name"] = AP.str(it["approved_name"])
                results.append(r)
            } catch {
                store.audit("rollback", ["id": rid, "txn_id": tid, "item_id": iid, "state": "failed", "restored_path": "", "detail": "\(error)"])
                setStatus(&it, "attention", "Rollback problem: \(error). The approved version is untouched.")
                results.append(["item": iid, "name": AP.str(it["approved_name"]), "error": "\(error)"])
            }
        }
        let sts = items(tid).map { AP.str($0["status"]) }
        if !sts.isEmpty && sts.allSatisfy({ ["rolled_back", "blocked", "attention"].contains($0) }) && sts.contains("rolled_back") {
            saveTxn(tid) { $0["state"] = "rolled_back" }
        }
        store.event("Rollback run on \(tid)", txn: tid)
        store.flush()
        return ["results": results, "summary": summary(tid)]
    }

    private func rollbackLocal(_ it: J, _ folder: String, job: APJob) throws -> J {
        let bp = AP.str(it["backup_path"])
        guard !bp.isEmpty, AP.isFile(bp) else { throw APError("The backup is missing.") }
        guard AP.sha256(bp) == AP.str(it["original_hash"]) else { throw APError("The backup no longer matches its recorded checksum; refusing to restore from it.") }
        var j = it
        journal(j, "rollback", "begin", ["into": folder] as J)
        job.msg("Restoring \(AP.str(it["original_name"]))", 0.3)
        job.beginFile(AP.str(it["original_name"]), AP.lstat(bp)?.size ?? 0)
        try services.makeFolders([folder])
        let r = services.copy([bp], into: folder, conflict: "keepBoth", progress: { d, t in job.progress(d, t, "Copying from backup") }, cancelled: { job.cancelled })
        job.endFile(ok: true)
        guard let to = ((r["done"] as? [J])?.first).map({ AP.str($0["to"]) }), !to.isEmpty else {
            throw APError("The restored copy couldn't be made: \(AP.str(((r["failed"] as? [J])?.first)?["why"]))")
        }
        guard AP.sha256(to) == AP.str(it["original_hash"]) else { throw APError("The restored copy didn't verify.") }
        let om = it["orig_meta"] as? J ?? [:]
        let okey = om["key"] as? J ?? [:]
        let rec = services.metaRead([to])[to] ?? [:]
        let same = AP.int(rec["rating"]) == AP.int(okey["rating"]) && AP.str(rec["instructions"]) == AP.str(okey["instructions"])
        j["steps"] = steps(j)
        journal(j, "rollback", "done", ["restored": to, "metadata_matches_original": same] as J)
        services.foldersChanged([folder])
        return ["restored_path": to, "complete": true, "sha256": AP.str(it["original_hash"]), "metadata_matches_original": same,
                "note": "The approved file was left in place at \(AP.str(it["approved_path"]))."]
    }

    private func rollbackPSB(_ it: J, _ dest: String) throws -> J {
        let cur = AP.str(it["approved_path"])
        guard AP.isFile(cur) else { throw APError("The renamed PSB isn't at \(cur) any more.") }
        guard AP.lstat(cur)?.size == AP.i64(it["size"]) else { throw APError("The PSB's size changed since it was renamed; not renaming it back.") }
        if AP.exists(dest) { throw APError("A file named \(AP.base(dest)) already exists there; nothing was renamed.") }
        journal(it, "rollback", "begin", ["to": dest] as J)
        _ = try services.renameFile(cur, AP.base(dest))
        journal(it, "rollback", "done", ["renamed_back": dest] as J)
        services.foldersChanged([AP.dir(dest)])
        return ["restored_path": dest, "complete": true, "note": "The PSB has its original name again."]
    }

    private func rollbackElvis(_ it: J) throws -> J {
        guard let c = elvisFn() else { throw APError("Elvis isn't reachable.") }
        let om = it["orig_meta"] as? J ?? [:]
        let fn = om["field_names"] as? J ?? [:]
        c.allowedFields = Set(fn.values.map { AP.str($0) }.filter { !$0.isEmpty })
        let orig = om["fields"] as? J ?? [:]
        let boolf = AP.strs(settings["elvis_bool_fields"])
        let keys = APElvis.fieldKeys.filter { !AP.str(fn[$0]).isEmpty && orig[$0] != nil }
        let flist = fn.values.map { AP.str($0) }.filter { !$0.isEmpty }.joined(separator: ",")
        var md = APElvis.meta(try c.getAsset(AP.str(it["elvis_id"]), fields: flist))
        var restore = J()
        for k in keys {
            let back: Any = AP.isNull(orig[k]) ? "" : orig[k]!
            if !APElvis.sameValue(APElvis.val(md[AP.str(fn[k])]), back) { restore[AP.str(fn[k])] = APElvis.coerce(k, back, boolf) }
        }
        for (f, v) in restore { try? c.updateMetadata(AP.str(it["elvis_id"]), [f: v]) }
        md = APElvis.meta(try c.getAsset(AP.str(it["elvis_id"]), fields: flist))
        let bad = restore.keys.filter { !APElvis.sameValue(APElvis.val(md[$0]), restore[$0]) }
        var complete = true, note = "Elvis fields restored."
        if !bad.isEmpty { complete = false; note = "Elvis did not take back: \(bad.sorted().joined(separator: ", "))" }
        else if APElvis.sval(md["filename"]) == AP.str(it["approved_name"]) {
            do { try c.renameAsset(AP.str(it["elvis_id"]), AP.str(it["original_name"])) } catch {
                complete = false; note = "Fields restored, but the original name couldn't be restored (\(error)); the asset keeps its approved name."
            }
        }
        return ["complete": complete, "note": note, "restored_path": AP.str(it["original_path"])]
    }
}

// MARK: - Approved's own checks of a written file (independent of PhotoLab's)

enum APVerify {
    /// The Special Instructions as read back equal the text (an IPTC copy cut at 256 bytes counts when the XMP is not read).
    static func sameInstructions(_ got: String, _ want: String) -> Bool {
        let g = got.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if g == want { return true }
        return want.utf8.count > 256 && !g.isEmpty && want.hasPrefix(g)
    }

    /// (ok, problems): rating 5 and the text read back, every other field as it was, the picture data as the backup's.
    static func check(_ path: String, kind: String, it: J, services: APServices) -> (Bool, [String]) {
        var problems: [String] = []
        let om = it["orig_meta"] as? J ?? [:]
        let only = om["only"] as? J ?? ["rating": true, "instructions": true]
        let before = om["record"] as? J ?? [:]
        guard let after = services.metaRead([path])[path] else { return (false, ["the written file's metadata could not be read back"]) }
        if AP.int(after["rating"]) != 5 { problems.append("rating is \(AP.str(after["rating"])), expected 5") }
        if AP.truthy(only["instructions"]) {
            if !sameInstructions(AP.str(after["instructions"]), AP.str(om["text"])) { problems.append("Special Instructions don't match") }
        } else if AP.str(after["instructions"]) != AP.str(before["instructions"]) {
            problems.append("the existing Special Instructions changed")
        }
        var changed: [String] = []
        for k in Set(before.keys).union(after.keys) where !["rating", "instructions", "colorClass"].contains(k) {
            if AP.str(before[k]) != AP.str(after[k]) { changed.append(k) }
        }
        if AP.str(before["colorClass"]) != AP.str(after["colorClass"]) { changed.append("colorClass") }
        if !changed.isEmpty { problems.append("other metadata changed: " + changed.sorted().prefix(8).joined(separator: ", ")) }
        let backup = AP.str(it["backup_path"])
        if kind == "pdf" {
            // the original (= the backup) must be an unchanged prefix of the written PDF
            if let size = AP.lstat(backup)?.size, let now = AP.lstat(path)?.size {
                if now < size { problems.append("the PDF is shorter than the original") }
                else if prefixHash(path, size) != AP.str(it["original_hash"]) { problems.append("the PDF's original part changed") }
            } else { problems.append("the backup or the PDF can't be read") }
        } else if let want = om["digest"] as? String {
            if pictureDigest(path, kind) != want { problems.append("the picture data differs from the original's") }
        }
        return (problems.isEmpty, problems)
    }

    static func prefixHash(_ path: String, _ n: Int64) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { h.closeFile() }
        var left = n
        var hasher = APSHA()
        while left > 0 {
            let d: Data = autoreleasepool { h.readData(ofLength: Int(min(left, 4 << 20))) }
            if d.isEmpty { return nil }
            hasher.update(d)
            left -= Int64(d.count)
        }
        return hasher.final()
    }

    /// SHA-256 of a picture's data without its metadata: JPEG - every segment except APP1 (EXIF / XMP), APP13 (IPTC)
    /// and comments, and the image data; PSD - the header and colour mode data and everything after the image
    /// resources (layers and the picture). nil for other types (PhotoLab's own check covers them).
    static func pictureDigest(_ path: String, _ kind: String) -> String? {
        if kind == "jpg" {
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { return nil }
            return jpegDigest([UInt8](d))
        }
        if kind == "psd" { return psdDigest(path) }
        return nil
    }

    static func jpegDigest(_ b: [UInt8]) -> String? {
            guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
            var h = APSHA()
            var i = 2
            while i + 4 <= b.count {
                guard b[i] == 0xFF else { return nil }
                let m = b[i + 1]
                if m == 0xFF { i += 1; continue }
                if m == 0xDA {                                  // start of scan: everything to the end is picture data
                    h.update(Data(b[i...]))
                    return h.final()
                }
                if m == 0xD9 || (m >= 0xD0 && m <= 0xD7) || m == 0x01 { i += 2; continue }
                let len = Int(b[i + 2]) << 8 | Int(b[i + 3])
                guard len >= 2, i + 2 + len <= b.count else { return nil }
                if !(m == 0xE1 || m == 0xED || m == 0xFE) { h.update(Data(b[i..<(i + 2 + len)])) }
                i += 2 + len
            }
            return nil
    }

    static func psdDigest(_ path: String) -> String? {
            guard let f = FileHandle(forReadingAtPath: path) else { return nil }
            defer { f.closeFile() }
            let head = [UInt8](f.readData(ofLength: 30))
            guard head.count == 30, head[0] == 0x38, head[1] == 0x42, head[2] == 0x50, head[3] == 0x53 else { return nil }
            func u32(_ a: [UInt8], _ o: Int) -> UInt64 { return UInt64(a[o]) << 24 | UInt64(a[o + 1]) << 16 | UInt64(a[o + 2]) << 8 | UInt64(a[o + 3]) }
            let cm = u32(head, 26)
            var h = APSHA()
            f.seek(toFileOffset: 0)
            h.update(f.readData(ofLength: Int(30 + cm)))
            let rlen = [UInt8](f.readData(ofLength: 4))
            guard rlen.count == 4 else { return nil }
            f.seek(toFileOffset: 30 + cm + 4 + u32(rlen, 0))
            while true {
                let d: Data = autoreleasepool { f.readData(ofLength: 4 << 20) }
                if d.isEmpty { break }
                h.update(d)
            }
            return h.final()
    }
}
