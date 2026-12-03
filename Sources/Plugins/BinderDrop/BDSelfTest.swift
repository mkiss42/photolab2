// BDSelfTest.swift - BinderDrop plugin: `--selftest <fixture folder>` (CI; tools/build.sh makes the
// fixture). Names and captions as BinderDrop's own tests, then whole flows through the engine with a
// stand-in InDesign (as BinderDrop's test mode) and stand-in PhotoLab: nothing is written anywhere.
// Foundation only.

import Foundation

final class BDFakeEnv: BDEnv {
    var files = Set<String>()                 // made by the stand-in InDesign / PhotoLab
    var binders: [String: [String]] = [:]     // binder path -> page ids
    var editing = Set<String>()
    var written: [String: String] = [:]
    var moves: [(String, String)] = []
    var copies: [String] = []
    var thumbs: [String] = []
    let lock = NSLock()
    // alpha.70
    var prints: [String: String] = [:]        // page id -> what the page looks like (the stand-in's "print")
    var actions: [String] = []
    var combined: [(files: [String], path: String)] = []
    var lastEditPage = ""
    func combinePDFs(_ files: [String], folder: String, name: String) -> (String?, String?) {
        lock.lock(); defer { lock.unlock() }
        if let missing = files.first(where: { !files.contains($0) && !self.files.contains($0) }) { return (nil, "missing \(missing)") }
        var dest = BD.join(folder, name), n = 2
        let (stem, ext) = BD.splitext(name)
        while self.files.contains(dest) { dest = BD.join(folder, "\(stem) \(n)\(ext)"); n += 1 }
        self.files.insert(dest)
        combined.append((files, dest))
        return (dest, nil)
    }

    func exists(_ path: String) -> Bool { lock.lock(); defer { lock.unlock() }; return files.contains(path) || FileManager.default.fileExists(atPath: path) }
    func moveTo(_ path: String, folder: String, name: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard files.contains(path) else { return nil }
        var dest = BD.join(folder, name), n = 2
        let (stem, ext) = BD.splitext(name)
        while files.contains(dest) { dest = BD.join(folder, "\(stem) \(n)\(ext)"); n += 1 }
        files.remove(path); files.insert(dest)
        moves.append((path, dest))
        return dest
    }
    func copyInto(_ path: String, folder: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        let d = BD.join(folder, BD.base(path)); files.insert(d); copies.append(d); return d
    }
    func makeFolders(_ paths: [String]) {}
    func writeShared(_ path: String, _ text: String) -> Bool { lock.lock(); written[path] = text; lock.unlock(); return true }
    func notify(_ title: String, _ text: String) {}
    func log(_ text: String, warn: Bool) {}
    func thumbsChanged(_ ids: [String]) { lock.lock(); thumbs += ids; lock.unlock() }
    func indesignForward() {}
    var running = true
    var names: [String: [String]] = [:]
    var statusAsks = 0
    var relinks: [String] = []
    func indesignRunning() -> Bool { return running }
    func listNames(_ dir: String) -> [String] { lock.lock(); defer { lock.unlock() }; return names[dir] ?? [] }
    func open(_ path: String) {}
    func reveal(_ path: String) {}
    func quit() {}

    /// BinderDrop's own stand-in for InDesign (server.py fake_indesign), on the in-memory files.
    func indesign(_ job: J, timeout: Double) throws -> J {
        lock.lock(); defer { lock.unlock() }
        let a = BD.str(job["action"])
        actions.append(a + (BD.str(job["pdf"]).isEmpty ? "" : "+pdf"))
        if a == "ping" { return ["ok": true, "version": "13.1 (test)", "presets": ["[High Quality Print]", "[Smallest File Size]"]] }
        var res: J = ["ok": true, "orientation": BD.str(job["caption"]).contains("_V") ? "vertical" : "horizontal", "log": [Any]()]
        for k in ["pdf", "idml", "indd"] where !BD.str(job[k]).isEmpty { files.insert(BD.str(job[k])) }
        if a == "make", let pg = job["page"] as? J, BD.str(pg["layout"]) != "single" {
            let cap = BD.str(pg["layout"]) == "4up" ? 4 : 3
            let items: [J?] = BD.truthy(pg["auto"]) ? (pg["photos"] as? [J] ?? []).map { Optional($0) } : (pg["slots"] as? [Any] ?? []).map { $0 as? J }
            var orient: J = [:]
            for it in items.compactMap({ $0 }) { orient[BD.str(it["id"])] = "horizontal" }
            res["orientations"] = orient
            let slots = (items + [J?](repeating: nil, count: cap)).prefix(cap)
            res["slots"] = slots.map { $0.map { BD.str($0["id"]) } ?? "" }
            res["orientation"] = pg["layout"]
        }
        if a == "make", let b = job["binder"] as? J {
            let path = BD.str(b["path"]), id = BD.str(b["id"])
            if editing.contains(path) && !BD.truthy(b["force"]) {
                res["binder_error"] = "The binder is open in InDesign. Save and close it there first."; res["binder_code"] = "BUSY"
                return res
            }
            var ids = binders[path] ?? []
            if ids.isEmpty { ids = [id] } else {
                let anchor = b["at_id"].flatMap { $0 is NSNull ? nil : BD.str($0) } ?? id
                let removes = (b["remove_ids"] as? [Any])?.map { BD.str($0) } ?? [id]
                let pos = ids.firstIndex(of: anchor).map { $0 + 1 } ?? ids.count
                ids.insert("\u{0}new", at: pos)
                ids = ids.filter { !removes.contains($0) }.map { $0 == "\u{0}new" ? id : $0 }
            }
            binders[path] = ids
            files.insert(path)
            res["binderIds"] = ids
        } else if a.hasPrefix("binder_") {
            let path = BD.str(job["path"])
            guard var ids = binders[path] else { throw BDError("Binder file not found") }
            if a == "binder_status" { statusAsks += 1; return ["ok": true, "open": editing.contains(path)] }
            var pr: J = [:]
            for id in ids { pr[id] = prints[id] ?? "page " + id }
            if ["binder_edit", "binder_sync"].contains(a) { res["prints"] = pr }
            if a == "binder_edit" { lastEditPage = BD.str(job["page_id"]) }
            if a == "binder_relink" {
                if editing.contains(path) && !BD.truthy(job["force"]) { return ["ok": false, "code": "BUSY", "error": "The binder is open in InDesign."] }
                res["relinked"] = ids.contains(BD.str(job["page_id"])) ? 1 : 0
                relinks.append(BD.str(job["page_id"]) + "<" + BD.base(BD.str(job["image"])))
            }
            if a == "binder_pages" {
                var made: [String] = []
                for p in job["pages"] as? [J] ?? [] where ids.contains(BD.str(p["id"])) { files.insert(BD.str(p["pdf"])); made.append(BD.str(p["id"])) }
                res["made"] = made
            }
            if a == "binder_edit" { editing.insert(path) }
            else if ["binder_sync", "binder_export", "binder_close", "binder_reorder"].contains(a) { editing.remove(path) }
            if a == "binder_delete" {
                let gone = (job["ids"] as? [Any] ?? []).map { BD.str($0) }
                ids = ids.filter { !gone.contains($0) }
                binders[path] = ids
            }
            if a == "binder_reorder" {
                let want = (job["ids"] as? [Any] ?? []).map { BD.str($0) }.filter { ids.contains($0) }
                ids = want + ids.filter { !want.contains($0) }
                binders[path] = ids
            }
            res["binderIds"] = ids; res["pages"] = ids.count
        }
        return res
    }
}

enum BDSelfTest {
    static func run(_ fixture: String) -> Int32 {
        var passed = 0, failed = 0
        func check(_ id: String, _ ok: Bool, _ what: String, _ detail: String = "") {
            print("\(ok ? "PASS" : "FAIL") \(id) \(what)\(ok || detail.isEmpty ? "" : " - " + detail)")
            if ok { passed += 1 } else { failed += 1 }
        }
        // T-BD-1..4: names and captions (BinderDrop's tests/test_names.py)
        let jobs = ["20261010_IAS Anniv_Public Speaker_0LA1234": "20261010_IAS Anniv_Public Speaker",
                    "20261010_IAS Anniv_Public Speaker_0LA1234 copy 2": "20261010_IAS Anniv_Public Speaker",
                    "20261010_IAS Anniv_Public Speaker_0LA1234-Edit": "20261010_IAS Anniv_Public Speaker",
                    "20261010_IAS Anniv_Public Speaker_0LA1234_Edit": "20261010_IAS Anniv_Public Speaker",
                    "20261010_Event_Gala_DJI_20260815120456_0123_D": "20261010_Event_Gala",
                    "20261010_Event_Gala__DSC1234": "20261010_Event_Gala", "20261010_Event_Gala_5ST_1234": "20261010_Event_Gala",
                    "20261010_Event_Gala_DSC01234 copy": "20261010_Event_Gala", "20261010_Event_Gala_01C_1234": "20261010_Event_Gala",
                    "Gala": "Gala"]
        let badJobs = jobs.filter { BDNames.jobName($0.key) != $0.value }.map { $0.key }
        check("T-BD-1", badJobs.isEmpty && (0..<5).map { BDNames.revSuffix($0) } == ["", "_R", "_RA", "_RB", "_RC"]
              && BDNames.revSuffix(27) == "_RZ" && BDNames.revSuffix(28) == "_RAA", "binder names without the shot number; _R, _RA...", badJobs.joined(separator: " | "))
        let shots = ["20261010_IAS Anniv_Public Speaker_0LA1234": "_0LA1234", "20261010_IAS Anniv_Public Speaker__DSC1234": "_DSC1234",
                     "20261010_IAS Anniv_Public Speaker_5ST_1234": "_5ST_1234", "Gala 02A4599 retouched": "02A4599",
                     "20261010_Event_Gala_IMG_1234": "_IMG_1234", "20261010_Event_Gala_DJI_20260815120456_0123_D": "_DJI_20260815120456_0123_D",
                     "20261010_IAS2026_Gala_1ST5803": "_1ST5803", "20261010_Event_Gala": "", "20261010_Event_2026_1010": "",
                     "20261010_Event_Gala_v12345678": ""]
        let badShots = shots.filter { BDNames.shot($0.key) != $0.value }.map { $0.key }
        check("T-BD-2", badShots.isEmpty, "shot names found wherever they are", badShots.joined(separator: " | "))
        let base: J = ["caption_mode": "custom", "caption_before": "", "caption_keep_after": false, "caption_after": "",
                       "caption_keep_ext": true, "exclude_on": false, "exclude_terms": ""]
        func cap(_ n: String, _ c: J) -> String { return BD.str(BDNames.captionInfo(n, [:], base.merging(c) { $1 })["caption"]) }
        let c1 = cap("20261010_IAS Anniv_Public Speaker_0LA1234 copy.jpg", ["caption_before": "IAS Anniversary - Speaker"])
        let c2 = cap("A_B__DSC1234-Edit.psd", ["caption_before": "Gala", "caption_after": " (retouched)", "caption_keep_ext": false])
        let c3 = cap("A_0LA1234 copy.jpg", ["caption_before": "copy desk", "caption_keep_after": true, "exclude_on": true, "exclude_terms": "copy"])
        let c4 = BD.str(BDNames.captionInfo("20261010_Doc_Public Speaker_0LA1234.psd", [:], ["caption_mode": "filename", "exclude_on": true, "exclude_terms": "Doc, .psd"])["caption"])
        check("T-BD-3", c1 == "IAS Anniversary - Speaker_0LA1234.jpg" && c2 == "Gala_DSC1234 (retouched)" && c3 == "copy desk_0LA1234.jpg"
              && c4 == "20261010_Public Speaker_0LA1234", "custom captions and exclusions", [c1, c2, c3, c4].joined(separator: " | "))
        let R = "Anniv = Anniversary\nIAS -> International Arts Society\nProc = Procession\nABC = nope\nno equals sign here"
        let on: J = ["replace_on": true, "replace_terms": R, "caption_mode": "filename"]
        let r1 = BD.str(BDNames.captionInfo("20251012_IAS Anniv_Horse Proc_ABC1234.psd", [:], on)["caption"])
        let r2 = BD.str(BDNames.captionInfo("20251012_Anniversary_anniv_Procession_ABC1234.jpg", [:], on)["caption"])
        check("T-BD-4", r1 == "20251012_International Arts Society Anniversary_Horse Procession_ABC1234.psd"
              && r2 == "20251012_Anniversary_Anniversary_Procession_ABC1234.jpg", "caption replacements: whole words, shot name untouched", r1 + " | " + r2)

        // T-BD-5: is the copy finished?
        let full = BD.join(fixture, "complete/full.jpg"), half = BD.join(fixture, "complete/half.jpg")
        check("T-BD-5", BDCore.looksComplete(full, fsize(full)) && !BDCore.looksComplete(half, fsize(half)), "a half-copied JPEG is not used yet")

        // flows
        let savedSupport = BDState.support, savedRead = BDState.readData
        BDState.support = "/bd-selftest-support"
        BDState.readData = { _ in nil }
        defer { BDState.support = savedSupport; BDState.readData = savedRead }
        let env = BDFakeEnv()
        let core = BDCore(env: env)
        core.templatePath = "/template.idml"
        core.start(watching: false, working: false)
        let inp = BD.join(fixture, "in"), out = "/bd-out"
        _ = core.api("/api/settings", ["watch_folder": inp, "output_folder": out, "preset": "[High Quality Print]", "mode": "binder", "copy_links": true])
        func add(_ name: String) { let p = BD.join(inp, name); core.enqueue(p, core.scan(inp)[p] ?? [1, 1, 1]) }
        add("20261010_IAS Anniv_Public Speaker_0LA0001.jpg")
        add("20261010_IAS Anniv_Public Speaker_0LA0002.jpg")
        core.drain()
        let recs = core.st.records
        let b = core.currentBinder()
        check("T-BD-6", recs.count == 2 && recs.allSatisfy { $0.s("status") == "done" } && b?.s("name") == "20261010_IAS Anniv_Public Speaker"
              && b?.strings("pages") == recs.map { $0.s("id") } && env.files.contains(BD.join(out, "20261010_IAS Anniv_Public Speaker_0LA0001.pdf"))
              && env.copies.count == 2, "two photos: one binder with two pages, a PDF each, Links copies",
              recs.map { $0.s("status") + ":" + $0.s("error") }.joined(separator: ","))
        let r0 = recs[0]
        let pagesBefore = b?.strings("pages") ?? []
        let makesBefore = env.actions.filter { $0.hasPrefix("make") }.count
        r0["rev"] = 1; r0["status"] = "queued"
        core.put("make", r0.s("id"))
        core.drain()
        // T-BD-18 (alpha.73): a new version of a photo already in the binder is relinked on its page (nothing
        // made again from scratch, the page stays where it was); the earlier Links copy goes to
        // Links/z_Previous Versions and the new copy has the same name; that page alone gets its _R PDF
        let linkCopy = BD.join(BD.join(out, "Links"), r0.s("name"))
        check("T-BD-18", env.relinks.last == r0.s("id") + "<" + r0.s("name") && env.actions.contains("binder_relink+pdf")
              && env.actions.filter { $0.hasPrefix("make") }.count == makesBefore && b?.strings("pages") == pagesBefore
              && env.moves.contains { $0.0 == linkCopy && $0.1.contains("/Links/" + BDState.prev + "/") } && env.files.contains(linkCopy)
              && r0.s("binder_pending").isEmpty,
              "a new version of a photo: relinked on its page in the binder, earlier Links copy kept, page PDF made",
              "\(env.relinks) \(env.actions) moves \(env.moves.map { $0.0 + ">" + $0.1 })")
        check("T-BD-7", r0.s("pdf").hasSuffix("_0LA0001_R.pdf") && !env.moves.contains { $0.0.hasSuffix("_0LA0001.pdf") }
              && env.files.contains(BD.join(out, "20261010_IAS Anniv_Public Speaker_0LA0001.pdf")) && env.files.contains(r0.s("pdf"))
              && r0.strings("versions").first == BD.join(out, "20261010_IAS Anniv_Public Speaker_0LA0001.pdf")
              && b?.strings("pages").count == 2, "a changed photo: _R page in place, the earlier PDF stays beside it (no z_Previous Versions)",
              r0.s("pdf") + " versions \(r0.strings("versions")) moves \(env.moves.map { $0.0 })")
        _ = core.binderAction("edit", [:])
        add("20261010_IAS Anniv_Public Speaker_0LA0003.jpg")
        core.drain()
        let r3 = core.st.records[2]
        let pendingWhileEditing = r3.s("binder_pending") == "add" && b?.strings("pages").count == 2
        _ = core.binderAction("resume", [:])
        core.drain()
        check("T-BD-8", pendingWhileEditing && b?.strings("pages").count == 3 && r3.s("binder_pending").isEmpty,
              "open for editing: a new photo waits, then goes in on Resume")
        // T-BD-15 (alpha.64): the binder closed in InDesign is noticed and building resumes by itself
        do {
            _ = core.binderAction("edit", [:])
            let bid = b!.s("id"), t0 = Date().timeIntervalSince1970
            env.names[out] = ["~20261010_IAS Anni~k3j9xq.idlk", "notes.txt"]          // InDesign's lock (name shortened)
            let a1 = core.checkEditing(now: t0 + 1)
            env.names[out] = ["~20261010_IAS Anniv_Public Speaker_0LA0001~ab12cd.idlk"]   // another file's lock: not the binder's
            let a2 = core.checkEditing(now: t0 + 2)
            let a3 = core.checkEditing(now: t0 + 6)                                        // gone 4 s: InDesign is asked - still open there
            let asked = env.statusAsks
            env.lock.lock(); env.editing.removeAll(); env.lock.unlock()                     // the user closes it in InDesign
            let a4 = core.checkEditing(now: t0 + 10)                                       // not asked again yet (every 15 s)
            let a5 = core.checkEditing(now: t0 + 22)
            let resumedOK = a1.isEmpty && a2.isEmpty && a3.isEmpty && asked == 1 && a4.isEmpty && a5 == [bid] && b?.s("status") == "open"
            // InDesign quit while editing, no lock ever seen: resumed without asking InDesign
            _ = core.binderAction("edit", [:])
            env.names[out] = []
            env.running = false
            let before = env.statusAsks
            let t1 = Date().timeIntervalSince1970
            let q1 = core.checkEditing(now: t1 + 5)
            let q2 = core.checkEditing(now: t1 + 25)
            env.running = true
            check("T-BD-15", resumedOK && q1.isEmpty && q2 == [bid] && env.statusAsks == before && b?.s("status") == "open"
                  && BDCore.lockMatches("~Job_Binder~abc123.idlk", inddStem: "Job_Binder") && !BDCore.lockMatches("~Other~abc123.idlk", inddStem: "Job_Binder")
                  && !BDCore.lockMatches("Job_Binder.indd", inddStem: "Job_Binder"),
                  "closing the binder in InDesign is noticed (lock file gone + InDesign asked) and building resumes by itself",
                  "\(a1) \(a2) \(a3) asked \(asked) \(a4) \(a5) \(q1) \(q2) \(b?.s("status") ?? "-")")
        }
        add("20261010_IAS Anniv_Public Speaker_0LA0004.jpg")
        core.drain()
        let ids = core.st.records.map { $0.s("id") }
        let made = core.groupAction("make", ["binder": b!.s("id"), "ids": ids, "layout": "4up"])
        let g = core.findGroup(BD.str(made["id"]))
        check("T-BD-9", BD.truthy(made["ok"]) && g?.s("status") == "done" && b?.strings("pages") == [g!.s("id")]
              && g!.s("pdf").hasSuffix("_p01.pdf"), "Make 4-up: four pages become one", BD.str(made["error"]))
        let undone = core.groupAction("undo", ["binder": b!.s("id"), "id": g!.s("id")])
        check("T-BD-10", BD.truthy(undone["ok"]) && b?.strings("pages") == ids && core.st.records.allSatisfy { $0.s("group").isEmpty && !$0.s("pdf").isEmpty },
              "Undo: the four pages come back, with their own PDFs", BD.str(undone["error"]))
        // T-BD-16 (alpha.70): edited in InDesign - only the pages changed there get new PDFs (_R, _RA ...), at once
        do {
            let pages0 = b!.strings("pages")
            let target = pages0[1]
            let rT = core.find(target)!
            let oldPDF = rT.s("pdf"), oldRev = rT.i("rev")
            let otherPDFs = pages0.filter { $0 != target }.map { core.pagePDF(b!, $0) }
            env.lock.lock(); env.actions.removeAll(); env.lock.unlock()
            _ = core.binderAction("edit", ["page": target])
            let wentTo = env.lastEditPage
            env.lock.lock(); env.prints[target] = "page \(target), cropped differently"; env.binders[b!.s("indd")]?.append("xADDED1"); env.lock.unlock()
            let r = core.binderAction("resume", [:])
            core.drain()
            let newPDF = rT.s("pdf")
            let extra = core.pagePDF(b!, "xADDED1")
            check("T-BD-16", BD.truthy(r["ok"]) && wentTo == target && rT.i("rev") == oldRev + 1 && newPDF != oldPDF && env.files.contains(newPDF)
                  && env.files.contains(oldPDF) && rT.strings("versions").contains(oldPDF) && newPDF.hasSuffix(BDNames.revSuffix(oldRev + 1) + ".pdf")
                  && pages0.filter { $0 != target }.map { core.pagePDF(b!, $0) } == otherPDFs
                  && extra.hasSuffix("_added_1.pdf") && env.thumbs.contains(target) && core.updating.isEmpty
                  && env.actions.filter { $0.hasPrefix("binder_pages") }.count == 1,
                  "edited in InDesign: the changed page and the added page get new PDFs, the rest are left; Open for Editing goes to the selected page",
                  "\(oldPDF) -> \(newPDF) rev \(rT.i("rev")) extra \(extra) went \(wentTo) \(env.actions)")
        }
        // T-BD-19 / T-BD-20 (alpha.75): a page deleted in the Editing tab, and one deleted in InDesign while the
        // binder was open for editing: out of the binder, their PDFs (latest and earlier) moved to z_Trash
        do {
            let pages0 = b!.strings("pages")
            let r1 = core.find(pages0[0])!
            let pdfs1 = [r1.s("pdf")] + r1.strings("versions")
            let del = core.binderAction("delete", ["binder": b!.s("id"), "ids": [pages0[0]]])
            let trash = BD.join(out, BDCore.trash) + "/"
            check("T-BD-19", BD.truthy(del["ok"]) && !b!.strings("pages").contains(pages0[0]) && b!.strings("pages").count == pages0.count - 1
                  && pdfs1.allSatisfy { p in env.moves.contains { $0.0 == p && $0.1.hasPrefix(trash) } } && r1.s("pdf").isEmpty
                  && r1.s("note").hasPrefix("Deleted from"),
                  "Delete page (Editing tab): out of the binder, its PDFs in z_Trash", BD.str(del["error"]) + " \(env.moves.map { $0.0 + ">" + $0.1 })")
            let r2 = core.find(b!.strings("pages")[0])!
            let pdf2 = r2.s("pdf")
            _ = core.binderAction("edit", [:])
            env.lock.lock(); env.binders[b!.s("indd")] = env.binders[b!.s("indd")]!.filter { $0 != r2.s("id") }; env.lock.unlock()
            let res = core.binderAction("resume", [:])
            core.drain()
            check("T-BD-20", BD.truthy(res["ok"]) && !b!.strings("pages").contains(r2.s("id")) && env.moves.contains { $0.0 == pdf2 && $0.1.hasPrefix(trash) }
                  && r2.s("note").hasPrefix("Deleted from"),
                  "a page deleted in InDesign while editing: its PDFs in z_Trash", BD.str(res["error"]))
        }
        env.lock.lock(); env.actions.removeAll(); env.lock.unlock()
        let order = b!.strings("pages")
        let closed = core.binderAction("close", ["combine": true])
        let first = env.combined.last
        check("T-BD-11", BD.truthy(closed["ok"]) && b?.s("status") == "closed" && first?.path == BD.join(out, "Combined/20261010_IAS Anniv_Public Speaker.pdf")
              && first?.files == order.map { core.pagePDF(b!, $0) } && !env.actions.contains("binder_export+pdf")
              && core.currentBinder() == nil, "Close Binder: the combined PDF is the pages' latest PDFs in BinderDrop's order, not an InDesign export",
              BD.str(closed["error"]) + " \(env.actions)")
        // T-BD-17 (alpha.70): made again, it is the next version beside the first
        let again = core.binderAction("combined", ["binder": b!.s("id")])
        check("T-BD-17", BD.truthy(again["ok"]) && env.combined.last?.path == BD.join(out, "Combined/20261010_IAS Anniv_Public Speaker_R.pdf")
              && env.files.contains(BD.join(out, "Combined/20261010_IAS Anniv_Public Speaker.pdf")) && !env.moves.contains { $0.0.contains("/Combined/") },
              "the combined PDF made again: _R beside the first, nothing moved", BD.str(again["error"]))
        let state = env.written[BDState.statePath] ?? ""
        let reread = BDStore()
        BDState.readData = { $0 == BDState.statePath ? state.data(using: .utf8) : nil }
        _ = reread.load()
        BDState.readData = { _ in nil }
        check("T-BD-12", reread.records.count == 4 && reread.binders.count == 1 && reread.groups.count == 1,
              "state.json is saved through PhotoLab and reads back")
        let fresh = core.purge()
        check("T-BD-13", BD.truthy(fresh["ok"]) && core.st.records.isEmpty && core.st.binders.isEmpty, "Start fresh forgets pages and binders")
        let p = core.api("/api/preview", ["name": "20261010_IAS Anniv_Public Speaker_0LA1234.jpg"]) ?? [:]
        check("T-BD-14", BD.str(p["job"]) == "20261010_IAS Anniv_Public Speaker" && BD.str(p["shot"]) == "_0LA1234", "Try a filename (Settings)")
        // T-BD-21..24 (1.5.0, user): Instant Binder - photos dropped are used where they are, the pages are
        // arranged without InDesign, and Generate makes one binder and one combined PDF
        do {
            core.st.watching = true
            env.lock.lock(); env.actions.removeAll(); let copies0 = env.copies.count; env.lock.unlock()
            let k = core.api("/api/kind", ["kind": "instant"]) ?? [:]
            let add = core.instantAdd([inp])
            let again = core.instantAdd([BD.join(inp, "20261010_IAS Anniv_Public Speaker_0LA0002.jpg")])
            let seq = (core.api("/api/sequence", ["binder": BDCore.instantID]) ?? [:])["items"] as? [J] ?? []
            let pub = (core.publicState()["records"] as? [Any] ?? []).count
            check("T-BD-21", BD.truthy(k["ok"]) && core.instantOn && !core.st.watching && BD.int(add["added"]) == 4 && BD.int(again["skipped"]) == 1
                  && BD.int(again["added"]) == 0 && seq.count == 4 && env.copies.count == copies0 && env.actions.isEmpty && pub == 0
                  && seq.allSatisfy { BD.str($0["thumb"]).hasPrefix("/thumb/") }
                  && core.st.records.allSatisfy { !$0.b("instant") || $0.s("source").hasPrefix(inp + "/") },
                  "Instant Binder: dropped photos become draft pages where they are - no copies, no InDesign, no watching",
                  "\(add) \(again) \(seq.count) \(env.actions) pub \(pub)")
            let ids = seq.map { BD.str($0["id"]) }
            _ = core.api("/api/sequence/apply", ["binder": BDCore.instantID, "ids": [ids[3], ids[0], ids[1], ids[2]]])
            let made = core.groupAction("make", ["binder": BDCore.instantID, "ids": [ids[0], ids[1], ids[2]], "layout": "3up", "side": "left"])
            let gid = BD.str(made["id"])
            let g = core.findGroup(gid)
            let slots = [ids[2], ids[0], ids[1]]
            let arr = core.groupAction("arrange", ["binder": BDCore.instantID, "id": gid, "slots": slots, "side": "right"])
            let bad = core.groupAction("arrange", ["binder": BDCore.instantID, "id": gid, "slots": [ids[2], ids[2], ids[1]]])
            check("T-BD-22", BD.truthy(made["ok"]) && core.instantPages() == [ids[3], gid] && g?.strings("slots") == slots && g?.s("side") == "right"
                  && BD.truthy(arr["ok"]) && bad["error"] != nil && env.actions.isEmpty && g?.s("status") == "draft",
                  "Instant Binder: order, a 3-up page made and arranged - all without InDesign", "\(made) \(arr) \(core.instantPages()) \(env.actions)")
            _ = core.groupAction("split", ["binder": BDCore.instantID, "id": gid])
            let afterSplit = core.instantPages()
            _ = core.instantRemove([ids[1]])
            let made2 = core.groupAction("make", ["binder": BDCore.instantID, "ids": [ids[0], ids[2]], "layout": "4up"])
            let gid2 = BD.str(made2["id"])
            check("T-BD-23", afterSplit == [ids[3], ids[2], ids[0], ids[1]] && core.instantPages() == [ids[3], gid2]
                  && core.find(ids[1])?.s("status") == "removed" && env.actions.isEmpty,
                  "Instant Binder: split back into singles in place, a page taken out (its photo untouched)", "\(afterSplit) \(core.instantPages())")
            let pagesBefore = core.instantPages()
            let b = try core.instantGenerate("Gala Binder")
            let pdf = BD.join(out, "Combined/Gala Binder.pdf")
            check("T-BD-24", b.strings("pages") == pagesBefore && b.s("status") == "closed" && b.s("combined") == pdf && env.files.contains(pdf)
                  && env.actions.filter { $0 == "make" }.count == 2 && !env.actions.contains("make+pdf") && env.actions.contains("binder_export+pdf")
                  && core.instantPages().isEmpty && core.find(ids[3])?.s("status") == "done" && core.find(ids[3])?.s("binder") == b.s("id")
                  && core.st.currentBinder != b.s("id") && b.s("indd") == BD.join(out, "Gala Binder.indd"),
                  "Generate: InDesign makes the binder page by page with the photos where they are, then one combined PDF; the draft is done",
                  "\(b.strings("pages")) vs \(pagesBefore) \(b.s("combined")) \(env.actions)")
            var threw = false
            do { _ = try core.instantGenerate("") } catch { threw = true }
            _ = core.instantAdd([BD.join(inp, "20261010_IAS Anniv_Public Speaker_0LA0001.jpg")])
            let b2 = try core.instantGenerate("Gala Binder")
            check("T-BD-25", threw && b2.s("name") == "Gala Binder_2" && b2.s("combined") == BD.join(out, "Combined/Gala Binder_2.pdf")
                  && env.files.contains(pdf) && core.api("/api/kind", ["kind": "live"]).map { BD.truthy($0["ok"]) } == true && !core.instantOn,
                  "Generate twice: nothing to generate is refused; a second binder never overwrites the first", "\(b2.s("name")) \(b2.s("combined"))")
        } catch {
            check("T-BD-24", false, "Generate", "\(error)")
        }
        print("PASSED \(passed) FAILED \(failed)")
        return failed == 0 ? 0 : 1
    }

    static func fsize(_ p: String) -> Int64 {
        return ((try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
