// IBSelfTest.swift - InstaBinder: `--selftest <fixture folder>` (CI; tools/build.sh makes the fixture:
// in/20261204_Job_DSC_0002.jpg, in/20261204_Job_DSC_0001.JPG, in/20261204_Job_DSC_0010.tif, in/notes.txt,
// in/.hidden.jpg, in/sub/inner.jpg). Shot names, drop zones, layouts, page geometry against BinderDrop's,
// captions, page moves, the working file and dropped folders. Nothing is written anywhere.

import Foundation
import CoreGraphics

enum IBSelfTest {
    static func run(_ fixture: String) -> Int32 {
        var passed = 0, failed = 0
        func check(_ code: String, _ what: String, _ ok: Bool, _ detail: String = "") {
            if ok { passed += 1; print("PASS \(code) \(what)") } else { failed += 1; print("FAIL \(code) \(what) - \(detail)") }
        }

        // T-IB-1 shot names: every camera scheme in docs/INSTABINDER.md (invented names)
        let shots: [(String, String)] = [
            ("20261204_Category_Sub_DSC_1234.psd", "DSC_1234"), ("20261204_Category_Sub_DSC1234.jpg", "DSC1234"),
            ("20261204_Category_Sub__DSC1234.jpg", "DSC1234"), ("Job_DSC01234.JPG", "DSC01234"), ("IMG_1234.jpg", "IMG_1234"),
            ("Job_IMG_E1234.jpg", "IMG_E1234"), ("P1234567.jpg", "P1234567"), ("Job_PA041234.jpg", "PA041234"),
            ("Job_B0001234.tif", "B0001234"), ("Job_AB21234.psd", "AB21234"), ("Job_DJI_0042.jpg", "DJI_0042"),
            ("Job_DJI_20261204143012_0007_D.jpg", "143012_0007_D"), ("Job_DJI_20261204143012_0007.JPG", "143012_0007"),
            ("GX010123.jpg", "GX010123"), ("Job_L1001234.jpg", "L1001234"), ("20261010_Some Event_Speaker_0LA0001.jpg", "0LA0001"),
            ("20261204_Category_0042.jpg", "0042"), ("20261204_Job.jpg", "1204_Job"), ("20261204_Job_DSC_1234 copy 2.psd", "DSC_1234"),
            ("20261204_Job_DSC_1234-Edit.tif", "DSC_1234"), ("20261204_Job_DSCF1234.jpg", "DSCF1234"), ("20261204_Job_SDIM1234.tif", "SDIM1234"),
            ("20261204_Job_IMGP1234.jpg", "IMGP1234"), ("20261204_Job_GOPR1234.jpg", "GOPR1234"),
        ]
        let wrong = shots.filter { IBNames.shot($0.0) != $0.1 }.map { "\($0.0) -> \(IBNames.shot($0.0))" }
        check("T-IB-1", "shot names: \(shots.count) camera naming schemes, dates never taken for shots", wrong.isEmpty, wrong.joined(separator: "; "))

        // T-IB-2 job names and the shared name of a multi-picture page
        let j1 = IBNames.jobName("20261204_Category_Sub_DSC1234.psd"), j2 = IBNames.jobName("Job_DJI_20261204143012_0007_D.jpg")
        let c1 = IBNames.commonName(["20261204_Category_Sub_DSC1234.psd", "20261204_Category_Sub_DSC1240.psd"])
        let c2 = IBNames.commonName(["20261204_Category_Sub_DSC1234.psd", "20261204_Category_Other_DSC1240.psd"])
        check("T-IB-2", "job names without the shot; a multi-picture page's name is the part the names share",
              j1 == "20261204_Category_Sub" && j2 == "Job" && c1 == "20261204_Category_Sub" && c2 == "20261204_Category", "\(j1) | \(j2) | \(c1) | \(c2)")

        // T-IB-3 revisions as BinderDrop's
        let revs = [0, 1, 2, 3, 27, 28].map { IBNames.revSuffix($0) }
        check("T-IB-3", "revision suffixes _R, _RA ... _RZ, _RAA", revs == ["", "_R", "_RA", "_RB", "_RZ", "_RAA"], "\(revs)")

        // T-IB-4 drop zones and what they make
        func z(_ l: IBLayout, _ x: CGFloat, _ y: CGFloat, alt: Bool = false) -> IBZone { return IBDrop.zone(l, at: CGPoint(x: x, y: y), alt: alt) }
        let zones = z(.one, 0.1, 0.5) == .left && z(.one, 0.9, 0.5) == .right && z(.one, 0.5, 0.1) == .top && z(.one, 0.5, 0.9) == .bottom
            && z(.h2, 0.1, 0.5) == .column(0) && z(.h2, 0.5, 0.1) == .column(1) && z(.h2, 0.9, 0.5) == .column(2)
            && z(.h2, 0.1, 0.1) == .corner(top: true, left: true) && z(.h2, 0.9, 0.9) == .corner(top: false, left: false)
            && z(.v2, 0.5, 0.1) == .row(0) && z(.v2, 0.1, 0.1) == .corner(top: true, left: true) && z(.v2, 0.9, 0.9) == .corner(top: false, left: false)
            && z(.h2, 0.5, 0.9, alt: true) == .row(2) && z(.v2, 0.1, 0.5, alt: true) == .column(0)
            && z(.h3, 0.9, 0.9) == .quadrant(3) && z(.q4, 0.1, 0.9) == .quadrant(2)
        let a1 = IBDrop.apply(.one, ["a"], .left, "n"), a2 = IBDrop.apply(.h2, ["a", "b"], .column(1), "n")
        let a3 = IBDrop.apply(.h2, ["a", "b"], .corner(top: true, left: false), "n"), a4 = IBDrop.apply(.v2, ["a", "b"], .corner(top: false, left: true), "n")
        let a5 = IBDrop.apply(.l3, ["a", "b", "c"], .quadrant(1), "n"), a6 = IBDrop.apply(.q4, ["a", "b", "c", "d"], .quadrant(2), "n")
        let applied = a1.layout == .h2 && a1.items == ["n", "a"] && a2.layout == .h3 && a2.items == ["a", "n", "b"]
            && a3.layout == .l3 && a3.items == ["a", "n", "b"] && a3.newIndex == 1 && a4.layout == .t3 && a4.items == ["a", "n", "b"]
            && a5.layout == .q4 && a5.items == ["a", "n", "b", "c"] && a5.spill == nil
            && a6.items == ["a", "b", "n", "d"] && a6.spill == "c" && a6.newIndex == 2
        check("T-IB-4", "drop zones: halves, columns / rows, corners split a half, Option switches, quadrants; a 4-up's replaced picture comes out",
              zones && applied, "zones \(zones) applied \(applied)")

        // T-IB-5 a page that lost a picture lays itself out again
        let r1 = IBDrop.removing(.q4, ["a", "b", "c", "d"], at: 0), r2 = IBDrop.removing(.q4, ["a", "b", "c", "d"], at: 3)
        let r3 = IBDrop.removing(.l3, ["a", "b", "c"], at: 0), r4 = IBDrop.removing(.l3, ["a", "b", "c"], at: 2), r5 = IBDrop.removing(.h2, ["a", "b"], at: 1)
        check("T-IB-5", "taking a picture out: 4-up -> big + two, 3 -> 2 the way it stood, 2 -> 1",
              r1.layout == .t3 && r1.items == ["b", "c", "d"] && r2.layout == .b3 && r2.items == ["a", "b", "c"]
                && r3.layout == .v2 && r4.layout == .h2 && r4.items == ["a", "b"] && r5.layout == .one && r5.items == ["a"],
              "\(r1.layout) \(r2.layout) \(r3.layout) \(r4.layout) \(r5.layout)")

        // T-IB-6 page geometry: BinderDrop's for single pages, its 4-up cells, the gap
        let spec = IBPageSpec()
        func near(_ a: CGRect, _ b: CGRect) -> Bool { return abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01 && abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01 }
        let gh = IBGeometry.page(.one, aspects: [1.5], fill: false, spec: spec)
        let gv = IBGeometry.page(.one, aspects: [2.0 / 3.0], fill: false, spec: spec)
        let g4 = IBGeometry.page(.q4, aspects: [1.5, 1.5, 1.5, 1.5], fill: true, spec: spec)
        var upright = spec
        upright.rotateVerticals = false
        let gu = IBGeometry.page(.one, aspects: [2.0 / 3.0], fill: false, spec: upright)
        let geoOK = near(gh.slots[0].frame, CGRect(x: 9, y: 48, width: 774, height: 516)) && near(gh.caption, CGRect(x: 9, y: 564, width: 774, height: 36))
            && near(gv.slots[0].frame, CGRect(x: 36, y: 70.5, width: 747, height: 498)) && gv.slots[0].rotated && gv.captionRotated
            && near(gv.caption, CGRect(x: 0, y: 36, width: 36, height: 567))
            && near(g4.slots[0].frame, CGRect(x: 9, y: 48, width: 382.5, height: 253.5)) && near(g4.slots[3].frame, CGRect(x: 400.5, y: 310.5, width: 382.5, height: 253.5))
            && !gu.slots[0].rotated && abs(gu.slots[0].frame.height - 522) < 0.01
        check("T-IB-6", "page geometry: horizontal and turned vertical as BinderDrop's, 4-up cells with a 1/8 in gap, upright verticals when asked",
              geoOK, "\(gh.slots[0].frame) \(gv.slots[0].frame) \(gv.caption) \(g4.slots[0].frame) \(g4.slots[3].frame) \(gu.slots[0].frame)")

        // T-IB-7 captions: InstaBinder's own variables, a multi-picture page without shots
        var single = IBPage(image: "/Volumes/Share/Job/20261204_Category_Sub_DSC1234.psd")
        single.id = "s"
        var multi = IBPage()
        multi.layout = .h2
        multi.images = ["/Volumes/Share/Job/20261204_Category_Sub_DSC1234.psd", "/Volumes/Share/Job/20261204_Category_Sub_DSC1240.psd"]
        let t1 = IBCaptions.own("{filename}", page: single, number: 3, total: 9)
        let t2 = IBCaptions.own("{filename} {shot} {page}/{pages} {headline}", page: multi, number: 4, total: 9)
        let t3 = IBCaptions.own("{FileNameBase} {shot} {jobname}", page: single, number: 1, total: 1)
        check("T-IB-7", "captions: {filename}, {shot}, {jobname}, {page}; a multi-picture page shows the shared name, no shot; other variables left for PhotoLab",
              t1 == "20261204_Category_Sub_DSC1234.psd" && t2 == "20261204_Category_Sub  4/9 {headline}" && t3 == "20261204_Category_Sub_DSC1234 DSC1234 20261204_Category_Sub",
              "\(t1) | \(t2) | \(t3)")

        // T-IB-8 pages: moves (also across to Outs), drops on pages, a 4-up giving one up, break up, taking a picture out
        var st = IBState()
        func pg(_ n: String) -> IBPage { var p = IBPage(image: "/x/\(n).jpg"); p.id = n; return p }
        st.insert(["a", "b", "c", "d", "e"].map(pg), into: .main, at: 0)
        st.move(["a", "b"], to: .main, at: 4)
        let m1 = st.pages.map { $0.id }
        st.move(["e"], to: .outs, at: 0)
        let m2 = st.pages.map { $0.id } + ["|"] + st.outs.map { $0.id }
        let dz = st.drop(.pages(["c"]), onto: "d", zone: .right)
        let m3 = st.pages.map { "\($0.id):\($0.images.count)" }
        st.drop(.pages(["a"]), onto: "d", zone: .column(0))
        st.drop(.pages(["b"]), onto: "d", zone: .quadrant(3))
        st.insert([pg("f")], into: .main, at: 1)
        st.drop(.pages(["f"]), onto: "d", zone: .quadrant(0))
        let m4 = st.pages.map { "\($0.layout.rawValue):\($0.images.map { IBNames.base($0) }.joined(separator: ","))" }
        let takenOut = st.takeOut(page: "d", index: 3)
        let m5 = st.page("d").map { "\($0.layout.rawValue):\($0.images.count)" } ?? "-"
        st.breakUp("d")
        let m6 = st.pages.count
        let movesOK = m1 == ["c", "d", "a", "b", "e"] && m2 == ["c", "d", "a", "b", "|", "e"] && dz == 1 && m3 == ["d:2", "a:1", "b:1"]
            && m4 == ["4:f.jpg,d.jpg,c.jpg,b.jpg", "1:a.jpg"] && takenOut?.images == ["/x/b.jpg"] && m5 == "3B:3" && m6 == 4
        check("T-IB-8", "pages move (and to Outs), combine on drop zones, a 4-up gives the replaced picture its own page, break up and take out",
              movesOK, "\(m1) \(m2) \(String(describing: dz)) \(m3) \(m4) \(m5) \(m6)")

        // T-IB-9 the working file reads back as written (crops and turns too); another program's JSON or a newer format is refused
        if let first = st.pages.first { st.update(first.id) { q in let k = q.images[0]; q.crops[k] = .single(box: CGRect(x: 0.25, y: 0, width: 0.5, height: 0.75), scale: 1.25) } }
        st.turns["/x/f.jpg"] = 3
        var f = IBBinderFile()
        f.name = "20261204_Category_Sub"
        f.settings.globalCaption = "{filename}\n{headline}"
        f.settings.gap = 18
        f.state = st
        f.aspects = ["/x/a.jpg": 1.5]
        let back = f.data().flatMap { IBBinderFile.read($0) }
        let roundOK = back?.name == f.name && back?.settings == f.settings && back?.state == f.state && back?.aspects["/x/a.jpg"] == 1.5
            && IBBinderFile.read(Data("{\"pages\":[]}".utf8)) == nil && IBBinderFile.read(Data("{\"instabinder\":99}".utf8)) == nil
        check("T-IB-9", "working file: everything reads back; other JSON and newer formats are refused", roundOK)

        // T-IB-10 dropped folder: its pictures by name, not its subfolders, not text files or hidden files
        let pics = IBFiles.pictures(in: [(fixture as NSString).appendingPathComponent("in")]).map { IBNames.base($0) }
        check("T-IB-10", "a dropped folder gives its pictures in name order (no subfolders, text or hidden files)",
              pics == ["20261204_Job_DSC_0001.JPG", "20261204_Job_DSC_0002.jpg", "20261204_Job_DSC_0010.tif"], "\(pics)")

        // T-IB-11 export names
        let n1 = IBExport.cleanName("Job_View.pdf"), n2 = IBExport.cleanName(" Job.indd "), n3 = IBExport.cleanName("A/B")
        check("T-IB-11", "export names: typed endings dropped, a multi-picture page's shots joined with -",
              n1 == "Job" && n2 == "Job" && n3 == "A-B" && IBExport.shotsName(multi) == "DSC1234-DSC1240" && IBExport.shotsName(single) == "DSC1234",
              "\(n1) \(n2) \(n3) \(IBExport.shotsName(multi))")

        // T-IB-12 revisions over the whole set of files: nothing is written over
        let fb1 = IBExport.freeBase("Job", folder: "/o", exists: { $0 == "/o/Job.pdf" })
        let fb2 = IBExport.freeBase("Job", folder: "/o", exists: { ["/o/Job.indd", "/o/Job_R_View.pdf"].contains($0) })
        let fb3 = IBExport.freeBase("Job", folder: "/o", exists: { _ in false })
        let pp = IBExport.paths("Job_R", folder: "/o", IBOutputs())
        check("T-IB-12", "a name taken by any file of the set gets _R, _RA ...; the View PDF is name_View.pdf",
              fb1 == "Job_R" && fb2 == "Job_RA" && fb3 == "Job" && pp.view == "/o/Job_R_View.pdf" && pp.indd == "/o/Job_R.indd",
              "\(fb1) \(fb2) \(fb3) \(String(describing: pp.view))")

        // T-IB-13 what InDesign gets for a page: the grid's frames, the caption's paragraphs and fonts
        let sset = IBSettings()
        let pj = IBExport.pageJob(single, global: "20261204_Category_Sub_DSC1234.psd", custom: "", settings: sset, aspect: { _ in 1.5 })
        let fr0 = (pj["frames"] as? [[String: Any]])?.first
        let cap = pj["caption"] as? [String: Any]
        let paras0 = cap?["paragraphs"] as? [[String: Any]] ?? []
        var cust = single
        cust.custom = "Hello\nWorld"
        cust.customAlign = .right
        cust.customStyle = .bold
        let parasN = IBExport.captionParagraphs(global: "Top", custom: cust.custom, page: cust, settings: sset)
        cust.customNewLine = false
        let parasA = IBExport.captionParagraphs(global: "Top", custom: "Hello", page: cust, settings: sset)
        let runsA = parasA.first?["runs"] as? [[String: Any]] ?? []
        let vjob = IBExport.pageJob(IBPage(image: "/x/v.jpg"), global: "v", custom: "", settings: sset, aspect: { _ in 2.0 / 3.0 })
        let vfr = (vjob["frames"] as? [[String: Any]])?.first
        let jobOK = (fr0?["bounds"] as? [Double]) == [48, 9, 564, 783] && (fr0?["imageBounds"] as? [Double]) == [48, 9, 564, 783] && (fr0?["quarters"] as? Int) == 0
            && (cap?["bounds"] as? [Double]) == [564, 9, 600, 783] && paras0.count == 1 && (paras0.first?["align"] as? String) == "center"
            && ((paras0.first?["runs"] as? [[String: Any]])?.first?["family"] as? String) == "Minion Pro"
            && parasN.count == 3 && (parasN[1]["align"] as? String) == "right" && ((parasN[2]["runs"] as? [[String: Any]])?.first?["style"] as? String) == "bold"
            && parasA.count == 1 && runsA.count == 2 && (runsA[1]["text"] as? String) == " Hello"
            && (vfr?["quarters"] as? Int) == 1 && (vfr?["bounds"] as? [Double]) == [70.5, 36, 568.5, 783]
            && ((vjob["caption"] as? [String: Any])?["rotated"] as? Bool) == true
        check("T-IB-13", "InDesign job: frames as the grid draws them (turned verticals too), captions as paragraphs with alignment, font and style",
              jobOK, "\(String(describing: fr0)) \(String(describing: cap?["bounds"])) \(parasN.count) \(runsA.count) \(String(describing: vfr))")

        // T-IB-14 a whole export with a stand-in InDesign: names, revisions, the job, a failure, Stop
        let fake = IBFakeInDesign()
        fake.files = ["/o/Job.pdf"]
        let ex = IBExporter(env: fake)
        func xp(_ n: String) -> IBPage { var p = IBPage(image: "/x/20261204_Job_\(n).jpg"); p.id = n; return p }
        let three = [xp("DSC_0001"), xp("DSC_0002"), xp("DSC_0003")]
        var outs = IBOutputs()
        outs.idml = false
        var caps: [String: (global: String, custom: String)] = [:]
        for p in three { caps[p.id] = (IBNames.base(p.images[0]), "") }
        let rep1 = ex.run([IBExportSet(base: "Job", pages: three)], folder: "/o", outputs: outs, settings: sset, template: "/t/base.idml",
                          captions: caps, aspect: { _ in 1.5 }, binderLabel: { _ in "{}" })
        let j0 = fake.jobs.first ?? [:]
        let fullOK = (j0["pdf"] as? String) == "/o/Job_R.pdf" && (j0["view"] as? String) == "/o/Job_R_View.pdf" && (j0["indd"] as? String) == "/o/Job_R.indd"
            && (j0["idml"] as? String) == "" && (j0["pages"] as? [Any])?.count == 3 && (j0["template"] as? String) == "/t/base.idml"
            && (j0["pdfPreset"] as? String) == "[High Quality Print]" && rep1.made.count == 3 && rep1.failed.isEmpty
        fake.failIf = "DSC_0002"
        let sets = three.prefix(2).map { IBExportSet(base: "Job_" + IBExport.shotsName($0), pages: [$0]) }
        let rep2 = ex.run(sets, folder: "/o", outputs: outs, settings: sset, template: "/t/base.idml", captions: caps, aspect: { _ in 1.5 }, binderLabel: { _ in "{}" })
        let before = fake.jobs.count
        let rep3 = ex.run(sets, folder: "/o", outputs: outs, settings: sset, template: "/t/base.idml", captions: caps, aspect: { _ in 1.5 },
                          binderLabel: { _ in "{}" }, stop: { true })
        let indOK = rep2.made.count == 3 && rep2.failed.count == 1 && rep2.failed.first?.name == "Job_DSC_0002" && fake.files.contains("/o/Job_DSC_0001.indd")
            && rep3.stopped && fake.jobs.count == before
        check("T-IB-14", "export run: a taken name gets _R for every file, one InDesign document per page for Individual, a failure is reported and the rest made, Stop",
              fullOK && indOK, "full \(fullOK) individual \(indOK) \(rep2.made) \(rep2.failed.map { $0.name })")

        // T-IB-15 crops and turns in the one geometry (grid, preview, crop tool and export alike)
        func near4(_ a: CGRect, _ b: CGRect) -> Bool { return near(a, b) }
        var cp = IBPage(image: "/x/h.jpg")
        cp.crops["/x/h.jpg"] = .single(box: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), scale: 1)
        let cg1 = IBGeometry.page(cp, settings: sset, aspect: { _ in 1.5 }, turns: { _ in 0 })
        cp.crops["/x/h.jpg"] = .single(box: CGRect(x: 0, y: 0, width: 1, height: 1), scale: 2)
        let cg2 = IBGeometry.page(cp, settings: sset, aspect: { _ in 1.5 }, turns: { _ in 0 })
        cp.crops = [:]
        let cg3 = IBGeometry.page(cp, settings: sset, aspect: { _ in 1.5 }, turns: { _ in 1 })
        var vp = IBPage(image: "/x/v.jpg")
        vp.crops["/x/v.jpg"] = .single(box: CGRect(x: 0, y: 0, width: 1, height: 0.5), scale: 1)
        let cg4 = IBGeometry.page(vp, settings: sset, aspect: { _ in 2.0 / 3.0 }, turns: { _ in 0 })
        var mp = IBPage()
        mp.layout = .q4
        mp.images = ["/x/1.jpg", "/x/2.jpg", "/x/3.jpg", "/x/4.jpg"]
        mp.crops["/x/1.jpg"] = .multi(frame: CGRect(x: 9, y: 48, width: 300, height: 253.5), image: CGRect(x: 0, y: 40, width: 400, height: 266))
        let cg5 = IBGeometry.page(mp, settings: sset, aspect: { _ in 1.5 }, turns: { _ in 0 })
        var cs = IBState()
        cs.insert([mp, pg("z")], into: .main, at: 0)
        cs.move([mp.id], to: .main, at: 2)
        let kept = cs.page(mp.id)?.crops.count == 1
        _ = cs.takeOut(page: mp.id, index: 3)
        let dropped = cs.page(mp.id)?.crops.isEmpty == true
        let cropOK = near4(cg1.slots[0].frame, CGRect(x: 9, y: 48, width: 774, height: 516)) && near4(cg1.slots[0].image, CGRect(x: -378, y: -210, width: 1548, height: 1032))
            && near4(cg2.slots[0].image, cg1.slots[0].image) && cg1.slots[0].quarters == 0
            && cg3.slots[0].quarters == 2 && near4(cg3.slots[0].frame, CGRect(x: 36, y: 70.5, width: 747, height: 498))
            && !cg4.slots[0].rotated && near4(cg4.slots[0].frame, CGRect(x: 48, y: 45, width: 696, height: 522)) && near4(cg4.slots[0].image, CGRect(x: 48, y: 45, width: 696, height: 1044))
            && near4(cg5.slots[0].frame, CGRect(x: 9, y: 48, width: 300, height: 253.5)) && near4(cg5.slots[0].image, CGRect(x: 0, y: 40, width: 400, height: 266))
            && near4(cg5.slots[1].frame, g4.slots[1].frame) && kept && dropped
        check("T-IB-15", "crops: the box shows its part of the picture, picture size crops in to the centre, a turned picture turns the page, multi-picture frames kept; moving keeps crops, a new layout drops them",
              cropOK, "\(cg1.slots[0].image) \(cg3.slots[0].frame) q\(cg3.slots[0].quarters) \(cg4.slots[0].frame) \(cg4.slots[0].image) kept \(kept) dropped \(dropped)")

        // T-IB-16 opening InDesign binders: InstaBinder's label read from an IDML without InDesign; others rebuilt
        let lab = IBImport.idmlLabel((fixture as NSString).appendingPathComponent("label.idml"))
        let labFile = lab.flatMap { IBImport.fromLabel($0) }
        func fr(_ p: String, _ y: Double, _ x: Double, _ h: Double, _ w: Double, missing: Bool = false) -> [String: Any] {
            return ["path": p, "bounds": [y, x, y + h, x + w], "missing": missing]
        }
        let read: [[String: Any]] = [
            ["frames": [fr("/x/1.jpg", 48, 9, 516, 774)], "texts": ["20261204_Job_DSC_0001.jpg"]],
            ["frames": [fr("/x/b.jpg", 48, 400, 516, 383), fr("/x/a.jpg", 48, 9, 516, 383)], "texts": []],
            ["frames": [fr("/x/t1.jpg", 48, 400, 253, 383), fr("/x/big.jpg", 48, 9, 516, 383), fr("/x/t2.jpg", 310, 400, 253, 383, missing: true)], "texts": ["A\rB"]],
            ["frames": [fr("/x/q4.jpg", 310, 400, 253, 383), fr("/x/q1.jpg", 48, 9, 253, 383), fr("/x/q2.jpg", 48, 400, 253, 383), fr("/x/q3.jpg", 310, 9, 253, 383)], "texts": []],
            ["frames": [], "texts": ["cover"]],
        ]
        let got = IBImport.pages(fromRead: read)
        let lay = got.pages.map { "\($0.layout.rawValue):\($0.images.map { IBNames.base($0) }.joined(separator: ","))" }
        var rs = IBState()
        var rp = IBPage(image: "/old/a.jpg")
        rp.crops["/old/a.jpg"] = .single(box: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), scale: 1)
        rs.insert([rp], into: .main, at: 0)
        rs.turns["/old/a.jpg"] = 1
        rs.relink(["/old/a.jpg": "/new/a.jpg"])
        let relinked = rs.pages[0].images == ["/new/a.jpg"] && rs.pages[0].crops["/new/a.jpg"] != nil && rs.turns["/new/a.jpg"] == 1 && rs.turns["/old/a.jpg"] == nil
        let importOK = labFile?.name == "Label Test" && labFile?.state.pages.first?.images == ["/x/a.jpg"]
            && lay == ["1:1.jpg", "2h:a.jpg,b.jpg", "3L:big.jpg,t1.jpg,t2.jpg", "4:q1.jpg,q2.jpg,q3.jpg,q4.jpg"] && got.skipped == 1 && got.missing == 1
            && got.pages[0].overrideGlobal && got.pages[0].global == "20261204_Job_DSC_0001.jpg" && got.pages[2].global == "A\nB" && relinked
        check("T-IB-16", "opening binders: InstaBinder's label from an IDML without InDesign; others rebuilt (layouts, captions, missing, pages left out); Relink moves crops and turns",
              importOK, "label \(String(describing: labFile?.name)) \(lay) skipped \(got.skipped) missing \(got.missing) relinked \(relinked)")

        // T-IB-17 custom layouts: slots take pictures (a taken slot gives its picture its own page), pictures leave
        // slots empty, Break Up, the working file, the geometry and the InDesign job
        let ref = IBCustomRef(id: "lay1", name: "Three", width: 792, height: 612,
                              slots: [CGRect(x: 36, y: 36, width: 360, height: 240), CGRect(x: 420, y: 36, width: 336, height: 240), CGRect(x: 36, y: 300, width: 720, height: 240)],
                              caption: CGRect(x: 36, y: 560, width: 720, height: 30), customCaption: nil)
        var ks = IBState()
        let cpage = IBPage(custom: ref)
        ks.insert([cpage, pg("k1"), pg("k2"), pg("k3")], into: .main, at: 0)
        let canEmpty = ks.canDropOnPage(.pages(["k1"]), target: cpage.id)
        ks.drop(.pages(["k1"]), onto: cpage.id, zone: .slot(1))
        ks.drop(.pages(["k2"]), onto: cpage.id, zone: .slot(0))
        let k1 = ks.page(cpage.id).map { $0.cslots.map { IBNames.base($0) } } ?? []
        ks.drop(.pages(["k3"]), onto: cpage.id, zone: .slot(1))
        let k2 = ks.pages.map { $0.isCustom ? "C:" + $0.cslots.map { IBNames.base($0) }.joined(separator: ",") : IBNames.base($0.images[0]) }
        let geoC = IBGeometry.page(ks.page(cpage.id)!, settings: sset, aspect: { _ in 1.5 }, turns: { _ in 0 })
        let jobC = IBExport.pageJob(ks.page(cpage.id)!, global: "G", custom: "", settings: sset, aspect: { _ in 1.5 })
        let ksBefore = ks
        var fc = IBBinderFile()
        fc.state = ks
        let fileC = IBBinderFile.read(fc.data() ?? Data())
        _ = ks.takeOut(page: cpage.id, index: 0)
        let k3 = ks.page(cpage.id).map { $0.cslots.map { IBNames.base($0) } } ?? []
        ks.breakUp(cpage.id)
        let k4 = ks.pages.map { $0.isCustom ? "C:" + $0.cslots.map { IBNames.base($0) }.joined(separator: ",") : IBNames.base($0.images[0]) }
        let jframes = jobC["frames"] as? [[String: Any]] ?? []
        let customOK = canEmpty && k1 == ["k2.jpg", "k1.jpg", ""] && k2 == ["C:k2.jpg,k3.jpg,", "k1.jpg"]
            && geoC.slots.count == 2 && near(geoC.slots[0].frame, ref.slots[0]) && near(geoC.slots[1].frame, ref.slots[1])
            && near(geoC.slots[0].image, IBGeometry.place(1.5, in: ref.slots[0], fill: true)) && near(geoC.caption, ref.caption!)
            && ((jobC["custom"] as? [String: Any])?["idml"] as? String)?.hasSuffix("/Layouts/lay1.idml") == true
            && jframes.count == 2 && (jframes[1]["slot"] as? Int) == 1 && (jobC["captionGlobal"] as? [Any])?.count == 1
            && fileC?.state == ksBefore && k3 == ["", "k3.jpg", ""] && k4 == ["C:,,", "k3.jpg", "k1.jpg"]
            && ref.fitsBinder && !IBCustomRef(id: "a", name: "a", width: 612, height: 792, slots: ref.slots, caption: nil, customCaption: nil).fitsBinder
        check("T-IB-17", "custom layouts: pictures into slots (a taken slot gives its picture its own page), taking out empties the slot, Break Up, working file, geometry, InDesign job",
              customOK, "\(canEmpty) \(k1) \(k2) \(k3) \(k4) slots \(geoC.slots.count) job \(jframes.count) file \(fileC != nil)")

        // T-IB-18 (alpha.115) page ranges in a combined export's name, the grid's search, variables skipped by spelling
        let pr = [IBExport.pageRangeName([1, 2, 3, 4, 5, 6, 7, 8]), IBExport.pageRangeName([3, 1, 2, 7]), IBExport.pageRangeName([5]),
                  IBExport.pageRangeName([2, 4, 5, 9]), IBExport.pageRangeName([])]
        var sp1 = IBPage(image: "/x/20261204_Gala_DSC_0101.jpg")
        sp1.custom = "Mayor's speech"
        let sp2 = IBPage(image: "/x/20261204_Gala_DSC_0102.jpg")
        let sp3 = IBPage(image: "/x/20261204_Dinner_DSC_0103.jpg")
        let sps = [sp1, sp2, sp3]
        let s1 = IBSearch.next(sps, "gala", from: -1, forward: true), s2 = IBSearch.next(sps, "gala", from: 0, forward: true)
        let s3 = IBSearch.next(sps, "gala", from: 1, forward: true), s4 = IBSearch.next(sps, "SPEECH", from: 2, forward: false)
        let s5 = IBSearch.next(sps, "nothing", from: -1, forward: true)
        let masked1 = IBSpellText.masked("{filename} is teh {headline:0,3} caption")
        let searchOK = pr == ["p1-p8", "p1-p3_p7", "p5", "p2_p4-p5_p9", ""] && s1 == 0 && s2 == 1 && s3 == 0 && s4 == 0 && s5 == nil
            && masked1 == "           is teh                caption" && (masked1 as NSString).length == ("{filename} is teh {headline:0,3} caption" as NSString).length
        check("T-IB-18", "combined export names carry page ranges (p1-p8, p1-p3_p7); search finds names and captions, going round; spelling skips variables",
              searchOK, "\(pr) \(String(describing: s1)) \(String(describing: s2)) \(String(describing: s3)) \(String(describing: s4)) [\(masked1)]")

        // T-IB-19 (alpha.115) custom layout slot shapes (ovals, polygons) read back from the layout's description
        var shaped = ref
        shaped.shapes = ["rect", "oval", "polygon"]
        shaped.paths = [[], [], [CGPoint(x: 36, y: 300), CGPoint(x: 756, y: 300), CGPoint(x: 396, y: 540)]]
        let shapedBack = IBCustomRef(json: shaped.json)
        check("T-IB-19", "custom layout slots keep their shapes (oval, polygon corners) through the layout's description",
              shapedBack == shaped && shapedBack?.shape(1) == "oval" && shapedBack?.path(2).count == 3 && shapedBack?.shape(5) == "rect",
              "\(String(describing: shapedBack?.shapes))")

        // T-IB-20 (alpha.117) a placeholder is a "picture" path that carries its text, colour and shape
        let ph = IBPlaceholder(text: "Detail shot / to come \u{00E9}", color: "magenta", vertical: true)
        let phBack = IBPlaceholder.from(ph.path)
        check("T-IB-20", "placeholders: text, colour and shape survive their path; a vertical one is 2:3; not a file",
              phBack == ph && IBPlaceholder.isPlaceholder(ph.path) && !IBPlaceholder.isPlaceholder("/Volumes/Share/Job/a.jpg")
                && abs((phBack?.aspect ?? 0) - 2.0 / 3.0) < 0.001 && IBPlaceholder.displayName(ph.path) == ph.text
                && !IBState().allImages.contains(ph.path),
              "\(String(describing: phBack))")

        // T-IB-21 a picture dropped on a placeholder takes its place; on a highlighted picture: that one goes to Outs
        var xs = IBState()
        let rph = IBPage(image: ph.path)
        var rq = IBPage(image: "/Volumes/Share/Job/x_DSC_0001.jpg")
        rq.layout = .h2
        rq.images = ["/Volumes/Share/Job/x_DSC_0001.jpg", "/Volumes/Share/Job/x_DSC_0002.jpg"]
        xs.pages = [rph, rq]
        xs.highlights["/Volumes/Share/Job/x_DSC_0002.jpg"] = IBHighlight(text: "Reject", color: "red")
        xs.drop(.fresh("/Volumes/Share/Job/x_DSC_0009.jpg"), onto: rph.id, zone: .replace(0))
        xs.drop(.fresh("/Volumes/Share/Job/x_DSC_0010.jpg"), onto: rq.id, zone: .replace(1))
        check("T-IB-21", "replace: a placeholder just goes, a highlighted picture goes to Outs and its highlight with it",
              xs.pages.count == 2 && xs.pages[0].images == ["/Volumes/Share/Job/x_DSC_0009.jpg"]
                && xs.pages[1].images == ["/Volumes/Share/Job/x_DSC_0001.jpg", "/Volumes/Share/Job/x_DSC_0010.jpg"] && xs.pages[1].layout == .h2
                && xs.outs.map { $0.images } == [["/Volumes/Share/Job/x_DSC_0002.jpg"]] && xs.highlights.isEmpty,
              "\(xs.pages.map { $0.images }) outs \(xs.outs.map { $0.images })")

        // T-IB-22 markers: between pages, never a drop target, not counted, not exported, kept in the working file
        var ms = IBState()
        let mA = IBPage(image: "/Volumes/Share/Job/m_DSC_0001.jpg"), mB = IBPage(image: "/Volumes/Share/Job/m_DSC_0002.jpg")
        let mk = IBPage(marker: IBMarker(text: "Sequenced to here", color: "yellow"))
        ms.pages = [mA, mk, mB]
        var mf = IBBinderFile()
        mf.state = ms
        let mBack = mf.data().flatMap { IBBinderFile.read($0) }
        let mfake = IBFakeInDesign()
        let mRep = IBExporter(env: mfake).run([IBExportSet(base: "Binder", pages: ms.pages)], folder: "/Volumes/Share/Out", outputs: IBOutputs(),
                                             settings: IBSettings(), template: "t.indd", captions: [:], aspect: { _ in 1.5 }, binderLabel: { _ in "" })
        let jobPages = (mfake.jobs.first?["pages"] as? [[String: Any]])?.count ?? -1
        check("T-IB-22", "markers are not page numbers, take no drops, are not exported, and are kept in the working file",
              ms.pageNumber(mB.id) == 2 && ms.pageNumber(mk.id) == 0 && ms.pageCount == 2 && !ms.canDropOnPage(.pages([mA.id]), target: mk.id)
                && !IBSearch.matches(mk, "Sequenced") && jobPages == 2 && mRep.failed.isEmpty
                && mBack?.state.pages[1].marker == mk.marker && IBExport.pageRangeName([ms.pageNumber(mA.id), ms.pageNumber(mk.id), ms.pageNumber(mB.id)]) == "p1-p2",
              "numbers \(ms.pageNumber(mB.id)) xjob pages \(jobPages)")

        // T-IB-23 the export job: a placeholder is a coloured frame with its text, a highlight rides on its picture,
        // a missing picture (exported anyway) is marked, numbered custom captions go by number
        var xpj = IBPage(image: ph.path)
        xpj.layout = .h2
        xpj.images = [ph.path, "/Volumes/Share/Job/x_DSC_0002.jpg"]
        let xjob = IBExport.pageJob(xpj, global: "", custom: "", settings: IBSettings(), aspect: { _ in 1.5 },
                                   highlights: ["/Volumes/Share/Job/x_DSC_0002.jpg": IBHighlight(text: "Fix sky", color: "blue")],
                                   missing: ["/Volumes/Share/Job/x_DSC_0002.jpg"])
        let jfr = xjob["frames"] as? [[String: Any]] ?? []
        var nref = ref
        nref.numbered = [CGRect(x: 36, y: 560, width: 300, height: 30), .zero, CGRect(x: 400, y: 560, width: 300, height: 30)]
        var np = IBPage(custom: nref)
        np.customs[0].text = "First"
        np.customs[2] = IBCustomText(json: ["text": "Third", "align": "right", "style": "bold"])
        let nj = IBExport.pageJob(np, global: "", custom: "", settings: IBSettings(), aspect: { _ in 1.5 })
        let nums = nj["numbered"] as? [[String: Any]] ?? []
        let third = ((nums.last?["paragraphs"] as? [[String: Any]])?.first)
        let npBack = IBPage(json: np.json)
        check("T-IB-23", "export job: placeholder frame (colour, text), highlight and missing marks, numbered custom captions by number",
              jfr.count == 2 && (jfr[0]["placeholder"] as? [String: Any])?["color"] as? String == "magenta" && jfr[0]["image"] == nil
                && (jfr[1]["highlight"] as? [String: Any])?["text"] as? String == "Fix sky" && (jfr[1]["missing"] as? Bool) == true
                && nums.count == 2 && (nums.first?["n"] as? Int) == 1 && (nums.last?["n"] as? Int) == 3 && third?["align"] as? String == "right"
                && npBack?.customs == np.customs && IBCustomRef(json: nref.json)?.numbered == nref.numbered,
              "frames \(jfr.count) numbered \(nums.count)")

        // T-IB-24 spelling: a page is clean while its text is what the checker passed; any change makes it dirty
        var sp = IBPage(image: "/Volumes/Share/Job/s_DSC_0001.jpg")
        sp.custom = "Teh caption"
        let dirty0 = !sp.spellClean
        sp.spellChecked = sp.spellText
        let clean1 = sp.spellClean
        sp.custom += "s"
        var empty = IBPage(image: "/Volumes/Share/Job/s_DSC_0002.jpg")
        empty.custom = " "
        check("T-IB-24", "spelling: clean after checking, dirty after any change; a page without text is clean",
              dirty0 && clean1 && !sp.spellClean && empty.spellClean && IBPage(json: { var q = sp; q.spellChecked = q.spellText; return q }().json)?.spellClean == true)

        // T-IB-25 the preflight's three messages
        var pf = IBPreflight.basics([rph, mk, xpj], highlights: ["/Volumes/Share/Job/x_DSC_0002.jpg": IBHighlight(text: "", color: "red")])
        pf.missing = 2
        pf.addWords(["Teh", "Teh", "adn"], clean: false)
        let pt1 = pf.text
        var pn = IBPreflight()
        pn.addWords(["Kowalczyk"], clean: true)
        let pt2 = pn.text, pt3 = IBPreflight().text
        check("T-IB-25", "preflight: problems listed; a pass with notes lists ignored words; all clean",
              pf.placeholders == 2 && pf.highlights == 1 && pf.typos == ["Teh", "adn"] && pt1.title == "This export has:"
                && pt1.lines.first == "1 unhandled highlight" && pt1.lines.contains("2 placeholders") && pt1.lines.contains("2 missing links (left empty)")
                && pt2.title == "Preflight pass with notes:" && pt2.lines.contains("1 ignored word spelling: Kowalczyk")
                && pt3.title == "Preflight pass, all clean." && pt3.lines.isEmpty,
              "\(pt1) | \(pt2)")

        // T-IB-26 (alpha.118) Delete: markers and placeholder pages go, placeholders leave picture pages, the rest
        // goes to Outs; in Outs only placeholders go. The manifest's "opens" sends .instabinder files to InstaBinder.
        var ds = IBState()
        let dPh = IBPage(image: IBPlaceholder(text: "To come", color: "red", vertical: false).path)
        var dMix = IBPage(image: "/Volumes/Share/Job/d_DSC_0001.jpg")
        dMix.layout = .h2
        dMix.images = ["/Volumes/Share/Job/d_DSC_0001.jpg", IBPlaceholder(text: "B", color: "blue", vertical: false).path]
        let dMk = IBPage(marker: IBMarker(text: "here", color: "yellow"))
        let dPic = IBPage(image: "/Volumes/Share/Job/d_DSC_0002.jpg")
        ds.pages = [dPh, dMix, dMk, dPic]
        let dr = ds.delete([dPh.id, dMix.id, dMk.id], from: .main)
        let outPh = IBPage(image: IBPlaceholder(text: "Out", color: "grey", vertical: true).path)
        ds.outs.append(outPh)
        let dr2 = ds.delete([outPh.id, dMix.id], from: .outs)
        let man = PluginProtocol.Manifest(json: ["id": "x.y", "name": "X", "executable": "X", "opens": ["InstaBinder", "a/b", ".x", ""]])
        check("T-IB-26", "Delete: markers and placeholders removed, picture pages to Outs without their placeholders; manifest opens",
              dr.removed == 2 && dr.toOuts == 1 && ds.pages.map { $0.id } == [dPic.id] && ds.outs.first?.images == ["/Volumes/Share/Job/d_DSC_0001.jpg"]
                && dr2.removed == 1 && dr2.toOuts == 0 && ds.outs.count == 1 && man?.opens == ["instabinder"],
              "\(dr) \(dr2) outs \(ds.outs.map { $0.images })")

        // T-IB-27 (alpha.120) shared binders: the merge. Changes to different pages both stay; the same caption
        // changed on two Macs keeps the one the writer had first and reports the other; pages added on either
        // side stay; a page one side moved to Outs while the other changed it stays (and is reported; the file
        // keeps it in the binder); order changed on one side only follows that side.
        func spg(_ id: String, _ custom: String = "") -> [String: Any] { return ["id": id, "custom": custom, "images": ["/Volumes/Share/Job/\(id).jpg"]] }
        let mBase: [String: Any] = ["pages": [spg("a"), spg("b"), spg("c")], "outs": [], "settings": ["globalCaption": "G"]]
        let mMine: [String: Any] = ["pages": [spg("a", "mine A"), spg("b"), spg("c"), spg("d")], "outs": [], "settings": ["globalCaption": "G"]]
        let mTheirs: [String: Any] = ["pages": [spg("c"), spg("b", "their B"), spg("e")], "outs": [spg("a")], "settings": ["globalCaption": "G2"]]
        var mc: [[String]] = []
        let mOut = IBMerge.merge(base: IBMerge.normalize(mBase), mine: IBMerge.normalize(mMine), theirs: IBMerge.normalize(mTheirs), conflicts: &mc) as? [String: Any] ?? [:]
        let mPages = (mOut["pages"] as? [[String: Any]] ?? []).map { ($0["id"] as? String ?? "") + ":" + ($0["custom"] as? String ?? "") }
        let mOuts = (mOut["outs"] as? [[String: Any]] ?? []).map { $0["id"] as? String ?? "" }
        var mc2: [[String]] = []
        let same1 = IBMerge.normalize(["pages": [spg("a", "X")]])
        let mOut2 = IBMerge.merge(base: IBMerge.normalize(["pages": [spg("a")]]), mine: same1,
                                  theirs: IBMerge.normalize(["pages": [spg("a", "Y")]]), conflicts: &mc2) as? [String: Any]
        let skept = ((mOut2?["pages"] as? [[String: Any]])?.first?["custom"] as? String) ?? ""
        var mch: [[String]] = []
        IBMerge.changedPaths(IBMerge.normalize(mBase), IBMerge.normalize(mMine), into: &mch)
        check("T-IB-27", "merge: both sides' changes kept, removed / added / moved pages, the first change of the same caption kept and reported",
              mPages == ["a:mine A", "c:", "d:", "b:their B", "e:"] && mOuts == ["a"] && mc == [["pages", "a"]]
                && (mOut["settings"] as? [String: Any])?["globalCaption"] as? String == "G2"
                && skept == "X" && mc2 == [["pages", "a", "custom"]] && Set(mch.map { $0.joined(separator: "/") }) == ["pages/a/custom", "pages/d"],
              "\(mPages) outs \(mOuts) conflicts \(mc) | \(skept) \(mc2) | \(mch)")

        // T-IB-28 the writer is the Mac in the room longest; picture names for other Macs; the save stamp and
        // "editing" survive the file; a page in both lists stays in the binder
        let sh = IBShare(file: "/Volumes/Share/Job/B.instabinder")
        sh.me = IBShare.Member(id: "m2", name: "iMac2", since: 20)
        sh.members = [IBShare.Member(id: "m2", name: "iMac2", since: 20), IBShare.Member(id: "m1", name: "iMac1", since: 10), IBShare.Member(id: "m3", name: "iMac3", since: 10)]
        let w1 = sh.writer?.id
        sh.members.removeAll { $0.id == "m1" || $0.id == "m3" }
        let alone = sh.isWriter && !sh.isShared
        sh.authors["pages/x"] = "iMac3"
        let tok = IBShare.token(["host": "server", "share": "Shoots", "rel": "Job/a b.jpg"]) ?? ""
        var sf = IBBinderFile()
        sf.saveID = "s1"
        sf.editing = ["id": "m1", "name": "iMac1", "at": 1.0]
        let dupe = IBPage(image: "/Volumes/Share/Job/dup.jpg")
        sf.state.pages = [dupe]
        sf.state.outs = [dupe]
        let sBack = sf.data().flatMap { IBBinderFile.read($0) }
        var smp = sf
        smp.mapPaths(["/Volumes/Share/Job/dup.jpg": tok])
        check("T-IB-28", "writer = in the room longest (then the smaller id); lab names; save stamp, editing; a page in both lists",
              w1 == "m1" && alone && sh.author(of: ["pages", "x", "custom"]) == "iMac3" && sh.author(of: ["settings"]) == nil
                && IBShare.shareDict(tok)?["rel"] as? String == "Job/a b.jpg" && IBShare.shareDict("/x") == nil
                && sBack?.saveID == "s1" && sBack?.editing?["name"] as? String == "iMac1" && sBack?.state.outs.isEmpty == true
                && sBack?.content["saveID"] == nil && smp.state.pages.first?.images == [tok] && !smp.paths.contains("/Volumes/Share/Job/dup.jpg"),
              "\(String(describing: w1)) \(tok)")

        // T-IB-29 (alpha.128) the crop tool's free-hand moves: Shift (proportions, 45-degree moves), Option (from
        // the centre), a picture's handle scaling it from the opposite corner
        let dr0 = CGRect(x: 100, y: 100, width: 200, height: 100)
        let dPlain = IBDrag.resize(dr0, l: false, r: true, t: false, b: false, dx: 50, dy: 0, keep: false, center: false, minW: 6, minH: 6)
        let dKeep = IBDrag.resize(dr0, l: false, r: true, t: false, b: true, dx: 100, dy: 10, keep: true, center: false, minW: 6, minH: 6)
        let dCtr = IBDrag.resize(dr0, l: true, r: false, t: false, b: false, dx: -20, dy: 0, keep: false, center: true, minW: 6, minH: 6)
        let dSide = IBDrag.resize(dr0, l: false, r: true, t: false, b: false, dx: 100, dy: 0, keep: true, center: false, minW: 6, minH: 6)
        let dc1 = IBDrag.constrain(30, 4), dc2 = IBDrag.constrain(-20, 22)
        let dsf = IBDrag.scaleFactor(anchor: CGPoint(x: 0, y: 0), handle: CGPoint(x: 100, y: 50), to: CGPoint(x: 200, y: 100), hx: 1, hy: 1)
        let dsfSide = IBDrag.scaleFactor(anchor: CGPoint(x: 0, y: 25), handle: CGPoint(x: 100, y: 25), to: CGPoint(x: 150, y: 90), hx: 1, hy: 0.5)
        check("T-IB-29", "crop tool: resize plain / Shift / Option, side with Shift, 45-degree moves, picture scale factor",
              near(dPlain, CGRect(x: 100, y: 100, width: 250, height: 100)) && near(dKeep, CGRect(x: 100, y: 100, width: 300, height: 150))
                && near(dCtr, CGRect(x: 80, y: 100, width: 240, height: 100)) && near(dSide, CGRect(x: 100, y: 75, width: 300, height: 150))
                && dc1.0 == 30 && dc1.1 == 0 && dc2.0 == -21 && dc2.1 == 21 && abs(dsf - 2) < 0.0001 && abs(dsfSide - 1.5) < 0.0001,
              "\(dPlain) \(dKeep) \(dCtr) \(dSide) \(dc1) \(dc2) \(dsf) \(dsfSide)")

        // T-IB-30 a caption under each photo (per page): the pictures make room, the texts follow their picture,
        // a page of one picture can't have them; a reorder of pages counts as a change for the shared binder;
        // drops are alphabetical
        var qpg = IBPage(image: "/Volumes/Share/Job/q_DSC_0001.jpg")
        qpg.layout = .v2
        qpg.images = ["/Volumes/Share/Job/q_DSC_0001.jpg", "/Volumes/Share/Job/q_DSC_0002.jpg"]
        let sgPlain = IBGeometry.page(qpg, settings: IBSettings(), aspect: { _ in 1.5 }, turns: { _ in 0 })
        qpg.shotCaptions = true
        qpg.shots = ["/Volumes/Share/Job/q_DSC_0002.jpg": "Second"]
        let sgShots = IBGeometry.page(qpg, settings: IBSettings(), aspect: { _ in 1.5 }, turns: { _ in 0 })
        let spBack = IBPage(json: qpg.json)
        let qsingle = IBPage(image: "/Volumes/Share/Job/q_DSC_0003.jpg")
        var sch: [[String]] = []
        IBMerge.changedPaths(IBMerge.normalize(["pages": [["id": "a"], ["id": "b"]]]), IBMerge.normalize(["pages": [["id": "b"], ["id": "a"]]]), into: &sch)
        let sjob = IBExport.pageJob(qpg, global: "", custom: "", settings: IBSettings(), aspect: { _ in 1.5 })
        let alpha = IBNames.alphabetical(["/V/b/IMG_10.jpg", "/V/a/img_9.jpg", "/V/a/IMG_10.jpg", "/V/c/Apple.jpg"])
        check("T-IB-30", "captions under each photo: room made, texts kept by picture, exported; reorder is a change; drops alphabetical",
              sgShots.shotCaps.count == 2 && sgPlain.shotCaps.isEmpty && sgShots.slots[0].frame.maxY <= sgShots.shotCaps[0].minY + 0.01
                && sgShots.slots[0].frame.height < sgPlain.slots[0].frame.height && spBack?.shots == qpg.shots && spBack?.shotCaptions == true
                && !qsingle.canShotCaption && qpg.spellText.contains("Second") && sch == [["pages"]]
                && (sjob["shotCaptions"] as? [[String: Any]])?.count == 1
                && alpha == ["/V/c/Apple.jpg", "/V/a/img_9.jpg", "/V/a/IMG_10.jpg", "/V/b/IMG_10.jpg"],
              "\(sgShots.shotCaps) \(sch) \(alpha)")

        // T-IB-31 (alpha.133): Live Binder - revision names, the set-up kept, the stability check, which pictures a
        // folder offers, edits seen through the fingerprint; the progress bar's estimate
        let lf = (fixture as NSString).appendingPathComponent("live")
        var lc = IBLiveConfig()
        lc.source = lf
        lc.dest = (fixture as NSString).appendingPathComponent("out")
        let flat = Set(IBLive.scan(lc).keys.map { ($0 as NSString).lastPathComponent })
        lc.subfolders = true
        let deep = Set(IBLive.scan(lc).keys.map { ($0 as NSString).lastPathComponent })
        let cfgBack = IBLiveConfig(json: ["source": "/V/in", "dest": "/V/out", "settle": 0.5, "subfolders": true])
        let recBack = IBLiveRecord(json: IBLiveRecord(base: "Job_DSC1", rev: 2, pdf: "/V/out/Job_DSC1_RA.pdf", fingerprint: "x", source: "/V/in/DSC1.jpg").json)
        var lp = IBPage(image: "/V/in/20261204_Job_DSC_0001.jpg")
        let ls = IBSettings()
        let fp1 = IBLive.fingerprint(lp, settings: ls, turns: [:], highlights: [:], number: 1, total: 3)
        let fpMoved = IBLive.fingerprint(lp, settings: ls, turns: [:], highlights: [:], number: 2, total: 3)
        let fpOther = IBLive.fingerprint(lp, settings: ls, turns: ["/V/other.jpg": 1], highlights: [:], number: 1, total: 3)
        let fpTurn = IBLive.fingerprint(lp, settings: ls, turns: [lp.images[0]: 1], highlights: [:], number: 1, total: 3)
        lp.custom = "Second line"
        let fpCap = IBLive.fingerprint(lp, settings: ls, turns: [:], highlights: [:], number: 1, total: 3)
        lp.custom = "Page {page}"
        let fpTok1 = IBLive.fingerprint(lp, settings: ls, turns: [:], highlights: [:], number: 1, total: 3)
        let fpTok2 = IBLive.fingerprint(lp, settings: ls, turns: [:], highlights: [:], number: 2, total: 3)
        let pr0 = IBProgress.fraction(docPages: [10], index: 0, elapsed: 0, secondsPerPage: 2)
        let prHalf = IBProgress.fraction(docPages: [10], index: 0, elapsed: 10, secondsPerPage: 2)
        let prLong = IBProgress.fraction(docPages: [10], index: 0, elapsed: 500, secondsPerPage: 2)
        let prTwo = IBProgress.fraction(docPages: [1, 3], index: 1, elapsed: 0, secondsPerPage: 2)
        let prDone = IBProgress.fraction(docPages: [1, 3], index: 2, elapsed: 0, secondsPerPage: 2)
        check("T-IB-31", "Live Binder: _R, _RA revisions; set-up and records kept; settled only after the wait; whole JPEG used, a cut one waits; hidden, z_ and (unless asked) inner folders left out; edits and turns change the fingerprint, unrelated pictures and page moves don't (unless {page}); progress estimate",
              IBLive.name("Job_DSC1", rev: 0) == "Job_DSC1" && IBLive.name("Job_DSC1", rev: 1) == "Job_DSC1_R" && IBLive.name("Job_DSC1", rev: 3) == "Job_DSC1_RB"
                && cfgBack?.settle == 2 && cfgBack?.subfolders == true && IBLiveConfig(json: ["source": "", "dest": "/x"]) == nil
                && recBack?.rev == 2 && recBack?.pdf == "/V/out/Job_DSC1_RA.pdf" && recBack?.source == "/V/in/DSC1.jpg"
                && IBLive.settled(firstSeen: 100, sig: [10, 90, 1], now: 106, settle: 5) && !IBLive.settled(firstSeen: 103, sig: [10, 90, 1], now: 106, settle: 5)
                && !IBLive.settled(firstSeen: 100, sig: [10, 104, 1], now: 106, settle: 5) && !IBLive.settled(firstSeen: 100, sig: [0, 90, 1], now: 106, settle: 5)
                && IBLive.looksComplete((lf as NSString).appendingPathComponent("whole.jpg")) && !IBLive.looksComplete((lf as NSString).appendingPathComponent("half.jpg"))
                && flat == ["whole.jpg", "half.jpg"] && deep == ["whole.jpg", "half.jpg", "inner.jpg"]
                && !fp1.isEmpty && fp1 == fpMoved && fp1 == fpOther && fp1 != fpTurn && fp1 != fpCap && fpTok1 != fpTok2
                && pr0 == 0 && abs(prHalf - 0.5) < 0.001 && abs(prLong - 0.95) < 0.001 && abs(prTwo - 0.25) < 0.001 && prDone == 1,
              "\(flat.sorted()) \(deep.sorted()) \(pr0) \(prHalf) \(prLong) \(prTwo)")

        // T-IB-35 (alpha.136): Live Binder's Apply when pictures were combined onto one page - the single pages' PDFs go
        // into z_Previous Versions, the combined page gets a fresh PDF under its new shot names; plain edits stay
        // revisions; a 4-up's spilled picture gets its own PDF; records of alpha.133-135 (no picture list) still work.
        do {
            let shots: (IBPage) -> String = { $0.images.map { IBNames.base($0) }.joined(separator: "-") }
            let pa = IBPage(image: "/L/a.jpg"), pb = IBPage(image: "/L/b.jpg"), pc = IBPage(image: "/L/c.jpg")
            func rec(_ p: IBPage, _ fp: String, images: [String]? = nil) -> IBLiveRecord {
                return IBLiveRecord(base: "B_" + shots(p), rev: 0, pdf: "/D/B_" + shots(p) + ".pdf", fingerprint: fp, source: p.images[0],
                                    images: images ?? p.images)
            }
            let recs = [pa.id: rec(pa, "fa"), pb.id: rec(pb, "fb"), pc.id: rec(pc, "fc")]
            // nothing changed
            let p0 = IBLive.plan(pages: [pa, pb, pc], fingerprints: [pa.id: "fa", pb.id: "fb", pc.id: "fc"], records: recs, forced: [],
                                 inFlight: [], shots: shots)
            // b dropped onto a: a shows a+b, b's page is gone; c edited
            var ab = pa
            ab.images = ["/L/a.jpg", "/L/b.jpg"]
            let p1 = IBLive.plan(pages: [ab, pc], fingerprints: [ab.id: "fab", pc.id: "fc2"], records: recs, forced: [], inFlight: [], shots: shots)
            let combinedOK = p1.exports == [ab.id, pc.id] && p1.fresh == [ab.id] && p1.retire == [pb.id] && p1.count == 3
            // a 4-up's picture replaced: the spilled picture's new page (no record) gets a PDF of its own
            var q = IBPage(image: "/L/a.jpg")
            q.images = ["/L/a.jpg", "/L/b.jpg", "/L/c.jpg", "/L/d.jpg"]
            let spill = IBPage(image: "/L/d.jpg")
            var qNew = q
            qNew.images = ["/L/a.jpg", "/L/b.jpg", "/L/c.jpg", "/L/e.jpg"]
            let p2 = IBLive.plan(pages: [qNew, spill], fingerprints: [qNew.id: "x"], records: [q.id: rec(q, "q")], forced: [], inFlight: [], shots: shots)
            let spillOK = p2.exports == [qNew.id, spill.id] && p2.fresh == [qNew.id, spill.id] && p2.retire.isEmpty
            // an old record (no picture list) whose name still matches: a plain revision; a deleted page: retired
            let old = IBLiveRecord(base: "B_" + shots(pa), rev: 1, pdf: "/D/B_a_R.pdf", fingerprint: "fa", source: "", images: [])
            let p3 = IBLive.plan(pages: [pa], fingerprints: [pa.id: "fa-edited"], records: [pa.id: old, pb.id: rec(pb, "fb")], forced: [],
                                 inFlight: [], shots: shots)
            let oldOK = p3.exports == [pa.id] && p3.fresh.isEmpty && p3.retire == [pb.id]
            // in flight: left alone; the picture list survives the working file
            let p4 = IBLive.plan(pages: [ab, pc], fingerprints: [ab.id: "z", pc.id: "fc"], records: recs, forced: [], inFlight: [pa.id, pb.id], shots: shots)
            let rt = IBLiveRecord(json: rec(ab, "f").json)
            let names = IBCustomRef.readable("My%20Layout%202") == "My Layout 2" && IBCustomRef.readable("50% Grid") == "50% Grid"
                && IBCustomRef.readable("Plain") == "Plain"
            check("T-IB-35", "Live Binder Apply: combined pictures retire their single PDFs and get a fresh PDF; a spilled picture its own; edits stay revisions; old records work; layout names decoded",
                  p0.count == 0 && combinedOK && spillOK && oldOK && p4.exports.isEmpty && p4.retire.isEmpty
                    && rt?.images == ["/L/a.jpg", "/L/b.jpg"] && names,
                  "p0 \(p0) p1 \(p1) p2 \(p2) p3 \(p3) p4 \(p4) names \(names)")
        }

        // T-IB-37 (alpha.142): Resume lists the pictures that arrived while the binder was closed (not seen before, not
        // in the binder), oldest first; the combined files wait 20 seconds after the last new picture.
        do {
            let found: [String: [Double]] = ["/S/a.jpg": [10, 1000, 1], "/S/b.jpg": [10, 3000, 2], "/S/c.jpg": [10, 2000, 3],
                                             "/S/d.jpg": [10, 500, 4], "/S/e.jpg": [10, 2000, 5]]
            let arrived = IBLiveResume.arrived(found: found, known: ["/S/a.jpg", "/S/d.jpg"], inBinder: ["/S/e.jpg"])
            let none = IBLiveResume.arrived(found: found, known: Set(found.keys), inBinder: [])
            check("T-IB-37", "Live Binder Resume: pictures that arrived while closed, oldest first; combined files 20 s after the last picture",
                  arrived == ["/S/c.jpg", "/S/b.jpg"] && none.isEmpty && IBLive.combinedQuiet == 20, "\(arrived)")
        }

        // T-IB-38 (alpha.165): caption presets - the binder keeps its preset's steps; InstaBinder's own variables in a
        // regex step go in literally; a page with its own caption gets none; the built-ins are valid regexes and do
        // what their names say (checked here with the same regexes, NSRegularExpression as PhotoLab runs them).
        do {
            var cs = IBSettings()
            cs.captionPreset = "Mine"
            cs.captionSteps = [IBCaptionStep(find: "{jobname}.", replace: "", regex: true), IBCaptionStep(find: "Goss", replace: "For Press")]
            let back = IBSettings(json: cs.json)
            var cp = IBPage(image: "/Volumes/Share/Job/20261204_Cat.Sub_DSC1234.psd")
            let st = IBCaptions.steps(cp, cs, number: 1, total: 1)
            cp.overrideGlobal = true
            let none = IBCaptions.steps(cp, cs, number: 1, total: 1)
            var built = IBCaptionPresets.builtIn[2].steps.map { $0.problem }.compactMap { $0 }
            func run(_ s: String, _ steps: [IBCaptionStep]) -> String {
                var t = s
                for x in steps where x.regex {
                    guard let re = try? NSRegularExpression(pattern: x.find, options: x.caseSensitive ? [] : [.caseInsensitive]) else { built.append("bad"); continue }
                    t = re.stringByReplacingMatches(in: t, options: [], range: NSRange(location: 0, length: (t as NSString).length), withTemplate: x.replace)
                }
                return t
            }
            let b = IBCaptionPresets.builtIn[2].steps
            let r1 = run("20261204_Event_Gala_DSC1234_1GHzGBeK4C6Bx7FxQ9vFm2", b)
            let r2 = run("2026-12-04 Portrait_Smith_ABCDEFGHIJKLMNOPQRSTUV", b)
            let r3 = run("Foo_Abcdefgh_Ijklm_DSC1234", b)
            let problem = IBCaptionStep(find: "^{filename}(", regex: true).problem
            check("T-IB-38", "caption presets: steps kept with the binder; own variables literal in a regex step; none on an overridden page; built-in Datesort/Elvis ID preset",
                  back == cs && st.first?.find == "20261204_Cat\\.Sub." && st.last?.find == "Goss" && none.isEmpty && built.isEmpty
                    && r1 == "Event_Gala_DSC1234" && r2 == "Portrait_Smith_ABCDEFGHIJKLMNOPQRSTUV" && r3 == "Foo_Abcdefgh_Ijklm_DSC1234"
                    && problem != nil && IBCaptionStep(find: "^{filename}_\\d{3}", regex: true).problem == nil,
                  "\(back == cs) | \(st.first?.find ?? "-") | \(none.count) | \(built) | \(r1) | \(r2) | \(r3) | \(problem ?? "nil")")
        }

        // T-IB-32..34 (alpha.135): the progress bar, the top bar's buttons and the tabs' X, drawn off screen
        for r in IBUICheck.run() { check(r.code, r.what, r.ok, r.detail) }

        // T-IB-39 (alpha.166) the Live Binder's combined IDML without InDesign: a zip read back as written (mimetype
        // first, stored); two one-page IDMLs with the same ids joined - the second page's ids renamed, its layer /
        // master page / section pointed at the first's, its colour, style and font added, the section, preferences,
        // story list and the binder label updated
        do {
            let big = Data(String(repeating: "InstaBinder ", count: 400).utf8)
            let z = IBZip.write([("mimetype", Data("application/vnd.adobe.indesign-idml-package".utf8)), ("a/b.txt", big), ("empty", Data())])
            let zr = IBZip.read(z)
            let mimeFirst = z.count > 38 && String(decoding: z.subdata(in: 30..<38), as: UTF8.self) == "mimetype"
            func pkg(_ layer: String, _ master: String, _ sec: String, _ spread: String, _ page: String, _ frame: String, _ text: String,
                     graphic: String, style: String, font: String) -> [String: Data] {
                let dm = "<Document Self=\"d\" StoryList=\"ua1 ub1\"><Properties><Label><KeyValuePair Key=\"instabinder\" Value=\"old\" /></Label></Properties>\n"
                    + "<Layer Self=\"\(layer)\" Name=\"Layer 1\" />\n<idPkg:MasterSpread src=\"MasterSpreads/MasterSpread_\(master).xml\" />\n"
                    + "<idPkg:Spread src=\"Spreads/Spread_\(spread).xml\" />\n<idPkg:Story src=\"Stories/Story_ub1.xml\" />\n"
                    + "<idPkg:BackingStory src=\"XML/BackingStory.xml\" />\n<Section Self=\"\(sec)\" Length=\"1\" PageStart=\"\(page)\" AlternateLayoutLength=\"1\" />\n</Document>"
                return ["mimetype": Data("application/vnd.adobe.indesign-idml-package".utf8), "designmap.xml": Data(dm.utf8),
                        "MasterSpreads/MasterSpread_\(master).xml": Data("<idPkg:MasterSpread><MasterSpread Self=\"\(master)\" Name=\"A-Master\"></MasterSpread></idPkg:MasterSpread>".utf8),
                        "Spreads/Spread_\(spread).xml": Data(("<idPkg:Spread><Spread Self=\"\(spread)\"><Page Self=\"\(page)\" AppliedMaster=\"\(master)\" AppliedAlternateLayout=\"\(sec)\" />"
                            + "<TextFrame Self=\"\(frame)\" ParentStory=\"ub1\" ItemLayer=\"\(layer)\" /></Spread></idPkg:Spread>").utf8),
                        "Stories/Story_ub1.xml": Data("<idPkg:Story><Story Self=\"ub1\"><Content>\(text)</Content></Story></idPkg:Story>".utf8),
                        "Resources/Graphic.xml": Data(("<idPkg:Graphic><Color Self=\"Color/Black\" Name=\"Black\" />" + graphic + "</idPkg:Graphic>").utf8),
                        "Resources/Styles.xml": Data(("<idPkg:Styles><RootParagraphStyleGroup Self=\"u7\"><ParagraphStyle Self=\"ParagraphStyle/$ID/NormalParagraphStyle\" Name=\"N\" />"
                            + style + "</RootParagraphStyleGroup><RootCharacterStyleGroup Self=\"u8\"></RootCharacterStyleGroup><RootObjectStyleGroup Self=\"u9\"></RootObjectStyleGroup></idPkg:Styles>").utf8),
                        "Resources/Fonts.xml": Data(("<idPkg:Fonts><FontFamily Self=\"di1\" Name=\"Helvetica\"><Font Self=\"di1f\" Name=\"Helvetica\" /></FontFamily>" + font + "</idPkg:Fonts>").utf8),
                        "Resources/Preferences.xml": Data("<idPkg:Preferences><DocumentPreference PagesPerDocument=\"1\" /></idPkg:Preferences>".utf8)]
            }
            let pa = pkg("ul1", "um1", "usec", "us1", "up1", "ut1", "A", graphic: "", style: "", font: "")
            let pb = pkg("ulB", "umB", "usecB", "us1", "up1", "ut1", "B", graphic: "<Color Self=\"Color/InstaBinder red\" Name=\"InstaBinder red\" />",
                         style: "<ParagraphStyle Self=\"ParagraphStyle/Center Labels\" Name=\"Center Labels\" />",
                         font: "<FontFamily Self=\"di1\" Name=\"Futura\"><Font Self=\"di1f\" Name=\"Futura\" /></FontFamily>")
            let merged = IBIDML.merge([pa, pb], label: "{\"a\":1}\nx")
            let out = merged.data.flatMap { IBZip.read($0) } ?? [:]
            func t(_ k: String) -> String { return out[k].map { String(decoding: $0, as: UTF8.self) } ?? "" }
            let spreads = out.keys.filter { $0.hasPrefix("Spreads/") }.sorted(), stories = out.keys.filter { $0.hasPrefix("Stories/") }.sorted()
            let second = spreads.first(where: { $0 != "Spreads/Spread_us1.xml" }).map(t) ?? ""
            let newStory = stories.first(where: { $0 != "Stories/Story_ub1.xml" }) ?? ""
            let newStoryID = newStory.replacingOccurrences(of: "Stories/Story_", with: "").replacingOccurrences(of: ".xml", with: "")
            let dm = t("designmap.xml")
            check("T-IB-39", "combined IDML: zip read back; second page renamed and pointed at the first page's layer, master, section; resources, section, label",
                  zr?["a/b.txt"] == big && zr?["empty"] == Data() && mimeFirst && merged.problem == nil
                    && spreads.count == 2 && stories.count == 2 && t(newStory).contains("<Content>B</Content>") && !newStoryID.isEmpty && newStoryID != "ub1"
                    && second.contains("AppliedMaster=\"um1\"") && second.contains("AppliedAlternateLayout=\"usec\"") && second.contains("ItemLayer=\"ul1\"")
                    && second.contains("ParentStory=\"" + newStoryID + "\"") && !second.contains("Self=\"us1\"") && !second.contains("Self=\"up1\"")
                    && dm.contains(spreads[1].isEmpty ? "-" : "src=\"" + spreads.first(where: { $0 != "Spreads/Spread_us1.xml" })! + "\"")
                    && dm.contains("StoryList=\"ua1 ub1 " + newStoryID + "\"") && dm.contains("Length=\"2\"") && dm.contains("AlternateLayoutLength=\"2\"")
                    && dm.contains("Value=\"{&quot;a&quot;:1}&#xA;x\"") && !dm.contains("Value=\"old\"")
                    && t("Resources/Graphic.xml").contains("Color/InstaBinder red") && t("Resources/Styles.xml").contains("ParagraphStyle/Center Labels</") == false
                    && t("Resources/Styles.xml").range(of: "Center Labels\" />\n</RootParagraphStyleGroup>") != nil
                    && t("Resources/Fonts.xml").contains("Name=\"Futura\"") && t("Resources/Fonts.xml").components(separatedBy: "Self=\"di1\"").count == 2
                    && t("Resources/Preferences.xml").contains("PagesPerDocument=\"2\""),
                  "spreads \(spreads) stories \(stories) problem \(merged.problem ?? "-")")
        }

        print("PASSED \(passed) FAILED \(failed)")
        return failed == 0 ? 0 : 1
    }
}

/// A stand-in InDesign for the self-test: records each job and "makes" its files (in a set, nothing written).
final class IBFakeInDesign: IBInDesignEnv {
    var files = Set<String>()
    var jobs: [[String: Any]] = []
    var failIf = ""

    func exists(_ path: String) -> Bool { return files.contains(path) }

    func run(_ job: [String: Any], timeout: Double) -> (result: [String: Any]?, error: String?) {
        jobs.append(job)
        var made: [String] = []
        for k in ["pdf", "view", "idml", "indd"] {
            guard let p = job[k] as? String, !p.isEmpty else { continue }
            if !failIf.isEmpty && p.contains(failIf) { return (["ok": false, "error": "InDesign stopped", "log": [String]()], nil) }
            if files.contains(p) { return (["ok": false, "error": "exists", "log": [String]()], nil) }
            files.insert(p)
            made.append(p)
        }
        return (["ok": true, "made": made, "log": [String]()], nil)
    }
}
