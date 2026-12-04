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

        // T-IB-9 the working file reads back as written; another program's JSON or a newer format is refused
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

        print("PASSED \(passed) FAILED \(failed)")
        return failed == 0 ? 0 : 1
    }
}
