// APCollect.swift - Approved plugin: after approving, the files are collected (the app's collect.py and copyjob.py) -
// PSDs, PSBs and JPGs into a new Final Files folder, PDFs into their folder - then copied for the job folder and the
// transfer drive; and old backups are purged (purge.py). Through PhotoLab: a file on the same disk is MOVED (a plain
// rename that never replaces), others are COPIED (PhotoLab's checked copy, then compared by SHA-256 here). Nothing is
// ever replaced. "Delete the originals" and purging put the files in the Trash (the app deleted them).

import Foundation

final class APCollect {
    static let base = "Final Files"
    static let purgeEligible: Set<String> = ["approved", "rolled_back", "blocked"]
    let store: APStore
    let services: APServices
    let txn: APTxn

    init(store: APStore, services: APServices, txn: APTxn) { self.store = store; self.services = services; self.txn = txn }

    private func collections() -> [J] { return store.ordered("collections") }

    func approvedItems(_ sid: String, txnIDs: Set<String>?) -> [J] {
        var out: [J] = []
        for t in store.ordered("txns") where AP.str(t["session_id"]) == sid {
            if let ids = txnIDs, !ids.contains(AP.str(t["id"])) { continue }
            out += txn.items(AP.str(t["id"])).filter { AP.str($0["status"]) == "approved" }
        }
        return out
    }

    private func earlierFinal(_ path: String, current: String?) -> Bool {
        let rp = AP.realPath(path), cur = current.map { AP.realPath($0) }
        return collections().contains { c in
            let f = AP.realPath(AP.str(c["folder"]))
            return !f.isEmpty && f != cur && rp.hasPrefix(f + "/")
        }
    }

    static func badName(_ n: String) -> Bool {
        return n.isEmpty || n != AP.base(n) || n.contains("/") || n.contains(":") || n.hasPrefix(".") || AP.strip(n) != n || n.contains("\u{0}")
    }

    func folderOptions(_ parent: String) -> J {
        if parent.isEmpty { return ["parent": "", "ready": false, "base": "", "exists": false, "new_folder": ""] }
        let b = AP.join(parent, APCollect.base)
        let exists = AP.exists(b)
        var alt = b
        if exists {
            let day = AP.today()
            alt = AP.join(parent, "\(APCollect.base) \(day)")
            var n = 2
            while AP.exists(alt) { alt = AP.join(parent, "\(APCollect.base) \(day) (\(n))"); n += 1 }
        }
        return ["parent": parent, "ready": AP.isDir(parent), "base": b, "exists": exists, "new_folder": alt]
    }

    func plan(_ sid: String, parent: String, txnIDs: Set<String>?, pdfDir: String?, includePSB: Bool) -> J {
        let items = approvedItems(sid, txnIDs: txnIDs)
        let sisterPSB = Set(items.filter { AP.str($0["role"]) == "psd_sister" }.map { AP.str((($0["data"] as? J)?["psb"] as? J)?["name"]).lowercased() })
        let localNames = Set(items.filter { AP.str($0["role"]) != "elvis" }.map { AP.str($0["approved_name"]).lowercased() })
        var rows: [J] = []
        var seen: [String: Int] = [:]
        for it in items {
            var row: J
            let id = AP.str(it["id"]), name = AP.str(it["approved_name"])
            switch AP.str(it["role"]) {
            case "elvis":
                if localNames.contains(name.lowercased()) { continue }          // collected from the local copy
                let covered = sisterPSB.contains(AP.str(it["original_name"]).lowercased()), master = AP.str(it["file_type"]) == "psb"
                if covered && master && !includePSB {
                    rows.append(["item": id, "kind": "elvis_master", "name": name, "optional": true, "include": false, "size": it["size"] ?? NSNull(),
                                 "source": "Elvis: " + AP.str(it["approved_path"]), "note": "Elvis PSB master (the flat PSD twin is the local deliverable).", "action": "download"])
                    continue
                }
                row = ["item": id, "kind": master ? "elvis_master" : "elvis_download", "name": name, "size": it["size"] ?? NSNull(), "include": true,
                       "source": "Elvis: " + AP.str(it["approved_path"]), "elvis_id": AP.str(it["elvis_id"]), "optional": covered && master,
                       "note": "Downloaded through PhotoLab, checked, then placed."]
            case "psb_rename":
                row = ["item": id, "kind": "local", "name": name, "size": it["size"] ?? NSNull(), "include": includePSB, "optional": !includePSB,
                       "source": AP.str(it["approved_path"]), "hash": NSNull(),
                       "note": includePSB ? "PSB (renamed only; its flat PSD twin carries the metadata)." : "PSB master (renamed only). Its flat PSD twin is the deliverable; tick to collect the PSB too."]
            default:
                let sister = AP.str(it["role"]) == "psd_sister"
                row = ["item": id, "kind": sister ? "sister" : "local", "name": name, "size": it["approved_size"] ?? it["size"] ?? NSNull(), "include": true,
                       "source": AP.str(it["approved_path"]), "hash": it["approved_hash"] ?? NSNull(),
                       "note": sister ? "Flat PSD twin of \(AP.str((((it["data"] as? J)?["psb"]) as? J)?["name"]))" : ""]
            }
            if let p = pdfDir, !p.isEmpty, AP.str(it["file_type"]) == "pdf" { row["dest_dir"] = p }
            if !AP.truthy(row["include"]) { rows.append(row); continue }
            let key = (AP.str(row["dest_dir"]) + "|" + name).lowercased()
            if let pi = seen[key] {
                if !AP.str(row["hash"]).isEmpty && AP.str(row["hash"]) == AP.str(rows[pi]["hash"]) {
                    row["include"] = false
                    row["note"] = "Identical to another approved copy with this name; collected once."
                } else {
                    row["conflict"] = true; rows[pi]["conflict"] = true
                    row["note"] = "Same file name as another approved asset but different content. Both are kept; nothing is replaced."
                }
            } else { seen[key] = rows.count }
            rows.append(row)
        }
        for i in rows.indices {
            let k = AP.str(rows[i]["kind"])
            if k == "local" || k == "sister" {
                let target = AP.str(rows[i]["dest_dir"]).isEmpty ? parent : AP.str(rows[i]["dest_dir"])
                var same = !target.isEmpty && AP.exists(AP.str(rows[i]["source"])) && AP.sameVolume(AP.str(rows[i]["source"]), target)
                if earlierFinal(AP.str(rows[i]["source"]), current: nil) {
                    same = false
                    rows[i]["note"] = AP.strip(AP.str(rows[i]["note"]) + " Already in an earlier Final Files folder: copied, that folder is left as it is.")
                    rows[i]["earlier_final"] = true
                }
                rows[i]["action"] = target.isEmpty ? "pending" : (same ? "move" : "copy")
            } else { rows[i]["action"] = "download" }
        }
        return ["folder": folderOptions(parent), "rows": rows, "approved_count": items.count]
    }

    func run(_ sid: String, parent: String, mode: String, rows: [J], job: APJob, collectionID: String?, deleteOriginals: J) throws -> J {
        var folder: String
        var cid = collectionID ?? ""
        if let c = collectionID.flatMap({ store.get("collections", $0) }) {
            folder = AP.str(c["folder"])
        } else {
            guard !parent.isEmpty, AP.isDir(parent) else { throw APError("Choose the folder the Final Files folder should be created in.") }
            let o = folderOptions(parent)
            folder = mode == "new" ? AP.str(o["new_folder"]) : AP.str(o["base"])
            if mode == "new" && AP.exists(folder) { throw APError("That folder already exists.") }
            try services.makeFolders([folder])
            cid = AP.newID("C")
            store.put("collections", cid, ["id": cid, "session_id": sid, "ts": AP.now(), "folder": folder, "state": "running", "summary": J()])
            store.flush()
        }
        let todo = rows.filter { AP.truthy($0["include"]) && !AP.truthy($0["skip"]) }
        job.plan(files: todo.count, bytes: todo.filter { AP.str($0["action"]) != "move" }.reduce(Int64(0)) { $0 + (AP.i64($1["size"]) ?? 0) })
        job.diag("Destination: \(folder)")
        var results: [J] = []
        for (i, r) in todo.enumerated() {
            if job.cancelled { break }
            job.msg("Collecting \(AP.str(r["name"]))", Double(i) / Double(max(1, todo.count)))
            job.beginFile(AP.str(r["name"]), AP.i64(r["size"]) ?? 0)
            let res = one(cid, folder, r, job: job, deleteOriginals: deleteOriginals)
            job.endFile(ok: ["done", "present"].contains(AP.str(res["state"])), note: AP.str(res["error"]).isEmpty ? AP.str(res["action"]) : AP.str(res["error"]))
            results.append(res)
        }
        let ok = results.filter { ["done", "present"].contains(AP.str($0["state"])) }
        var summary: J = ["approved": rows.count, "collected": ok.count,
                          "downloaded": ok.filter { ["elvis_download", "elvis_master"].contains(AP.str($0["kind"])) }.count,
                          "copied_local": ok.filter { ["local", "sister"].contains(AP.str($0["kind"])) && AP.str($0["action"]) == "copy" }.count,
                          "moved": ok.filter { AP.str($0["action"]) == "move" }.count,
                          "originals_removed": ok.filter { AP.truthy($0["original_removed"]) }.count,
                          "psb_sisters": ok.filter { AP.str($0["kind"]) == "sister" }.count,
                          "failed": results.filter { ["failed", "unavailable"].contains(AP.str($0["state"])) }.count,
                          "conflicts": results.filter { AP.str($0["state"]) == "conflict" }.count]
        summary["folder"] = folder
        if var c = store.get("collections", cid) {
            c["state"] = results.allSatisfy({ ["done", "present"].contains(AP.str($0["state"])) }) ? "done" : "attention"
            c["summary"] = summary
            store.put("collections", cid, c)
        }
        services.foldersChanged([folder] + results.compactMap { r in AP.str(r["source"]).hasPrefix("/") ? AP.dir(AP.str(r["source"])) : nil })
        store.flush()
        job.msg("Done", 1)
        return ["collection_id": cid, "folder": folder, "results": results, "summary": summary]
    }

    private func relocate(_ it0: J, _ to: String, _ extra: J) {
        guard var it = txn.item(AP.str(it0["id"])) else { return }
        var d = it["data"] as? J ?? [:]
        if AP.str(d["origin_dir"]).isEmpty { d["origin_dir"] = AP.dir(AP.str(it["approved_path"])) }
        for (k, v) in extra { d[k] = v }
        it["data"] = d
        it["approved_path"] = to
        txn.save(it)
        txn.journal(it, "relocate", "done", ["to": to] as J)
    }

    private func wantsDelete(_ opt: J, _ it: J) -> Bool {
        return AP.truthy(opt[AP.str(it["file_type"]) == "pdf" ? "pdf" : "other"])
    }

    private func one(_ cid: String, _ folder0: String, _ r: J, job: APJob, deleteOriginals: J) -> J {
        let folder = AP.str(r["dest_dir"]).isEmpty ? folder0 : AP.str(r["dest_dir"])
        let destName = AP.str(r["name"])
        let dest = AP.join(folder, destName)
        let kind = AP.str(r["kind"]), local = kind == "local" || kind == "sister"
        var res: J = ["item": AP.str(r["item"]), "name": AP.str(r["name"]), "dest_name": destName, "kind": kind, "dest": dest, "state": "queued",
                      "error": NSNull(), "source": AP.str(r["source"]), "action": AP.str(r["action"]), "original_removed": false]
        func finish(_ state: String, _ error: String? = nil, _ sh: String? = nil, _ dh: String? = nil) -> J {
            res["state"] = state; res["error"] = AP.orNull(error); res["src_hash"] = AP.orNull(sh); res["dst_hash"] = AP.orNull(dh)
            store.audit("collection_item", ["collection_id": cid, "folder": folder0, "source": AP.str(r["source"]), "dest": dest, "kind": kind,
                                            "size": r["size"] ?? NSNull(), "src_hash": AP.orNull(sh), "dst_hash": AP.orNull(dh), "state": state,
                                            "error": AP.orNull(error), "action": AP.str(res["action"]), "original_removed": res["original_removed"] ?? false])
            return res
        }
        if APCollect.badName(destName) { return finish("failed", "The name \(destName) isn't a plain file name; nothing was done.") }
        guard let it = txn.item(AP.str(r["item"])) else { return finish("failed", "Unknown approval item.") }
        var src: String
        if local {
            src = AP.str(it["approved_path"])
            if !AP.isFile(src) { return finish("unavailable", "Source isn't available (volume disconnected?). Reconnect it and retry.") }
        } else {
            // Elvis: downloaded by PhotoLab straight into the folder (a free name if taken), then checked.
            guard let c = txn.elvisFn() else { return finish("unavailable", "Elvis isn't reachable. Retry when it is.") }
            do {
                let hit = try c.getAsset(AP.str(it["elvis_id"]))
                if APElvis.hitName(hit) != AP.str(it["approved_name"]) {
                    return finish("failed", "The Elvis asset isn't named \(AP.str(it["approved_name"])) any more; not collecting the wrong asset.")
                }
                if AP.exists(dest) { return finish("conflict", "A file named \(destName) is already in the folder. Nothing was overwritten.") }
                let size = AP.i64(APElvis.normalize(hit)["size"])
                let url = try c.absolute(AP.str(hit["originalUrl"]))
                res["action"] = "download"
                job.msg("Downloading \(AP.str(it["approved_name"])) from Elvis")
                let got = try services.download(url, headers: c.downloadHeaders(url), folder: folder, name: destName, size: size,
                                                progress: { d, t in job.progress(d, t, "Downloading") }, cancelled: { job.cancelled })
                res["dest"] = got
                let h = AP.sha256(got, progress: { d, t in job.progress(d, t, "Checksum") }, cancelled: { job.cancelled })
                return finish("done", nil, h, h)
            } catch {
                return finish("failed", "\(error)")
            }
        }
        let srcHash = AP.sha256(src, progress: { d, t in job.progress(d, t, "Checksum") }, cancelled: { job.cancelled })
        guard let sh = srcHash else { return finish("failed", "The approved file can't be read.") }
        if !AP.str(it["approved_hash"]).isEmpty && AP.str(it["approved_hash"]) != sh {
            return finish("failed", "The approved file changed since it was approved (checksum differs); not collected.", sh)
        }
        if src == dest { res["action"] = "present"; return finish("present", nil, sh, sh) }
        if AP.exists(dest) {
            if AP.isFile(dest) && AP.sha256(dest) == sh { res["action"] = "present"; return finish("present", nil, sh, sh) }
            return finish("conflict", "A different file named \(destName) is already in the folder. Nothing was overwritten.", sh)
        }
        let earlier = earlierFinal(src, current: folder0)
        do {
            if AP.sameVolume(src, folder) && !earlier {
                res["action"] = "move"
                job.diag("  Moving (same volume) \(AP.base(src))")
                let to = try services.moveTo(src, folder: folder, name: destName)
                res["dest"] = to
                let got = AP.sha256(to, progress: { d, t in job.progress(d, t, "Verifying move") }, cancelled: { job.cancelled })
                if got != sh { return finish("failed", "After moving, the checksum differs from the original. The file is at \(to); check it.", sh, got) }
                relocate(it, to, ["moved_from": src])
                return finish("done", nil, sh, got)
            }
            res["action"] = "copy"
            let r2 = services.copy([src], into: folder, conflict: "skip", progress: { d, t in job.progress(d, t, "Copying") }, cancelled: { job.cancelled })
            guard let to = ((r2["done"] as? [J])?.first).map({ AP.str($0["to"]) }), !to.isEmpty else {
                let why = AP.str(((r2["failed"] as? [J])?.first)?["why"])
                return finish("failed", why.isEmpty ? "The copy wasn't made." : why, sh)
            }
            res["dest"] = to
            let got = AP.sha256(to, progress: { d, t in job.progress(d, t, "Verifying copy") }, cancelled: { job.cancelled })
            if got != sh { return finish("failed", "The copy doesn't match the original (checksum differs). Both were kept.", sh, got) }
            if wantsDelete(deleteOriginals, it) {
                if earlier {
                    res["remove_error"] = "Not removed: it is in an earlier Final Files folder, which is never changed."
                } else if AP.isNetwork(to) {
                    res["remove_error"] = "Not removed: the copy is on a network share, where the check can't be sure it is reading the server's copy. The original was kept."
                } else if AP.sha256(src) != sh || AP.sha256(to) != sh {
                    res["remove_error"] = "Not removed: the original or the copy changed while checking. Both were kept."
                } else if AP.str(it["backup_path"]).isEmpty || AP.sha256(AP.str(it["backup_path"])) != AP.str(it["original_hash"]) {
                    res["remove_error"] = "Not removed: Approved's verified backup of the original isn't there any more. The original was kept."
                } else {
                    let t = services.trash([src])
                    if AP.strs(t["done"]).contains(src) {
                        res["original_removed"] = true
                        relocate(it, to, ["original_trashed": src])
                        store.event("Original moved to the Trash after a verified copy: \(AP.base(src))", txn: AP.str(it["txn_id"]))
                        services.foldersChanged([AP.dir(src)])
                    } else {
                        res["remove_error"] = "Not removed: " + (AP.str(((t["failed"] as? [J])?.first)?["why"]).isEmpty ? "PhotoLab could not put it in the Trash" : AP.str(((t["failed"] as? [J])?.first)?["why"])) + ". The original was kept."
                    }
                }
            }
            return finish("done", nil, sh, got)
        } catch {
            return finish("failed", "\(error)", sh)
        }
    }

    // MARK: copies for the job folder and the transfer drive

    func copyFiles(_ sid: String, sources: [String], sub: String, targets: J, job: APJob) -> J {
        var steps: [(String, String, String)] = []
        for key in ["job", "drive"] where !AP.str(targets[key]).isEmpty {
            for s in sources { steps.append((key, s, AP.join(AP.join(AP.str(targets[key]), sub), AP.base(s)))) }
        }
        var results: [String: J] = [:]
        for k in ["job", "drive"] {
            results[k] = ["key": k, "folder": AP.str(targets[k]).isEmpty ? NSNull() as Any : AP.join(AP.str(targets[k]), sub) as Any,
                          "copied": 0, "present": 0, "conflicts": 0, "failed": 0, "items": [J]()]
        }
        job.plan(files: steps.count, bytes: steps.reduce(Int64(0)) { $0 + (AP.lstat($1.1)?.size ?? 0) })
        for (i, s) in steps.enumerated() {
            if job.cancelled { break }
            let (key, src, dest) = s
            job.msg("Copying \(AP.base(src)) to the \(key == "job" ? "job folder" : "transfer drive")", Double(i) / Double(max(1, steps.count)))
            var r = results[key]!
            var itm: J = ["file": AP.base(src), "dest": dest, "state": "done", "error": NSNull()]
            job.beginFile(AP.base(src), AP.lstat(src)?.size ?? 0)
            if AP.exists(dest) {
                job.progress(0, 1, "Checksum")
                if AP.isFile(dest) && AP.sha256(dest) == AP.sha256(src) { itm["state"] = "present"; r["present"] = (AP.int(r["present"]) ?? 0) + 1 }
                else { itm["state"] = "conflict"; itm["error"] = "A different file with this name is already there. Nothing was overwritten."; r["conflicts"] = (AP.int(r["conflicts"]) ?? 0) + 1 }
            } else {
                do {
                    try services.makeFolders([AP.dir(dest)])
                    let c = services.copy([src], into: AP.dir(dest), conflict: "skip", progress: { d, t in job.progress(d, t, "Copying") }, cancelled: { job.cancelled })
                    let to = ((c["done"] as? [J])?.first).map { AP.str($0["to"]) } ?? ""
                    if to.isEmpty { throw APError(AP.str(((c["failed"] as? [J])?.first)?["why"]).isEmpty ? "The copy wasn't made." : AP.str(((c["failed"] as? [J])?.first)?["why"])) }
                    if AP.sha256(to) != AP.sha256(src) { throw APError("The copy doesn't match the original (checksum differs).") }
                    r["copied"] = (AP.int(r["copied"]) ?? 0) + 1
                } catch {
                    itm["state"] = "failed"; itm["error"] = "\(error)"; r["failed"] = (AP.int(r["failed"]) ?? 0) + 1
                }
            }
            job.endFile(ok: ["done", "present"].contains(AP.str(itm["state"])), note: AP.str(itm["error"]).isEmpty ? AP.str(itm["state"]) : AP.str(itm["error"]))
            var list = r["items"] as? [J] ?? []; list.append(itm); r["items"] = list
            results[key] = r
        }
        let ok = results.values.allSatisfy { (AP.int($0["failed"]) ?? 0) == 0 && (AP.int($0["conflicts"]) ?? 0) == 0 }
        store.audit("copy_run", ["session_id": sid, "state": ok ? "done" : "attention", "summary": AP.json(results)])
        store.event("Copied to job folder / transfer drive")
        services.foldersChanged(["job", "drive"].compactMap { results[$0]?["folder"] as? String })
        return ["results": ["job", "drive"].compactMap { k in (results[k]?["folder"] is String) ? results[k] : nil }, "ok": ok]
    }

    // MARK: purge old backups (to the Trash)

    private func backupRows() -> [J] {
        let root = AP.realPath(txn.backupRoot())
        var out: [J] = []
        let sessions = store.table("sessions")
        for t in store.ordered("txns") {
            let sid = AP.str(t["session_id"])
            let sname = AP.str((sessions[sid] as? J)?["name"])
            for it in txn.items(AP.str(t["id"])) {
                let bp = AP.str(it["backup_path"])
                guard !bp.isEmpty, AP.str((it["data"] as? J)?["backup_purged"]).isEmpty, let st = AP.lstat(bp), st.isFile else { continue }
                var why: String? = nil
                if !APCollect.purgeEligible.contains(AP.str(it["status"])) { why = "not finished (\(AP.str(it["status"])))" }
                else if !AP.realPath(bp).hasPrefix(root + "/") { why = "outside the current backup folder" }
                let created = AP.parseTime(AP.str(t["created"])) ?? Date()
                out.append(["item": AP.str(it["id"]), "txn": AP.str(t["id"]), "session_id": sid, "session": sname.isEmpty ? sid : sname,
                            "created": AP.str(t["created"]), "age_days": Date().timeIntervalSince(created) / 86400, "name": AP.str(it["original_name"]),
                            "path": bp, "size": NSNumber(value: st.size), "status": AP.str(it["status"]), "eligible": why == nil, "why_not": AP.orNull(why)])
            }
        }
        return out
    }

    func purgeSummary(_ days: Double?) -> J {
        var sessions: [String: J] = [:]
        var order: [String] = []
        for r in backupRows() {
            let sid = AP.str(r["session_id"])
            var s = sessions[sid] ?? ["session_id": sid, "name": AP.str(r["session"]), "created": AP.str(r["created"]), "files": 0, "bytes": Int64(0),
                                      "eligible_files": 0, "eligible_bytes": Int64(0), "old_files": 0, "old_bytes": Int64(0), "kept_in_progress": 0]
            if sessions[sid] == nil { order.append(sid) }
            let size = AP.i64(r["size"]) ?? 0
            s["files"] = (AP.int(s["files"]) ?? 0) + 1; s["bytes"] = (AP.i64(s["bytes"]) ?? 0) + size
            if AP.truthy(r["eligible"]) {
                s["eligible_files"] = (AP.int(s["eligible_files"]) ?? 0) + 1; s["eligible_bytes"] = (AP.i64(s["eligible_bytes"]) ?? 0) + size
                if let d = days, (AP.dbl(r["age_days"]) ?? 0) >= d { s["old_files"] = (AP.int(s["old_files"]) ?? 0) + 1; s["old_bytes"] = (AP.i64(s["old_bytes"]) ?? 0) + size }
            } else { s["kept_in_progress"] = (AP.int(s["kept_in_progress"]) ?? 0) + 1 }
            sessions[sid] = s
        }
        let rows = order.compactMap { sessions[$0] }
        func sum(_ k: String) -> Int64 { return rows.reduce(Int64(0)) { $0 + (AP.i64($1[k]) ?? 0) } }
        return ["sessions": rows, "old_files": sum("old_files"), "old_bytes": sum("old_bytes"), "eligible_files": sum("eligible_files"),
                "eligible_bytes": sum("eligible_bytes"), "total_files": sum("files"), "total_bytes": sum("bytes"), "backup_root": txn.backupRoot()]
    }

    func purge(job: APJob, days: Double?, sessionIDs: [String]?) throws -> J {
        if days == nil && (sessionIDs ?? []).isEmpty { throw APError("Choose what to purge.") }
        var pick: [J] = []
        for r in backupRows() where AP.truthy(r["eligible"]) {
            if let ids = sessionIDs { if ids.contains(AP.str(r["session_id"])) { pick.append(r) } }
            else if let d = days, (AP.dbl(r["age_days"]) ?? 0) >= d { pick.append(r) }
        }
        job.plan(files: pick.count, bytes: pick.reduce(Int64(0)) { $0 + (AP.i64($1["size"]) ?? 0) })
        var removed = 0, freed: Int64 = 0
        var errors: [J] = []
        let root = AP.realPath(txn.backupRoot())
        for (i, r) in pick.enumerated() {
            if job.cancelled { break }
            job.msg("Purging \(AP.str(r["name"]))", Double(i) / Double(max(1, pick.count)))
            let n = AP.i64(r["size"]) ?? 0
            job.beginFile(AP.str(r["name"]), n)
            guard var it = txn.item(AP.str(r["item"])), APCollect.purgeEligible.contains(AP.str(it["status"])) else {
                errors.append(["name": AP.str(r["name"]), "error": "no longer eligible"]); job.endFile(ok: false); continue
            }
            let bp = AP.str(it["backup_path"])
            // only a regular file inside the backup folder, still exactly the backup Approved made
            guard AP.lstat(bp)?.isFile == true, AP.realPath(bp).hasPrefix(root + "/"), AP.sha256(bp) == AP.str(it["backup_hash"]) else {
                errors.append(["name": AP.str(r["name"]), "error": "the file isn't the backup Approved made (checksum or place differs); kept"]); job.endFile(ok: false); continue
            }
            let t = services.trash([bp])
            if AP.strs(t["done"]).contains(bp) {
                var d = it["data"] as? J ?? [:]; d["backup_purged"] = AP.now(); it["data"] = d
                txn.save(it)
                txn.journal(it, "backup_purged", "done", ["bytes": NSNumber(value: n)] as J)
                removed += 1; freed += n
                job.progress(n, n, "Copying")
                job.endFile(ok: true)
            } else {
                errors.append(["name": AP.str(r["name"]), "error": AP.str(((t["failed"] as? [J])?.first)?["why"]).isEmpty ? "PhotoLab could not put it in the Trash" : AP.str(((t["failed"] as? [J])?.first)?["why"])])
                job.endFile(ok: false)
            }
        }
        store.event("Backup purge finished: \(removed) file(s) to the Trash, \(AP.humanBytes(freed)), \(errors.count) problem(s)")
        store.flush()
        job.msg("Done", 1)
        return ["removed": removed, "freed": NSNumber(value: freed), "errors": errors]
    }
}
