// APSelfTest.swift - Approved plugin: its own check at every build (CI), on a made-up folder (tools/build.sh makes
// it) and with a stand-in PhotoLab that changes nothing: names, the approval text, twins, picture digests, copies
// grouped, Elvis values, settings, and an approval's preparation stopping safely before anything would change.

import Foundation

/// A PhotoLab that answers but changes nothing (and remembers what it was asked).
final class APStandIn: APServices {
    var hostProtocol: Int { return 5 }
    var asked: [String] = []
    var shared: [String: String] = [:]
    func writeShared(_ path: String, _ text: String) -> Bool { asked.append("write"); shared[path] = text; return true }
    func appendShared(_ path: String, _ text: String) -> Bool { asked.append("append"); shared[path, default: ""] += text; return true }
    func metaRead(_ files: [String]) -> [String: J] { var o: [String: J] = [:]; for f in files { o[f] = ["rating": 0, "caption": "x"] }; return o }
    func metaWrite(_ items: [J]) -> J { asked.append("metaWrite"); return ["error": "stand-in"] }
    func renameFile(_ path: String, _ name: String) throws -> String { asked.append("rename"); throw APError("stand-in") }
    func copy(_ sources: [String], into: String, conflict: String, progress: ((Int64, Int64) -> Void)?, cancelled: @escaping () -> Bool) -> J {
        asked.append("copy"); return ["done": [J](), "failed": sources.map { ["path": $0, "why": "stand-in"] }]
    }
    func moveTo(_ path: String, folder: String, name: String) throws -> String { asked.append("moveTo"); throw APError("stand-in") }
    func makeFolders(_ paths: [String]) throws { asked.append("makeFolders") }
    func trash(_ paths: [String]) -> J { asked.append("trash"); return ["done": [String](), "failed": [J]()] }
    func download(_ url: URL, headers: [String: String], folder: String, name: String, size: Int64?, progress: ((Int64, Int64) -> Void)?,
                  cancelled: @escaping () -> Bool) throws -> String { asked.append("download"); throw APError("stand-in") }
    func find(_ roots: [String], contains: String, types: [String], skip: [String], skipNames: [String], progress: ((Int, Int) -> Void)?,
              cancelled: @escaping () -> Bool) -> J { return ["items": [J](), "scanned": 0] }
    func archivesFind(_ text: String, types: [String]) -> J { return ["items": [J](), "indexes": 0] }
    func picture(_ path: String, maxPixels: Int) -> Data? { return nil }
    func reveal(_ path: String, open: Bool) {}
    func foldersChanged(_ folders: [String]) {}
    func log(_ text: String, warn: Bool) {}
    func credential(name: String, purpose: String, reenter: Bool, message: String?) throws -> (String, String) { throw APError("no login in the self-test") }
    func loginStatus(_ name: String) -> J { return ["saved": false] }
    func loginSave(_ name: String, user: String, password: String?) throws {}
    func openFile(_ path: String, photoshop: Bool, preview: Bool) throws {}
    func choose(_ options: J) -> [String] { return [] }
    func copyText(_ text: String) -> Bool { return false }
}

enum APSelfTest {
    static var failed = 0, passed = 0

    static func check(_ code: String, _ what: String, _ ok: Bool, _ detail: String = "") {
        if ok { passed += 1; print("PASS \(code) \(what)") } else { failed += 1; print("FAIL \(code) \(what)\(detail.isEmpty ? "" : " - " + detail)") }
    }

    static func run(_ fixture: String) -> Int32 {
        let tw = AP.join(fixture, "twins"), dg = AP.join(fixture, "digest"), fl = AP.join(fixture, "flow")

        // names and the text
        let an = try? APNames.approvedName("20251023_Event_ABC1234.psd", "JS")
        check("T-AP-1", "approval names: suffix added before the extension, found again, taken off, refused twice; initials rules",
              an == "20251023_Event_ABC1234_JS Appd.psd" && APNames.hasApprovalSuffix(an ?? "") && !APNames.hasApprovalSuffix("A_B.psd")
                && APNames.originalName(an ?? "") == "20251023_Event_ABC1234.psd" && (try? APNames.approvedName(an ?? "", "JS")) == nil
                && APNames.hasApprovalSuffix("x_abcdef appd.PSD") && !APNames.hasApprovalSuffix("x_abcdefg Appd.psd")
                && APNames.validInitials("JS") && !APNames.validInitials("J S") && !APNames.validInitials("J_S") && !APNames.validInitials("ABCDEFG"),
              "\(an ?? "nil")")
        let text = APNames.approvalText(terminal: " JS ", property: "Event Name", date: "2026-12-08", notes: "line one\r\nline two\n")
        check("T-AP-2", "Special Instructions text: terminal, property, MM/DD/YYYY, notes on new lines",
              text == "Approved by JS for Event Name on 12/08/2026.\nline one\nline two", text)

        // twins (headers read from made-up files)
        let t1 = APNames.localTwin(AP.join(tw, "X_ABC1.psb")), t2 = APNames.localTwin(AP.join(tw, "Y_ABC2.psb"))
        let t3 = APNames.localTwin(AP.join(tw, "Z_ABC3.psb")), t4 = APNames.localTwin(AP.join(tw, "X_ABC1_Flat.psd"))
        let t5 = APNames.localTwin(AP.join(tw, "W_ABC5.psd"))
        check("T-AP-3", "twins: a PSB finds its _Flat PSD, a lone PSB is missing one, a PSB named .psd is refused, the flat PSD finds its PSB, a plain PSD has none",
              AP.str(t1["state"]) == "found" && AP.base(AP.str(t1["twin"])) == "X_ABC1_Flat.psd" && AP.str(t2["state"]) == "missing"
                && AP.str(t3["state"]) == "missing" && AP.strs(t3["invalid"]).first?.contains("really a PSB") == true
                && AP.str(t4["state"]) == "found" && AP.base(AP.str(t4["twin"])) == "X_ABC1.psb" && AP.str(t5["state"]) == "none"
                && APNames.baseStem("A_B_Flattened_JS Appd.psd") == "a_b" && APNames.baseStem("Flat.psd") == "flat",
              "\(AP.json(t1)) \(AP.json(t3))")

        // picture digests
        let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 1, 2, 0xFF, 0xE1, 0, 6, 9, 9, 9, 9, 0xFF, 0xDB, 0, 3, 7, 0xFF, 0xDA, 0, 2, 5, 6, 0xFF, 0xD9]
        var meta = jpeg; meta[12] = 1; meta.insert(contentsOf: [0xFF, 0xED, 0, 3, 4], at: 2)
        var pix = jpeg; pix[pix.count - 4] = 0x55
        let d0 = APVerify.jpegDigest(jpeg)
        let pa = APVerify.psdDigest(AP.join(dg, "a.psd")), pb = APVerify.psdDigest(AP.join(dg, "b.psd")), pc = APVerify.psdDigest(AP.join(dg, "c.psd"))
        check("T-AP-4", "picture digests: a JPEG's EXIF/XMP/IPTC change keeps it, a changed scan byte doesn't; a PSD's resources change keeps it, a changed layer byte doesn't",
              d0 != nil && d0 == APVerify.jpegDigest(meta) && d0 != APVerify.jpegDigest(pix) && pa != nil && pa == pb && pa != pc,
              "\(String(describing: d0)) \(String(describing: pa)) \(String(describing: pb)) \(String(describing: pc))")
        check("T-AP-5", "Special Instructions read back: exact, or an IPTC copy cut at 256 bytes",
              APVerify.sameInstructions("a\r\nb", "a\nb") && !APVerify.sameInstructions("a", "b")
                && APVerify.sameInstructions(String(repeating: "x", count: 256), String(repeating: "x", count: 300)) && !APVerify.sameInstructions("", "y"))

        // copies grouped
        var assets: [J] = [
            ["id": "L:1", "source": "local", "name": "A.psd", "type": "psd", "size": 10, "hash": "h1"],
            ["id": "L:2", "source": "local", "name": "A copy.psd", "type": "psd", "size": 10, "hash": "h1"],
            ["id": "E:3", "source": "elvis", "name": "A.psd", "type": "psd", "size": 10],
            ["id": "L:4", "source": "local", "name": "B.psd", "type": "psd", "size": 11, "hash": "h2"],
            ["id": "E:5", "source": "elvis", "name": "B.psd", "type": "psd", "size": 12]]
        APSearchJob.regroup(&assets)
        check("T-AP-6", "copies: same content grouped as identical, Elvis with the same name and size probable, same name different size flagged",
              AP.str(assets[0]["link"]) == "identical" && AP.str(assets[1]["link"]) == "identical" && AP.str(assets[0]["group"]) == AP.str(assets[1]["group"])
                && AP.str(assets[2]["link"]) == "probable" && AP.str(assets[2]["group"]) == AP.str(assets[0]["group"])
                && AP.truthy(assets[3]["name_conflict"]) && AP.truthy(assets[4]["name_conflict"]) && AP.isNull(assets[4]["group"]),
              AP.json(assets))

        // Elvis values and the restricted client
        check("T-AP-7", "Elvis: values compared as numbers / true-false / text, the comment check, checkbox values, query escaping",
              APElvis.sameValue(5, "5.0") && APElvis.sameValue("True", true) && !APElvis.sameValue("Final", "final ")
                && APElvis.fieldOK("approval_comment", "Approved by JS for X", "other", looseComment: true)
                && (APElvis.coerce("archive_reserved", "True", ["archive_reserved"]) as? Bool) == true && (APElvis.coerce("status", "True", []) as? String) == "True"
                && APElvis.esc("_ABC 12") == "_ABC\\ 12" && APElvis.q("a\"b") == "\"a\\\"b\"")
        // alpha.167: no Elvis client of its own any more - an unlisted field is refused before PhotoLab is asked;
        // PhotoLab's refusals arrive as "blocked"
        var refused = false
        if let c = try? APElvis() {
            do { try c.updateMetadata("1", ["cf_other": "x"]) } catch let e as APElvisError { refused = e.kind == "blocked" } catch {}
        }
        refused = refused && APElvis.error("Not done: you chose not to (PhotoLab's confirmation).", PluginProtocol.Code.failed).kind == "blocked"
            && APElvis.error("PhotoLab is not logged in to Elvis", PluginProtocol.Code.failed).kind == "auth"
            && APElvis.error("This asset is archived. You need to restore it first.", PluginProtocol.Code.failed).kind == "blocked"
        check("T-AP-8", "Elvis through PhotoLab: an unlisted field is refused before PhotoLab is asked; PhotoLab's refusals and logins understood", refused)

        // settings
        let merged = APStore.merge(["elvis_fields": ["status": " cf_Status\u{200b} "], "final_dir": "/Volumes/Share/Job"])
        check("T-AP-9", "settings: saved values over the defaults, field names cleaned, Archives searched by default",
              AP.str((merged["elvis_fields"] as? J)?["status"]) == "cf_Status" && AP.str((merged["elvis_fields"] as? J)?["rating"]) == "rating"
                && AP.str(merged["final_dir"]) == "/Volumes/Share/Job" && (merged["search_archives"] as? Bool) == true)

        // preparing stops safely: nothing is asked to change before a verified backup exists
        let stand = APStandIn()
        APStore.dir = AP.join(fixture, "store")
        let store = APStore(services: stand)
        store.load()
        let txn = APTxn(store: store, services: stand, elvis: { nil })
        let job = APJob()
        func target(_ name: String) -> J {
            let p = AP.join(fl, name)
            var a = APSearchJob.localAsset(p, "Test") ?? ["id": "L:" + name, "source": "local", "name": name, "path": p, "type": APNames.kind(name)]
            a["status"] = "verified"
            return ["asset": a]
        }
        let setup: J = ["property": "Test", "date": "2026-12-08", "terminal": "JS", "initials": "JS", "notes": ""]
        let sum = txn.prepare(session: "S1", setup: setup, targets: [target("link.psd"), target("conf_ABC8.jpg"), target("plain_ABC9.jpg"), target("lone_ABC7.psb")], job: job)
        let its = sum["items"] as? [J] ?? []
        func why(_ i: Int) -> String { return i < its.count ? AP.str(its[i]["error"]) : "" }
        check("T-AP-10", "prepare: a link and a name already taken are refused, a PSB on its own waits for its twin, a file whose backup can't be made stops there; nothing was changed",
              its.count == 4 && its.prefix(3).allSatisfy({ AP.str($0["status"]) == "blocked" }) && AP.str(its.last?["status"]) == "attention"
                && why(0).contains("symbolic link") && why(1).contains("Naming conflict")
                && why(2).contains("backup couldn't be made") && why(3).contains("no flattened PSD twin")
                && !stand.asked.contains("metaWrite") && !stand.asked.contains("rename") && !stand.asked.contains("trash") && !stand.asked.contains("moveTo")
                && AP.str((sum["txn"] as? J)?["state"]) == "blocked",
              its.map { AP.str($0["error"]) }.joined(separator: " | "))
        check("T-AP-11", "state and the audit trail are saved through PhotoLab (state.json replaced whole, audit.jsonl only added to)",
              stand.shared[APStore.statePath]?.contains("conf_ABC8") == true && stand.shared[APStore.auditPath]?.contains("\"k\":\"journal\"") == true
                && stand.shared[APStore.auditPath]?.contains("\"k\":\"event\"") == true)

        print(failed == 0 ? "PASSED \(passed) Approved checks" : "FAILED \(failed) of \(passed + failed) Approved checks")
        return failed == 0 ? 0 : 1
    }
}
