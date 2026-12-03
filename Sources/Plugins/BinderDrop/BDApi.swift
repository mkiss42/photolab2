// BDApi.swift - BinderDrop plugin: the binder actions and the page's commands (/api/...), as BinderDrop
// 1.4.3's server.py answers them. The window passes each /api/ call of the page here.

import Foundation

extension BDCore {
    // MARK: Start fresh

    func purge() -> J {
        taskLock.lock(); defer { taskLock.unlock() }
        let busyN = st.records.filter { ["queued", "working"].contains($0.s("status")) }.count
            + st.combines.filter { ["queued", "working"].contains($0.s("status")) }.count
        if busyN > 0 { return ["error": "Wait until the pages being made are finished (\(busyN) to go), then start fresh."] }
        let cur = findBinder(st.currentBinder)
        if let c = cur, c.s("status") == "editing" { return ["error": "\(c.s("name")) is open in InDesign for editing. Resume Building first, then start fresh."] }
        var closed = ""
        if let c = cur, c.s("status") == "open", env.exists(c.s("indd")) {
            let res = binderActionLocked("close", ["binder": c.s("id"), "combine": false])
            busy = ""
            if res["error"] != nil || BD.truthy(res["busy"]) {
                return ["error": "Couldn't close \(c.s("name")) first: \(res["error"].map { BD.str($0) } ?? "it's busy in InDesign")"]
            }
            closed = c.s("name")
        }
        let watch = st.set("watch_folder")
        let base = !watch.isEmpty && BD.isDir(watch) ? scan(watch) : [:]
        let n = st.records.count, nb = st.binders.count
        st.clearAll()
        st["sequence"] = [Any]()
        st["seen"] = J()
        st["baseline"] = base
        st.currentBinder = ""; st.filling = ""
        clearLog()
        env.thumbsChanged([])
        save()
        log("Started fresh: forgot \(n) page\(n == 1 ? "" : "s") and \(nb) binder\(nb == 1 ? "" : "s")\(closed.isEmpty ? "" : " (\(closed) saved and closed first)"). Files in the output folder were left as they are.")
        return ["ok": true, "pages": n, "binders": nb, "closed": closed]
    }

    // MARK: Binder actions

    func binderAction(_ op: String, _ body: J) -> J {
        if BD.str(body["binder"]) == BDCore.instantID {
            // 1.5.0: the Instant Binder draft (no InDesign until Generate)
            switch op {
            case "delete": return instantRemove((body["ids"] as? [Any] ?? []).map { BD.str($0) })
            case "reorder": return instantReorder((body["ids"] as? [Any] ?? []).map { BD.str($0) })
            default: return ["error": "Generate the Instant Binder first"]
            }
        }
        taskLock.lock(); defer { taskLock.unlock() }
        return binderActionLocked(op, body)
    }

    func binderActionLocked(_ op: String, _ body: J) -> J {
        let bid = BD.truthy(body["binder"]) ? BD.str(body["binder"]) : st.currentBinder
        guard let b = findBinder(bid) else { return ["error": "No binder to work on"] }
        let force = BD.truthy(body["force"])
        defer { busy = "" }
        do {
            switch op {
            case "edit":
                if b.s("status") != "open" { return ["error": "\(b.s("name")) isn't being built right now"] }
                if !env.exists(b.s("indd")) { return ["error": "\(b.s("name")) has no pages yet"] }
                busy = "Opening \(b.s("name")) in InDesign"
                // alpha.70: straight to the page selected in BinderDrop; the pages' prints are kept, so the
                // ones changed in InDesign are known when the binder comes back.
                let page = BD.str(body["page"])
                let res = try runIndesign(["action": "binder_edit", "path": b.s("indd"), "page_id": page.isEmpty ? NSNull() : page])
                applyBinderResult(b, res)
                b["edit_prints"] = BDCore.hashedPrints(res["prints"])
                b["status"] = "editing"
                b["edit_started"] = Date().timeIntervalSince1970
                forgetEditWatch(b.s("id"))
                save()
                env.indesignForward()
                log("\(b.s("name")) opened in InDesign for editing; new pages wait until you resume building")
                return ["ok": true]
            case "resume":
                if b.s("status") != "editing" { return ["ok": true] }
                if updating.isEmpty { updating = "Updating \(b.s("name")) from InDesign\u{2026}" }
                defer { updating = "" }
                busy = "Reading \(b.s("name")) back from InDesign"
                let res = try runIndesign(["action": "binder_sync", "path": b.s("indd"), "force": force])
                b["status"] = "open"
                applyBinderResult(b, res)
                save()
                try exportChangedPages(b, res, force: force)      // alpha.70: only the pages changed there
                save()
                log("Resumed building \(b.s("name")) (\(b.strings("pages").count) pages)")
                put("pending", b.s("id"))
                return ["ok": true, "pages": b.strings("pages").count]
            case "close":
                if b.s("status") == "closed" { return ["ok": true] }
                var makePDF: Bool
                if let c = body["combine"], !(c is NSNull) { makePDF = BD.truthy(c) } else { makePDF = st.set("close_combine") == "always" }
                if b.s("status") == "editing" {
                    busy = "Reading \(b.s("name")) back from InDesign"
                    let res = try runIndesign(["action": "binder_sync", "path": b.s("indd"), "force": force])
                    applyBinderResult(b, res)
                    b["status"] = "open"
                    try exportChangedPages(b, res, force: force)
                }
                if env.exists(b.s("indd")) {
                    busy = "Closing \(b.s("name"))"
                    try doPending(b, force: force)
                    if makePDF {
                        // alpha.70 (user): the pages' latest PDFs put together in BinderDrop's order, no InDesign export.
                        try makeCombined(b, force: force, closeAfter: true)
                    } else {
                        try runIndesign(["action": "binder_close", "path": b.s("indd"), "force": force])
                    }
                } else {
                    makePDF = false
                }
                b["status"] = "closed"; b["closed"] = BD.nowISO()
                if st.currentBinder == b.s("id") { st.currentBinder = "" }
                if st.set("after_close") == "pause" && st.watching { st.watching = false; log("Watching paused after closing the binder") }
                save()
                log("Closed binder \(b.s("name")) (\(b.strings("pages").count) pages)\(makePDF ? ", combined PDF made" : "")")
                notify("BinderDrop", "Binder closed: \(b.s("name"))")
                return ["ok": true]
            case "combined":
                if b.s("status") == "editing" { return ["error": "Resume building first; \(b.s("name")) is open for editing"] }
                let pdf = try makeCombined(b, force: force, closeAfter: b.s("status") == "closed")
                save()
                log("Combined PDF of \(b.s("name")) made (\(b.strings("pages").count) pages)")
                return ["ok": true, "pdf": pdf]
            case "continue":
                if let cur = currentBinder(), cur.s("id") != b.s("id") { return ["error": "Close \(cur.s("name")) first"] }
                b["status"] = "open"; b["closed"] = ""
                st.currentBinder = b.s("id")
                save()
                log("Building \(b.s("name")) again")
                return ["ok": true]
            case "update":
                put("pending", b.s("id"))
                return ["ok": true]
            case "delete":
                // alpha.75 (user): pages deleted in the Editing tab; their PDFs go to z_Trash (applyBinderResult)
                if b.s("status") == "editing" { return ["error": "\(b.s("name")) is open in InDesign for editing - delete the page there"] }
                let ids = (body["ids"] as? [Any] ?? []).compactMap { $0 as? String }.filter { b.strings("pages").contains($0) }
                if ids.isEmpty { return ["error": "No such page in \(b.s("name"))"] }
                busy = "Deleting \(ids.count) page(s) from \(b.s("name"))"
                let res = try runIndesign(["action": "binder_delete", "path": b.s("indd"), "ids": ids, "force": force,
                                           "close_after": b.s("status") == "closed" && b.s("combined").isEmpty], timeout: 900)
                applyBinderResult(b, res)
                let had = !b.s("combined").isEmpty
                if had { try makeCombined(b, force: force, closeAfter: b.s("status") == "closed") }
                save()
                log("\(ids.count) page(s) deleted from \(b.s("name"))\(had ? "; its combined PDF made again" : "")")
                return ["ok": true]
            case "reorder":
                if b.s("status") == "editing" { return ["error": "\(b.s("name")) is open in InDesign for editing"] }
                let ids = (body["ids"] as? [Any] ?? []).compactMap { $0 as? String }
                busy = "Putting \(b.s("name")) in the new order"
                let res = try runIndesign(["action": "binder_reorder", "path": b.s("indd"), "ids": ids, "pdf": "", "idml": "",
                                           "preset": st.set("preset"), "force": force, "close_after": b.s("status") == "closed" && b.s("combined").isEmpty], timeout: 3600)
                applyBinderResult(b, res)
                let had = !b.s("combined").isEmpty
                if had { try makeCombined(b, force: force, closeAfter: b.s("status") == "closed") }
                save()
                log("New page order applied to \(b.s("name"))\(had ? " and its combined PDF made again" : "")")
                return ["ok": true]
            default:
                return ["error": "Unknown binder action"]
            }
        } catch let e as BDError {
            if e.code == "BUSY" { return ["busy": true, "error": "\(b.s("name")) is still open in InDesign."] }
            b["error"] = e.message
            log("\(b.s("name")): \(e.message)", "error")
            return ["error": e.message]
        } catch {
            return ["error": "\(error)"]
        }
    }

    // MARK: What the page shows

    static func mtime(_ p: String) -> Int {
        return Int(((try? FileManager.default.attributesOfItem(atPath: p))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
    }

    func photoItem(_ r: D, _ pend: Bool = false) -> J {
        let v = "\(r.i("rev"))-\(!r.s("pdf").isEmpty && env.exists(r.s("pdf")) ? BDCore.mtime(r.s("pdf")) : 0)"
        return ["id": r.s("id"), "kind": "photo", "label": r.s("stem") + BDNames.revSuffix(r.i("rev")), "shot": BDNames.shot(r.s("stem")),
                "name": r.s("name"), "caption": r.s("caption"), "rev": r.i("rev"), "orientation": r.s("orientation"),
                "added": r.s("added"), "status": r.s("status"), "pending": pend, "thumb": "/thumb/\(r.s("id"))?v=\(v)"]
    }

    func groupItem(_ g: D, _ pend: Bool = false) -> J {
        let v = "\(g.i("rev"))-\(!g.s("pdf").isEmpty && env.exists(g.s("pdf")) ? BDCore.mtime(g.s("pdf")) : 0)-\(g.strings("slots").map { String($0.prefix(2)) }.joined())\(g.s("side"))"
        let photos: [J] = groupPhotos(g).map { r in
            let sh = BDNames.shot(r.s("stem"))
            return ["id": r.s("id"), "name": r.s("name"), "orientation": r.s("orientation"), "shot": sh.isEmpty ? r.s("stem") : sh,
                    "img": "/photo/\(r.s("id"))?v=\(r.i("rev"))-\(env.exists(r.s("source")) ? BDCore.mtime(r.s("source")) : 0)"]
        }
        let made = g["made_from"] as? [J] ?? []
        return ["id": g.s("id"), "kind": "group", "layout": g.s("layout"), "side": g.s("side"), "slots": g.strings("slots"),
                "members": g.strings("members"), "photos": photos, "label": g.s("base") + BDNames.revSuffix(g.i("rev")),
                "caption": g.s("caption"), "rev": g.i("rev"), "added": g.s("added"), "status": g.s("status"), "name": g.s("base"),
                "pending": pend, "thumb": "/thumb/\(g.s("id"))?v=\(v)",
                "undo": made.contains { BD.str($0["kind"]) == "group" } ? "pages" : (made.isEmpty ? "split" : "singles")]
    }

    func sourceDoc(_ rIn: D) -> String {
        var r = rIn
        if !r.s("id").hasPrefix("g"), let g = findGroup(r.s("group")), !g.b("gone") { r = g }
        for k in ["indd", "idml"] { let p = r.s(k); if !p.isEmpty && env.exists(p) { return p } }
        return ""
    }

    func sequenceItems(_ bid: String) -> [J]? {
        var order: [String], pend: [String]
        if !bid.isEmpty {
            guard let b = findBinder(bid) else { return nil }
            order = b.strings("pages")
            pend = st.records.filter { $0.s("binder") == bid && $0.s("binder_pending") == "add" && $0.s("group").isEmpty && !order.contains($0.s("id")) }.map { $0.s("id") }
            pend += st.groups.filter { $0.s("binder") == bid && !$0.s("binder_pending").isEmpty && !$0.b("gone") && !order.contains($0.s("id")) }.map { $0.s("id") }
        } else {
            var pages: [D] = st.records.filter { $0.s("status") == "done" && !$0.b("hidden") && $0.s("group").isEmpty && !sourceDoc($0).isEmpty }
            pages += st.groups.filter { !$0.b("gone") && $0.s("binder").isEmpty && !$0.s("indd").isEmpty && env.exists($0.s("indd")) }
            var pos: [String: Int] = [:]
            for (i, id) in st.sequence.enumerated() { pos[id] = i }
            func nm(_ d: D) -> String { return (d.s("name").isEmpty ? d.s("base") : d.s("name")).lowercased() }
            pages.sort { a, b in
                let pa = pos[a.s("id")] ?? 1_000_000, pb = pos[b.s("id")] ?? 1_000_000
                return pa != pb ? pa < pb : nm(a) < nm(b)
            }
            order = pages.map { $0.s("id") }; pend = []
        }
        var items: [J] = []
        for pid in order + pend {
            if let g = findGroup(pid), !g.b("gone") { items.append(groupItem(g, pend.contains(pid))) }
            else if let r = find(pid) { items.append(photoItem(r, pend.contains(pid))) }
            else {
                let ep = findBinder(bid).map { pagePDF($0, pid) } ?? ""
                let v = !ep.isEmpty && env.exists(ep) ? "?v=\(BDCore.mtime(ep))-\(BD.base(ep).count)" : ""
                items.append(["id": pid, "kind": "extra", "label": "Added in InDesign", "thumb": "/thumb/" + pid + v])
            }
        }
        return items
    }

    func combinedName(_ recs: [D]) -> String {
        var names: [String: Int] = [:]
        for r in recs { names[BDNames.jobName(r.s("stem").isEmpty ? BD.splitext(r.s("name")).0 : r.s("stem")), default: 0] += 1 }
        var name = "", best = 0
        for k in names.keys.sorted() where names[k]! > best { name = k; best = names[k]! }
        return name.isEmpty ? "Combined_" + BD.now("yyyyMMdd_HHmm") : name
    }

    func publicState() -> J {
        let visible = st.records.filter { !$0.b("hidden") && !($0.b("instant") && $0.s("status") == "draft") }
        var recs: [J] = []
        for r in visible.suffix(1000) {
            var x = r.v
            x["suffix"] = BDNames.revSuffix(r.i("rev"))
            if let g = findGroup(r.s("group")), !g.b("gone") {
                x["page_pdf"] = g.s("pdf"); x["page_indd"] = g.s("indd")
                x["page_label"] = "\(g.s("layout") == "4up" ? "4-up" : "3-up") page \(g.s("base") + BDNames.revSuffix(g.i("rev")))"
                x["page_note"] = g.s("note")
            } else {
                x["page_pdf"] = r.s("pdf"); x["page_indd"] = r.s("indd"); x["page_label"] = ""; x["page_note"] = ""
            }
            recs.append(x)
        }
        var counts: [String: Int] = [:]
        for r in visible { counts[r.s("status"), default: 0] += 1 }
        let all = st.records
        let binders: [J] = st.binders.suffix(30).map { b in
            var x = b.v
            x["page_count"] = b.strings("pages").count
            x["pending"] = all.filter { $0.s("binder") == b.s("id") && !$0.s("binder_pending").isEmpty }.count
            x["exists"] = env.exists(b.s("indd"))
            return x
        }
        return ["version": BDState.version, "settings": st.settingsCopy(), "watching": st.watching, "busy": busy, "updating": updating,
                "binder_kind": instantOn ? "instant" : "live", "instant_count": instantPages().count,
                "instant_result": st["instant_result"] ?? NSNull(),
                "records": recs, "counts": counts, "presets": st["presets"] ?? [Any](), "indesign_version": BD.str(st["indesign_version"]),
                "log": recentLog, "combines": st.combines.suffix(20).map { $0.v }, "queue": queueSize, "dryrun": false,
                "binders": binders, "current_binder": currentBinder()?.s("id") ?? ""]
    }

    // MARK: The page's commands

    func api(_ path: String, _ bodyIn: J) -> J? {
        var body = bodyIn
        switch path {
        case "/api/state":
            return publicState()
        case "/api/settings":
            if let v = body["settle_seconds"] {
                guard let n = BD.int(v) else { return ["error": "Seconds must be a whole number from 2 to 300"] }
                body["settle_seconds"] = max(2, min(300, n))
            }
            if let m = body["mode"], !["binder", "single"].contains(BD.str(m)) { return ["error": "Unknown mode"] }
            if let l = body["page_layout"], !["single", "4up", "3up-left", "3up-right"].contains(BD.str(l)) { return ["error": "Unknown page layout"] }
            for (k, v) in body where BDState.defaultSettings[k] != nil { st.setSetting(k, v) }
            save()
            return ["ok": true]
        case "/api/start":
            if !BD.isDir(st.set("watch_folder")) { return ["error": "Choose a watch folder in Settings first"] }
            if st.set("output_folder").isEmpty { return ["error": "Choose an output folder in Settings first"] }
            if st.set("preset").isEmpty { return ["error": "Choose a PDF preset in Settings first"] }
            if !st.watching {
                let cur = scan(st.set("watch_folder"))
                let known = recordsByPath()
                var base: J = [:]
                if !BD.truthy(body["include_existing"]) { for (p, s) in cur where known[p] == nil { base[p] = s } }
                st["baseline"] = base
            }
            st.watching = true
            save()
            log("Watching \(st.set("watch_folder"))")
            return ["ok": true]
        case "/api/pause":
            st.watching = false
            save()
            log("Watching paused")
            return ["ok": true]
        case "/api/process-existing":
            var n = 0
            let known = recordsByPath()
            for (p, sig) in scan(st.set("watch_folder")).sorted(by: { $0.key < $1.key }) {
                if known[p] == nil && !BDCore.sigSame((st["seen"] as? J)?[p], sig) { enqueue(p, sig); n += 1 }
            }
            st["baseline"] = J()
            save()
            return ["ok": true, "count": n]
        case "/api/presets/refresh":
            do { try refreshPresets(); return ["ok": true] } catch {
                let m = (error as? BDError)?.message ?? "\(error)"
                log("InDesign connection failed: \(m)", "error")
                return ["error": m]
            }
        case "/api/presets/import":
            let f = BD.str(body["path"])
            if f.isEmpty { return ["ok": false] }
            if !f.lowercased().hasSuffix(".joboptions") { return ["error": "That is not a .joboptions file"] }
            do {
                let res = try runIndesign(["action": "import_preset", "preset_file": f, "guess_name": BD.splitext(BD.base(f)).0], timeout: 180)
                st["presets"] = res["presets"] ?? st["presets"]
                st.setSetting("preset", BD.str(res["preset"]))
                save()
                log("Imported PDF preset '\(BD.str(res["preset"]))'")
                return ["ok": true, "preset": BD.str(res["preset"])]
            } catch {
                let m = (error as? BDError)?.message ?? "\(error)"
                log("Preset import failed: \(m)", "error")
                return ["error": m]
            }
        case "/api/retry":
            let ids = (body["ids"] as? [Any] ?? []).map { BD.str($0) }
            for r in st.records where ids.contains(r.s("id")) && r.s("status") == "failed" {
                r["status"] = "queued"; r["error"] = ""
                put("make", r.s("id"))
            }
            save()
            return ["ok": true]
        case "/api/purge":
            return purge()
        case "/api/clear":
            var n = 0
            for r in st.records where ["done", "failed"].contains(r.s("status")) && !r.b("hidden") { r["hidden"] = true; n += 1 }
            st.setCombines(st.combines.filter { ["queued", "working"].contains($0.s("status")) })
            save()
            log("Cleared \(n) page\(n == 1 ? "" : "s") from the list")
            return ["ok": true, "count": n]
        case "/api/remove":
            let ids = Set((body["ids"] as? [Any] ?? []).map { BD.str($0) })
            for r in st.records where ids.contains(r.s("id")) && r.s("status") != "working" { r["hidden"] = true }
            save()
            return ["ok": true]
        case "/api/combine":
            let ids = (body["ids"] as? [Any] ?? []).map { BD.str($0) }
            var recs = st.records.filter { ids.contains($0.s("id")) && $0.s("status") == "done" && !sourceDoc($0).isEmpty }
            if recs.isEmpty { return ["error": "No finished pages selected"] }
            let order = BD.str(body["order"])
            if order == "added" {
                recs.sort { $0.s("added") < $1.s("added") }
            } else if order == "sequence" {
                var pos: [String: Int] = [:]
                for (i, id) in st.sequence.enumerated() { pos[id] = i }
                func key(_ r: D) -> Int { return pos[r.s("group").isEmpty ? r.s("id") : r.s("group")] ?? 1_000_000 }
                recs.sort { key($0) != key($1) ? key($0) < key($1) : $0.s("name").lowercased() < $1.s("name").lowercased() }
            } else {
                recs.sort { $0.s("name").lowercased() < $1.s("name").lowercased() }
            }
            var name = BD.sub("[/:]+", "-", BD.strip(BD.str(body["name"])))
            if name.isEmpty { name = combinedName(recs) }
            var files: [String] = []
            for r in recs { let f = sourceDoc(r); if !files.contains(f) { files.append(f) } }
            let c = D(["id": BD.newID(12), "name": name, "files": files, "status": "queued", "pdf": "", "indd": "", "idml": "",
                       "error": "", "pages": recs.count, "added": BD.nowISO()])
            st.addCombine(c)
            save()
            put("combine", c.s("id"))
            log("Combine queued: \(recs.count) pages -> \(name)")
            return ["ok": true]
        case "/api/sequence":
            if BD.str(body["binder"]) == BDCore.instantID { return ["items": instantItems()] }
            guard let items = sequenceItems(BD.str(body["binder"])) else { return ["error": "Binder not found"] }
            return ["items": items]
        case "/api/sequence/apply":
            if BD.str(body["binder"]) == BDCore.instantID {
                return instantReorder((body["ids"] as? [Any] ?? []).compactMap { $0 as? String })
            }
            if !BD.str(body["binder"]).isEmpty { return binderAction("reorder", body) }
            st.sequence = (body["ids"] as? [Any] ?? []).compactMap { $0 as? String }
            save()
            log("Page order saved for Combine")
            return ["ok": true]
        case "/api/reveal":
            let p = BD.str(body["path"])
            if !p.isEmpty && env.exists(p) { env.reveal(p) } else if BD.isDir(BD.dir(p)) { env.open(BD.dir(p)) }
            return ["ok": true]
        case "/api/open":
            let p = BD.str(body["path"])
            if !p.isEmpty && env.exists(p) { env.open(p) }
            return ["ok": true]
        case "/api/quit":
            save()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let s = self else { return }
                if let b = s.currentBinder(), b.s("status") == "open", s.env.exists(b.s("indd")) {
                    _ = try? s.runIndesign(["action": "binder_close", "path": b.s("indd")], timeout: 30)
                }
                s.env.quit()
            }
            return ["ok": true]
        case "/api/preview":
            let sample = BD.str(body["name"])
            var info = BDNames.captionInfo(sample, st.settingsCopy(), body)
            info["job"] = BDNames.jobName(BD.splitext(sample).0)
            info["group_caption"] = groupCaption([["stem": BD.splitext(sample).0, "name": sample]], body)
            return info
        // BinderDrop 1.5.0: Live Binder / Instant Binder
        case "/api/kind":
            return setBinderKind(BD.str(body["kind"]))
        case "/api/instant/add":
            return instantAdd((body["paths"] as? [Any] ?? []).map { BD.str($0) })
        case "/api/instant/remove":
            return instantRemove((body["ids"] as? [Any] ?? []).map { BD.str($0) })
        case "/api/instant/clear":
            return instantClear()
        case "/api/instant/generate":
            if !busy.isEmpty { return ["error": "BinderDrop is busy: \(busy). Try again when it's done."] }
            if instantPages().isEmpty { return ["error": "There are no pages to generate"] }
            st["instant_result"] = NSNull()
            let name = BD.str(body["name"]), force = BD.truthy(body["force"])
            busy = "Generating the binder"
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let s = self else { return }
                s.taskLock.lock()
                defer { s.taskLock.unlock(); s.busy = "" }
                do {
                    let b = try s.instantGenerate(name, force: force)
                    s.st["instant_result"] = ["ok": true, "binder": b.s("id"), "name": b.s("name"), "pdf": b.s("combined"), "indd": b.s("indd")] as J
                } catch let e as BDError {
                    s.log("Generate: \(e.message)", "error")
                    s.st["instant_result"] = ["error": e.message, "busy": e.code == "BUSY"] as J
                } catch {
                    s.log("Generate: \(error)", "error")
                    s.st["instant_result"] = ["error": "\(error)"] as J
                }
                s.save()
            }
            return ["ok": true, "started": true]
        case "/api/ping":
            return ["app": "BinderDrop", "version": BDState.version, "watching": st.watching]
        default:
            if path.hasPrefix("/api/group/") { return groupAction(String(path.split(separator: "/").last ?? ""), body) }
            if path.hasPrefix("/api/binder/") { return binderAction(String(path.split(separator: "/").last ?? ""), body) }
            return nil
        }
    }
}
