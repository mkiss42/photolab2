// DLSelfTest.swift - Deliver plugin: `--selftest <fixture folder>` (CI; tools/build.sh makes the fixture:
// in/A.NEF, in/A.JPG, in/B.CR2, in/C.dng, in/notes.txt, in/.hidden.jpg, out/A_Inet.jpg).
// Formats, names, clashes, the scripts, the DNG arguments and whole drops through the runner with a
// stand-in Photoshop, DNG Converter and PhotoLab: nothing is written anywhere. Foundation only.

import Foundation

final class DLFakeEnv: DLEnv {
    var files = Set<String>()
    var scripts: [String] = []
    var dngRuns: [[String]] = []
    var trashed: [String] = []
    var logs: [String] = []
    var photoshopFails = false
    var hasDNG = true
    var steps: [String] = []
    var closed: [Int] = []
    var onStep: ((String) -> Void)? = nil
    private var nextID = 100

    func exists(_ path: String) -> Bool { return files.contains(path) }
    func photoshop(_ script: String, app: String, timeout: Int) -> (answer: String?, error: String?) {
        scripts.append(script)
        // The call is the script's last line: dlOpen({job}); dlAdjust({job}, id); dlSave({job}, id); dlClose(id);
        guard let last = script.split(separator: "\n").last.map(String.init), let paren = last.firstIndex(of: "(") else { return (nil, "no call") }
        let fn = String(last[..<paren])
        steps.append(fn)
        onStep?(fn)
        if fn == "dlClose" {
            if let id = Int(last[last.index(after: paren)...].replacingOccurrences(of: ");", with: "")) { closed.append(id) }
            return ("{\"ok\":true}", nil)
        }
        if photoshopFails && fn == "dlOpen" { nextID += 1; return ("{\"ok\":false,\"error\":\"The action could not be played\"}", nil) }
        var body = String(last[last.index(after: paren)...]).replacingOccurrences(of: ");", with: "")
        if let comma = body.range(of: "}, ", options: .backwards) { body = String(body[..<comma.lowerBound]) + "}" }
        guard let j = DLScripts.parse(body), let out = j["out"] as? String else { return (nil, "no job") }
        if fn == "dlOpen" { nextID += 1; return ("{\"ok\":true,\"id\":\(nextID)}", nil) }
        if fn == "dlSave" { files.insert(out); return ("{\"ok\":true,\"width\":3600,\"height\":2400}", nil) }
        return ("{\"ok\":true}", nil)
    }
    func dngConverter() -> String? { return hasDNG ? "/Applications/Adobe DNG Converter.app/Contents/MacOS/Adobe DNG Converter" : nil }
    func runDNG(_ exe: String, _ args: [String], timeout: Int) -> (status: Int32, error: String) {
        dngRuns.append(args)
        if let d = args.firstIndex(of: "-d"), let o = args.firstIndex(of: "-o") { files.insert((args[d + 1] as NSString).appendingPathComponent(args[o + 1])) }
        return (0, "")
    }
    func makeFolders(_ paths: [String]) -> String? { return nil }
    func trash(_ paths: [String]) -> String? { trashed += paths; for p in paths { files.remove(p) }; return nil }
    func log(_ text: String, warn: Bool) { logs.append(text) }
}

enum DLSelfTest {
    static var passed = 0, failed = 0

    static func check(_ code: String, _ what: String, _ ok: Bool, _ detail: String = "") {
        if ok { passed += 1; print("PASS \(code) \(what)") } else { failed += 1; print("FAIL \(code) \(what)" + (detail.isEmpty ? "" : " -- " + detail)) }
    }

    static func run(_ fixture: String) -> Int32 {
        let inDir = (fixture as NSString).appendingPathComponent("in"), outDir = (fixture as NSString).appendingPathComponent("out")
        let fm = FileManager.default
        func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
        func f(_ id: String) -> DLFormat { return DLFormat.builtIn.first { $0.id == id }! }

        // 1 the seven formats as the user listed them
        let b = DLFormat.builtIn
        check("T-DL-1", "seven built-in formats with the user's settings and suffixes",
              b.map { $0.name } == ["DNG", "JPG_Inet", "JPG_Print", "JPG_Light", "PSD_Smart", "PSD_Flat", "PSD_CMYK Flat"]
                && f("jpg-inet").colorSpace == "sRGB" && f("jpg-inet").quality == 12 && f("jpg-inet").longSide == 3600 && f("jpg-inet").suffix == "_Inet"
                && f("jpg-print").colorSpace == "AdobeRGB" && f("jpg-print").longSide == 0 && f("jpg-print").suffix == ""
                && f("jpg-light").quality == 10 && f("jpg-light").longSide == 3000 && f("jpg-light").suffix == ""
                && f("psd-smart").smartObject && f("psd-smart").bits == 16 && f("psd-smart").suffix == "_Layer"
                && f("psd-flat").flatten && f("psd-flat").bits == 16 && f("psd-flat").suffix == "_Flat"
                && f("psd-cmyk").suffix == "_CMYK_Flat" && f("dng").compatibility == "7.1" && f("dng").preview == "full" && f("dng").fastLoad)

        // 2 settings: saved and read back; a broken file or an unknown format falls back safely
        var s = DLSettings()
        var mine = DLFormat(id: "x1", name: "JPG_Web small", kind: .jpg)
        mine.quality = 8; mine.longSide = 1200; mine.suffix = "_sm"; mine.colorSpace = "sRGB"
        s.formats.append(mine); s.current = "x1"; s.outputFolder = "/Volumes/Share/Job/Out"
        let saved = s.json
        let oldRead = DLSettings.read
        DLSettings.read = { _ in saved.data(using: .utf8) }
        let back = DLSettings.load()
        DLSettings.read = { _ in "not json".data(using: .utf8) }
        let broken = DLSettings.load()
        DLSettings.read = { _ in "{\"formats\":[{\"name\":\"\",\"kind\":\"jpg\"},{\"name\":\"Odd\",\"kind\":\"gif\"}],\"current\":\"gone\"}".data(using: .utf8) }
        let odd = DLSettings.load()
        DLSettings.read = oldRead
        check("T-DL-2", "formats, the chosen one and the output folder are saved and read back; a broken or odd settings file gives the built-in formats",
              back.formats == s.formats && back.current == "x1" && back.outputFolder == "/Volumes/Share/Job/Out"
                && broken.formats == DLFormat.builtIn && odd.formats == DLFormat.builtIn && odd.current == "dng")

        // 3 what a drop holds: pictures in files and folders (one level), no hidden files or other files
        let pics = DLPlan.pictures([inDir, (outDir as NSString).appendingPathComponent("A_Inet.jpg")], isDir: isDir,
                                   list: { (try? fm.contentsOfDirectory(atPath: $0)) ?? [] })
        check("T-DL-3", "a dropped folder gives its pictures; text and hidden files are left out",
              pics.map { DLRunner.name($0) } == ["A.JPG", "A.NEF", "B.CR2", "C.dng", "A_Inet.jpg"], pics.map { DLRunner.name($0) }.joined(separator: ","))

        let exists: (String) -> Bool = { fm.fileExists(atPath: $0) }
        let inPics = Array(pics.prefix(4))
        // 4 names (the user's rule): same name, the format's suffix before the extension
        let inet = DLPlan.make(inPics, format: f("jpg-inet"), outDir: outDir, exists: exists)
        let flat = DLPlan.make(inPics, format: f("psd-flat"), outDir: outDir, exists: exists)
        let smart = DLPlan.make([inPics[1]], format: f("psd-smart"), outDir: outDir, exists: exists)
        let cmyk = DLPlan.make([inPics[1]], format: f("psd-cmyk"), outDir: outDir, exists: exists)
        let printPlan = DLPlan.make([inPics[2]], format: f("jpg-print"), outDir: outDir, exists: exists)
        let names = { (p: DLPlan) in p.items.map { DLRunner.name($0.target) } }
        check("T-DL-4", "names: _Inet, _Layer, _Flat, _CMYK_Flat before the extension; JPG_Print and JPG_Light keep the name",
              names(smart) == ["A_Layer.psd"] && names(cmyk) == ["A_CMYK_Flat.psd"] && names(printPlan) == ["B.jpg"]
                && names(flat) == ["A_Flat.psd", "A_Flat 2.psd", "B_Flat.psd", "C_Flat.psd"]
                && DLPlan.make([inPics[2]], format: f("jpg-light"), outDir: outDir, exists: exists).items.map { DLRunner.name($0.target) } == ["B.jpg"],
              names(flat).joined(separator: ","))

        // 5 clashes: one already in the folder; two dropped pictures with one name (A.NEF + A.JPG)
        check("T-DL-5", "an output already in the folder is a clash; a second picture of the same name in the drop gets \" 2\"",
              names(inet) == ["A_Inet.jpg", "A_Inet 2.jpg", "B_Inet.jpg", "C_Inet.jpg"] && inet.items[0].clash && !inet.items[1].clash
                && inet.items[1].renamedInDrop && !inet.items[2].clash, names(inet).joined(separator: ","))
        var kb = inet; kb.keepBoth(exists: exists)
        var sk = inet; sk.skipClashes()
        check("T-DL-6", "Keep both gives the clash a free name; Skip leaves it out",
              names(kb) == ["A_Inet 3.jpg", "A_Inet 2.jpg", "B_Inet.jpg", "C_Inet.jpg"] && !kb.items.contains { $0.clash }
                && names(sk) == ["A_Inet 2.jpg", "B_Inet.jpg", "C_Inet.jpg"] && sk.skipped.count == 1, names(kb).joined(separator: ","))

        // 7 DNG: raws only; never a JPG, a text file or a DNG
        let dngPlan = DLPlan.make(inPics, format: f("dng"), outDir: outDir, exists: exists)
        check("T-DL-7", "DNG: only camera raw files are converted (A.NEF, B.CR2); the JPG and the DNG are skipped with a reason",
              names(dngPlan) == ["A.dng", "B.dng"] && dngPlan.skipped.map { $0.0 } == ["A.JPG", "C.dng"], names(dngPlan).joined(separator: ","))
        let args = DLScripts.dngArgs(f("dng"), source: "/Volumes/Share/Job/A.NEF", outDir: "/Volumes/Share/Out", name: "A.dng")
        check("T-DL-8", "DNG Converter: compressed, Camera Raw 7.1 and later, full-size preview, fast load data, nothing else",
              args == ["-c", "-cr7.1", "-p2", "-fl", "-d", "/Volumes/Share/Out", "-o", "A.dng", "/Volumes/Share/Job/A.NEF"], args.joined(separator: " "))

        // 9 Photoshop jobs
        let j1 = DLScripts.job(f("jpg-inet"), source: "/a/A.NEF", target: "/o/A_Inet.jpg")
        let j2 = DLScripts.job(f("psd-smart"), source: "/a/A.NEF", target: "/o/A_Layer.psd")
        let j3 = DLScripts.job(f("psd-flat"), source: "/a/A.NEF", target: "/o/A_Flat.psd")
        var c = f("psd-cmyk"); c.actionSet = "Lab Actions"; c.actionName = "CMYK for print"
        let j4 = DLScripts.job(c, source: "/a/A.NEF", target: "/o/A_CMYK_Flat.psd")
        let j5 = DLScripts.job(f("jpg-light"), source: "/a/A.NEF", target: "/o/A.jpg")
        check("T-DL-9", "Photoshop jobs: sRGB q12 8-bit 3600 flattened to preserve appearance; Adobe RGB 16-bit smart object with layers; flattened 16-bit; the CMYK action, colour kept; q10 3000",
              j1["color"] as? String == "sRGB IEC61966-2.1" && j1["quality"] as? Int == 12 && j1["bits"] as? Int == 8 && j1["longSide"] as? Int == 3600 && j1["flatten"] as? Bool == true
                && j1["flattenConvert"] as? Bool == true && j5["flattenConvert"] as? Bool == false && j3["flattenConvert"] as? Bool == false
                && j2["smart"] as? Bool == true && j2["flatten"] as? Bool == false && j2["bits"] as? Int == 16 && j2["color"] as? String == "Adobe RGB (1998)"
                && j3["smart"] as? Bool == false && j3["flatten"] as? Bool == true && j3["bits"] as? Int == 16 && j3["longSide"] as? Int == 0
                && j4["actionName"] as? String == "CMYK for print" && j4["actionSet"] as? String == "Lab Actions" && j4["color"] as? String == "" && j4["bits"] as? Int == 0
                && j5["quality"] as? Int == 10 && j5["longSide"] as? Int == 3000 && j5["color"] as? String == "Adobe RGB (1998)")
        let sc = DLScripts.stepScript(.save, DLScripts.job(f("jpg-inet"), source: "/Volumes/Share/Caf\u{00E9} \"Job\"/A.NEF", target: "/o/A_Inet.jpg"), id: 7)
        check("T-DL-10", "the script never saves over anything: Save As a copy, close without saving, never enlarge; flatten-to-preserve-appearance via Convert to Profile; names as plain ASCII",
              sc.contains("doc.saveAs(out, o, true") && sc.contains("SaveOptions.DONOTSAVECHANGES") && sc.contains("if (out.exists) throw")
                && sc.contains("Math.max(w, h) > J.longSide") && sc.contains("Caf\\u00e9") && !sc.unicodeScalars.contains { $0.value > 127 }
                && !sc.contains("doc.save()") && sc.contains("putBoolean(cTID('Fltt'), true)") && sc.contains("sTID('convertToProfile')")
                && sc.hasSuffix(", 7);\n") && sc.contains("\ndlSave({"))
        let asc = DLScripts.appleScript("say(\"hi\")", photoshop: "", timeout: 900)
        check("T-DL-11", "AppleScript: Photoshop by application id, the script quoted, a time limit",
              asc.contains("tell application id \"com.adobe.Photoshop\"") && asc.contains("do javascript \"say(\\\"hi\\\")\"") && asc.contains("with timeout of 900 seconds"))

        // 12 whole drops through the runner
        let env = DLFakeEnv()
        env.files = Set(inPics + [(outDir as NSString).appendingPathComponent("A_Inet.jpg")])
        let r1 = DLRunner(env: env, format: f("jpg-inet"), photoshopApp: "").run(inet, outDir: outDir, replace: false)
        check("T-DL-12", "a drop with Skip: three made by Photoshop (open, adjust, save each), the clash skipped, nothing trashed",
              r1.made.count == 3 && r1.skipped.count == 1 && env.trashed.isEmpty && env.scripts.count == 9 && r1.failed.isEmpty
                && env.steps == ["dlOpen", "dlAdjust", "dlSave", "dlOpen", "dlAdjust", "dlSave", "dlOpen", "dlAdjust", "dlSave"], r1.summary)
        let env2 = DLFakeEnv()
        env2.files = env.files.subtracting(r1.made)
        let r2 = DLRunner(env: env2, format: f("jpg-inet"), photoshopApp: "").run(inet, outDir: outDir, replace: true)
        check("T-DL-13", "a drop with Replace: the old output goes to the Trash first, then all four are made",
              r2.made.count == 4 && env2.trashed == [(outDir as NSString).appendingPathComponent("A_Inet.jpg")], r2.summary)
        let env3 = DLFakeEnv(); env3.files = Set(inPics); env3.photoshopFails = true
        let r3 = DLRunner(env: env3, format: f("psd-flat"), photoshopApp: "").run(flat, outDir: outDir, replace: false)
        let env4 = DLFakeEnv(); env4.files = Set(inPics)
        let r4 = DLRunner(env: env4, format: f("dng"), photoshopApp: "").run(dngPlan, outDir: outDir, replace: false)
        let env5 = DLFakeEnv(); env5.files = Set(inPics); env5.hasDNG = false
        let r5 = DLRunner(env: env5, format: f("dng"), photoshopApp: "").run(dngPlan, outDir: outDir, replace: false)
        check("T-DL-14", "Photoshop errors are reported per picture (nothing left open); DNG runs DNG Converter only for raws; no DNG Converter: nothing runs",
              r3.failed.count == 4 && r3.made.isEmpty && !env3.steps.contains("dlSave") && r4.made.count == 2 && env4.dngRuns.count == 2 && env4.scripts.isEmpty
                && r5.failed.count == 2 && env5.dngRuns.isEmpty, "\(r3.summary) \(r4.summary) \(r5.summary)")
        let envS = DLFakeEnv()
        let rs = DLRunner(env: envS, format: f("jpg-print"), photoshopApp: "")
        rs.cancelled = { envS.steps.filter { $0 == "dlSave" }.count >= 2 }
        let r6 = rs.run(DLPlan.make(inPics, format: f("jpg-print"), outDir: "/o", exists: { _ in false }), outDir: "/o", replace: false)
        let logs = env.logs + env2.logs + env3.logs + env4.logs + env5.logs
        check("T-DL-15", "Stop: the rest is left; the logs are ASCII and name no file or folder",
              r6.stopped && r6.made.count == 2 && r6.skipped.count == 2
                && !logs.contains { l in l.unicodeScalars.contains { $0.value > 127 } || l.contains("A.NEF") || l.contains("A_Inet") || l.contains("/") },
              logs.joined(separator: " | "))

        // 17 alpha.64: Stop in the middle of a picture - the step running ends, the document is closed unsaved,
        // the queue shows it and the rest as stopped
        let env7 = DLFakeEnv()
        var stopNow = false
        env7.onStep = { fn in if fn == "dlAdjust" && env7.steps.filter({ $0 == "dlAdjust" }).count == 2 { stopNow = true } }
        var states: [String: DLItemState] = [:]
        let r7runner = DLRunner(env: env7, format: f("jpg-print"), photoshopApp: "")
        r7runner.cancelled = { stopNow }
        r7runner.itemState = { states[DLRunner.name($0)] = $1 }
        let p7 = DLPlan.make(["/a/A.NEF", "/a/B.NEF", "/a/C.NEF"], format: f("jpg-print"), outDir: "/o", exists: { _ in false })
        let r7 = r7runner.run(p7, outDir: "/o", replace: false)
        check("T-DL-17", "Stop during a picture: no save for it, its document closed without saving, the rest not started; queue states done/stopped",
              r7.stopped && r7.made == ["/o/A.jpg"] && env7.steps == ["dlOpen", "dlAdjust", "dlSave", "dlOpen", "dlAdjust", "dlClose"]
                && env7.closed == [102] && states["A.NEF"] == .done && states["B.NEF"] == .stopped && states["C.NEF"] == .stopped,
              env7.steps.joined(separator: ",") + " closed \(env7.closed)")

        // 18 alpha.64: PSD_Flat replaces "_Layer"; other formats and other names unchanged
        let fl = DLPlan.make(["/a/Shot_Layer.psd", "/a/Shot_layer.psd", "/a/_Layer.psd", "/a/Plain.psd"], format: f("psd-flat"), outDir: "/o", exists: { _ in false })
        let inl = DLPlan.make(["/a/Shot_Layer.psd"], format: f("jpg-inet"), outDir: "/o", exists: { _ in false })
        check("T-DL-18", "PSD_Flat: Shot_Layer.psd -> Shot_Flat.psd (any case); a name that is only \"_Layer\" keeps it; JPG_Inet keeps _Layer",
              names(fl) == ["Shot_Flat.psd", "Shot_Flat 2.psd", "_Layer_Flat.psd", "Plain_Flat.psd"] && names(inl) == ["Shot_Layer_Inet.jpg"]
                && f("psd-flat").replaces == "_Layer" && f("jpg-inet").replaces == "", names(fl).joined(separator: ","))

        // 19 alpha.64: settings from alpha.60 (no new keys) get the built-in values for them
        DLSettings.read = { _ in "{\"formats\":[{\"id\":\"jpg-inet\",\"name\":\"JPG_Inet\",\"kind\":\"jpg\",\"colorSpace\":\"sRGB\"},{\"id\":\"psd-flat\",\"name\":\"PSD_Flat\",\"kind\":\"psd\"},{\"id\":\"mine\",\"name\":\"Mine\",\"kind\":\"jpg\"}]}".data(using: .utf8) }
        let old = DLSettings.load()
        DLSettings.read = oldRead
        check("T-DL-19", "older settings: JPG_Inet flattens on conversion, PSD_Flat replaces _Layer, the user's own format neither",
              old.formats[0].flattenOnConvert && old.formats[1].replaces == "_Layer" && !old.formats[2].flattenOnConvert && old.formats[2].replaces == "")

        // 16 the fixture is untouched
        let after = (try? fm.contentsOfDirectory(atPath: inDir))?.sorted() ?? []
        check("T-DL-16", "the dropped pictures and the output folder were not changed",
              after == [".hidden.jpg", "A.JPG", "A.NEF", "B.CR2", "C.dng", "notes.txt"]
                && ((try? fm.contentsOfDirectory(atPath: outDir))?.sorted() ?? []) == ["A_Inet.jpg"], after.joined(separator: ","))

        // 20 alpha.142: PhotoLab's look in plugin windows (PluginStyler)
        let look = DLLookCheck.run()
        check("T-DL-20", "PhotoLab's look: labels in the theme's text colours (coloured ones kept), fields on its field background, button titles in its text colour (not the default button)",
              look.0, look.1)

        print(failed == 0 ? "PASSED \(passed) Deliver checks" : "FAILED \(failed) of \(passed + failed) Deliver checks")
        return failed == 0 ? 0 : 1
    }
}
