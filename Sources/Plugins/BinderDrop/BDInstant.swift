// BDInstant.swift - BinderDrop 1.5.0 (PhotoLab alpha.93, user): two ways of working.
//
// Live Binder (as before): a watch folder; each new photo gets its page in InDesign as it arrives.
// Instant Binder: drop a folder of finished photos (or chosen photos) - nothing is copied anywhere and
// InDesign is not touched. The photos themselves are the links. The Editing tab shows a preview of every
// page (drawn by BinderDrop), where the pages are put in order, made into 4-up / 3-up pages, arranged or
// taken out. Only the big Generate button hands the whole binder to InDesign, which makes one .indd binder
// and one combined PDF (and the IDML when that setting is on) in the output folder.
//
// The draft: records and groups with "instant" set, in st["instant_items"] order. Generate turns them into
// a normal (closed) binder, so everything a Live binder can do afterwards works on it too.

import Foundation

extension BDCore {
    static let instantID = "instant"

    var instantOn: Bool { return BD.str(st["binder_kind"]) == "instant" }

    var instantOrder: [String] {
        get { return (st["instant_items"] as? [Any] ?? []).map { BD.str($0) } }
        set { st["instant_items"] = newValue }
    }

    /// Live or Instant. Instant stops the watching (it has no watch folder).
    func setBinderKind(_ k: String) -> J {
        guard ["live", "instant"].contains(k) else { return ["error": "Unknown mode"] }
        st["binder_kind"] = k
        if k == "instant" && st.watching { st.watching = false; log("Watching paused: Instant Binder has no watch folder") }
        save()
        log(k == "instant" ? "Instant Binder: drop a folder of finished photos, or photos" : "Live Binder: the watch folder")
        return ["ok": true]
    }

    /// The pictures among dropped items (a folder: the pictures in it, not its subfolders), by name.
    func instantPictures(_ paths: [String]) -> [String] {
        let ok = exts()
        var out: [String] = []
        for p in paths {
            if BD.isDir(p) {
                let names = ((try? FileManager.default.contentsOfDirectory(atPath: p)) ?? [])
                    .filter { !$0.hasPrefix(".") && ok.contains(BD.splitext($0).1.lowercased()) }
                    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                out += names.map { BD.join(p, $0) }
            } else if ok.contains(BD.splitext(p).1.lowercased()) {
                out.append(p)
            }
        }
        return out
    }

    /// Dropped photos become pages of the draft (each once; at the end). Nothing is copied.
    func instantAdd(_ paths: [String]) -> J {
        let pics = instantPictures(paths)
        let have = Set(instantPages().flatMap { pagePhotos($0) }.map { $0.s("source") })
        var order = instantOrder, added = 0, skipped = 0
        for p in pics {
            if have.contains(p) { skipped += 1; continue }
            var rec: J = ["id": BD.newID(12), "source": p, "name": BD.base(p), "status": "draft", "added": BD.nowISO()]
            for (k, v) in BDState.recDefaults { rec[k] = v }
            rec["instant"] = true
            rec["instant_page"] = true         // its thumbnail stays the drawn preview (Generate makes no page PDFs)
            rec["stem"] = BD.splitext(BD.base(p)).0
            let ci = BDNames.captionInfo(BD.base(p), st.settingsCopy())
            rec["caption"] = ci["caption"]
            let d = D(rec)
            st.addRecord(d)
            order.append(d.s("id"))
            added += 1
        }
        instantOrder = order
        save()
        env.thumbsChanged(order)
        log("Instant Binder: \(added) photo\(added == 1 ? "" : "s") added" + (skipped > 0 ? ", \(skipped) already in it" : "")
            + (pics.isEmpty ? " (no photos BinderDrop can use were dropped)" : ""))
        return ["ok": true, "added": added, "skipped": skipped]
    }

    /// The draft's pages (records and 4-up / 3-up pages) still there, in order.
    func instantPages() -> [String] {
        return instantOrder.filter { id in
            if let g = findGroup(id) { return !g.b("gone") && g.b("instant") }
            if let r = find(id) { return r.b("instant") && r.s("status") == "draft" }
            return false
        }
    }

    func instantItems() -> [J] {
        return instantPages().map { id -> J in
            if let g = findGroup(id) { return groupItem(g) }
            return photoItem(find(id)!)
        }
    }

    func instantReorder(_ ids: [String]) -> J {
        let have = Set(instantPages())
        let keep = ids.filter { have.contains($0) }
        instantOrder = keep + instantPages().filter { !keep.contains($0) }
        save()
        log("Instant Binder: page order changed")
        return ["ok": true]
    }

    /// Pages taken out of the draft (their photos are not touched).
    func instantRemove(_ ids: [String]) -> J {
        for id in ids {
            if let g = findGroup(id) {
                g["gone"] = true; g["status"] = "removed"
                for r in groupPhotos(g) { r["status"] = "removed"; r["hidden"] = true; r["group"] = "" }
            } else if let r = find(id) {
                r["status"] = "removed"; r["hidden"] = true
            }
        }
        instantOrder = instantPages()
        save()
        log("Instant Binder: \(ids.count) page\(ids.count == 1 ? "" : "s") taken out")
        return ["ok": true]
    }

    func instantClear() -> J {
        _ = instantRemove(instantPages())
        instantOrder = []
        save()
        return ["ok": true]
    }

    /// 4-up / 3-up pages in the draft: made, split, arranged - all at once, without InDesign.
    func instantGroupAction(_ op: String, _ body: J) -> J {
        var order = instantPages()
        switch op {
        case "make":
            let layout = BD.str(body["layout"])
            guard let cap = BDState.capacity[layout] else { return ["error": "Unknown layout"] }
            let ids = (body["ids"] as? [Any] ?? []).compactMap { $0 as? String }.filter { order.contains($0) }
            var recs: [D] = []
            for pid in ids { for r in pagePhotos(pid) where !recs.contains(where: { $0 === r }) { recs.append(r) } }
            if recs.isEmpty { return ["error": "Select the pages to put together"] }
            if recs.count > cap { return ["error": "A \(layout == "4up" ? "4-up" : "3-up") page holds \(cap) photos; you selected \(recs.count)"] }
            let side = BD.truthy(body["side"]) ? BD.str(body["side"]) : "left"
            let g = newGroup(layout, side, "", recs.map { $0.s("id") })
            g["instant"] = true
            g["instant_page"] = true
            g["status"] = "draft"
            g["auto"] = false                  // the boxes as the preview shows them
            g["caption"] = groupCaption(recs.map { $0.v })
            g["base"] = groupBase(groupCaption(recs.map { $0.v }, ["caption_mode": "filename", "exclude_on": false, "replace_on": false]))
            g["slots"] = Array((recs.map { $0.s("id") } + [String](repeating: "", count: cap)).prefix(cap))
            for id in ids { if let o = findGroup(id) { o["gone"] = true; o["status"] = "merged" } }
            for r in recs { r["group"] = g.s("id") }
            if let i = order.firstIndex(of: ids[0]) { order[i] = g.s("id") }
            order = order.filter { !ids.dropFirst().contains($0) }
            instantOrder = order
            env.thumbsChanged([g.s("id")])
            log("Instant Binder: \(layout == "4up" ? "4-up" : "3-up") page of " + recs.map { $0.s("name") }.joined(separator: ", "))
            save()
            return ["ok": true, "id": g.s("id")]
        case "split", "undo":
            let gid = BD.str(body["id"])
            guard let g = findGroup(gid), !g.b("gone"), let i = order.firstIndex(of: gid) else { return ["error": "That page is no longer there"] }
            let recs = groupPhotos(g)
            g["gone"] = true; g["status"] = "split"
            for r in recs { r["group"] = "" }
            order = Array(order[..<i]) + recs.map { $0.s("id") } + Array(order[(i + 1)...])
            instantOrder = order
            save()
            return ["ok": true]
        case "arrange":
            let gid = BD.str(body["id"])
            guard let g = findGroup(gid), !g.b("gone") else { return ["error": "That page is no longer there"] }
            let cap = BDState.capacity[g.s("layout")] ?? 4
            var slots = Array((body["slots"] as? [Any] ?? []).map { BD.str($0) }.prefix(cap))
            slots += [String](repeating: "", count: cap - slots.count)
            let filled = slots.filter { !$0.isEmpty }
            if filled.sorted() != g.strings("members").sorted() || Set(filled).count != filled.count {
                return ["error": "Each photo on the page needs exactly one box"]
            }
            g["slots"] = slots; g["auto"] = false
            if g.s("layout") == "3up", let s = body["side"] as? String, ["left", "right"].contains(s) { g["side"] = s }
            env.thumbsChanged([gid])
            save()
            return ["ok": true]
        default:
            return ["error": "Unknown page action"]
        }
    }

    /// Generate: InDesign builds the binder page by page in the draft's order (the photos linked where
    /// they are), saves it as one .indd and exports one combined PDF (and IDML when set). The draft then
    /// becomes a normal, closed binder.
    @discardableResult
    func instantGenerate(_ nameIn: String, force: Bool = false) throws -> D {
        let order = instantPages()
        if order.isEmpty { throw BDError("There are no pages to generate") }
        if outDir.isEmpty { throw BDError("No output folder set (Settings)") }
        if st.set("preset").isEmpty { throw BDError("No PDF preset chosen (Settings)") }
        let recs = order.flatMap { pagePhotos($0) }
        if let gone = recs.first(where: { !env.exists($0.s("source")) }) {
            throw BDError("\(gone.s("name")) is no longer where it was dropped from")
        }
        env.makeFolders([outDir])
        // a Generate that stopped part way carries on in the same binder
        let b: D
        if let prev = findBinder(BD.str(st["instant_binder"])), prev.s("status") == "open" {
            b = prev
            log("Generating: carrying on with \(b.s("name"))")
        } else {
            let keepCurrent = st.currentBinder
            let name = BD.sub("[/:]+", "-", BD.strip(nameIn))
            b = newBinder(name.isEmpty ? combinedName(recs) : name)
            st.currentBinder = keepCurrent           // Live Binder's current binder is left as it was
            st["instant_binder"] = b.s("id")
            save()
        }
        log("Generating \(b.s("name")): \(order.count) page\(order.count == 1 ? "" : "s") in InDesign")
        defer { busy = "" }
        for (n, id) in order.enumerated() {
            busy = "Generating \(b.s("name")): page \(n + 1) of \(order.count)"
            if let g = findGroup(id) {
                g["binder"] = b.s("id"); g["anchor"] = ""; g["remove"] = [String]()
                for r in groupPhotos(g) { r["binder"] = b.s("id") }
                _ = try buildGroup(g, binderOnly: true, force: force)
                if !g.s("binder_pending").isEmpty { throw BDError(g.s("note").isEmpty ? "Page \(n + 1) could not go into the binder" : g.s("note")) }
                g["instant"] = false
            } else if let r = find(id) {
                r["binder"] = b.s("id")
                try buildSingle(r, r.s("source"), binderOnly: true, force: force)
                if !r.s("binder_pending").isEmpty { throw BDError(r.s("note").isEmpty ? "Page \(n + 1) could not go into the binder" : r.s("note")) }
                r["status"] = "done"; r["instant"] = false
            }
            save()
        }
        for r in recs { r["status"] = "done"; r["instant"] = false }
        var (pdf, idml) = combinedPaths(b)
        var n = 1
        while env.exists(pdf) || (!idml.isEmpty && env.exists(idml)) {        // never overwrite an earlier combined PDF
            let stem = BD.join(BD.dir(pdf), b.s("name") + BDNames.revSuffix(n))
            pdf = stem + ".pdf"; if !idml.isEmpty { idml = stem + ".idml" }
            n += 1
        }
        busy = "Generating \(b.s("name")): the combined PDF"
        let res = try runIndesign(["action": "binder_export", "path": b.s("indd"), "pdf": pdf, "idml": idml,
                                   "preset": st.set("preset"), "force": force, "close_after": true], timeout: 3600)
        applyBinderResult(b, res)
        b["combined"] = pdf
        b["combined_rev"] = 1
        if !idml.isEmpty { b["combined_idml"] = idml }
        b["status"] = "closed"
        b["closed"] = BD.nowISO()
        b["instant"] = true
        instantOrder = []
        st["instant_binder"] = ""
        save()
        log("Generated \(b.s("name")): \(BD.base(b.s("indd"))) and \(BD.base(pdf))")
        notify("Binder generated", "\(b.s("name")): \(order.count) page\(order.count == 1 ? "" : "s")")
        return b
    }
}
