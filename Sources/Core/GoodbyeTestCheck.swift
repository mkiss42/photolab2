// GoodbyeTestCheck.swift  (PhotoLab P24, alpha.172)
// The checks of GoodbyeTest.swift, run by --facetest (T-FACE-50..54). Only plain logic: no AppKit, no files.

import Foundation

enum GoodbyeTestCheck {
    static func run(_ check: (String, String, Bool, String) -> Void) {
        // Camera numbers in names.
        let names: [(String, String?)] = [("_DSC1234", "DSC1234"), ("DSC_1234", "DSC1234"), ("260101_Gala2026_DSC1234", "DSC1234"),
                                          ("DJI_1234", "DJI1234"), ("DJI_20260101120000_0012_D", "DJI202601011200000012"), ("_Z9A0042-Edit", "Z9A0042"),
                                          ("IMG_0042_v2", "IMG0042"), ("P1010001", "P1010001"), ("20260101", nil), ("Portrait", nil)]
        let got = names.map { ShotNumber.of($0.0) }
        check("T-FACE-50", "the camera's number found in file names, dates are not one", got == names.map { $0.1 }, "\(got)")

        // Selects back to their raws.
        typealias Shot = ShotNumber.Shot
        let raws = [Shot("_DSC0001", 100), Shot("_DSC0002", 200), Shot("_DSC0003", 300), Shot("CamB_DSC0003", 9000), Shot("_DSC0004"), Shot("Two_DSC0004"),
                    Shot("Portrait")]
        let sel = [Shot("Speech-DSC0001-final", 100), Shot("Speech_DSC0003_Approved", 9001), Shot("Speech_DSC0004"), Shot("Other_DSC9999"), Shot("portrait"),
                   Shot("Gala_DSC0001_bw", 100)]
        let m = ShotNumber.match(selects: sel, raws: raws)
        check("T-FACE-51", "selects find their raw by number; two with the same number by capture time, without one nothing is claimed",
              m.selected == [0, 3, 6] && m.unclear == [4, 5] && m.found == 4 && m.notFound == 1 && m.unclearSelects == 1, "\(m)")
        let s1 = ShotNumber.seconds(exif: "1970:01:02 00:00:01"), s2 = ShotNumber.seconds(exif: "2026:03:01 00:00:00"), s3 = ShotNumber.seconds(exif: "2026:02:28 23:59:59")
        check("T-FACE-52", "camera times as seconds", s1 == 86_401 && s2! - s3! == 1 && ShotNumber.seconds(exif: "0000:00:00 00:00:00") == nil && ShotNumber.seconds(exif: nil) == nil,
              "\(String(describing: s1)) \(String(describing: s2)) \(String(describing: s3))")

        // Examples: one per picture, by hand before a colour class before a select.
        func ex(_ id: String, _ path: String, _ v: GoodbyeVerdict, _ src: String) -> GoodbyeExample {
            return GoodbyeExample(id: id, key: GoodbyeExample.key(path), name: Paths.lastComponent(path), verdict: v, source: src, job: "/Volumes/Share/Job", added: 0)
        }
        var list: [GoodbyeExample] = []
        _ = GoodbyeExample.merge([ex("a", "/Volumes/Share/Job/A.NEF", .good, "select")], into: &list)
        let d1 = GoodbyeExample.merge([ex("b", "/Volumes/Share/Job/A.JPG", .badFace, "teach")], into: &list)
        let d2 = GoodbyeExample.merge([ex("c", "/Volumes/Share/Job/A.NEF.xmp", .good, "select"), ex("d", "/Volumes/Share/Job/B.JPG", .badEyes, "class")], into: &list)
        let same = GoodbyeExample.merge([list[0]], into: &list)
        check("T-FACE-53", "taught faces: one per picture (RAW and JPEG are one), said by hand wins over a colour class and a select",
              list.map { $0.id } == ["b", "d"] && d1.map { $0.id } == ["a"] && d2.map { $0.id } == ["c"] && same.isEmpty
                && GoodbyeExample.summary(list) == "1 bad eyes, 1 bad face, 0 good", "\(list.map { $0.id }) \(d1.map { $0.id }) \(d2.map { $0.id })")

        // The report over two made-up jobs.
        func pic(_ n: Int, eye: Float, yaw: Float, sharp: Float = 100) -> DrillPicture {
            var f = DrillFace(), back = DrillFace()
            f.eye = eye; f.yaw = yaw; f.sharpness = sharp; f.widthShare = 0.2; f.name = "Bob Example"
            back.eye = 0.31; back.yaw = 0; back.sharpness = 100; back.widthShare = 0.02; back.name = "Ann Example"
            return DrillPicture(path: "/Volumes/Share/Job/\(n).jpg", members: [], faces: [back, f], meanLuma: 120, burnt: 0)
        }
        var a = GoodbyeTestJob()
        a.pictures = [pic(1, eye: 0.30, yaw: 0), pic(2, eye: 0.24, yaw: 35), pic(3, eye: 0.15, yaw: 5), pic(4, eye: 0.30, yaw: 0), pic(5, eye: 0.21, yaw: 0)]
        a.truth = [.select, .select, .badEyes, .badFace, nil]
        a.selects = 3; a.notFound = 1
        var b = GoodbyeTestJob()
        b.pictures = [pic(1, eye: 0.29, yaw: 0), pic(2, eye: 0.17, yaw: 30, sharp: 5), pic(3, eye: 0.23, yaw: 0), pic(4, eye: 0.33, yaw: 0)]
        b.truth = [.good, .badEyes, .starred, .starred]
        var s = GoodbyeSettings()
        s.unusual = false
        let rs = GoodbyeTest.rules(s, training: nil)
        let t = GoodbyeTest.tally([a, b], GoodbyeTest.marked([a, b], rs[0]))
        var want = GoodbyeTest.Tally()
        want.selects = 1; want.selectsOf = 2; want.starred = 1; want.starredOf = 2; want.goodOf = 1; want.eyes = 2; want.eyesOf = 2; want.faceOf = 1; want.other = 1; want.otherOf = 1
        let e1 = GoodbyeTest.eyes([a, b], limit: 0.22, turned: false), e2 = GoodbyeTest.eyes([a, b], limit: 0.25, turned: true)
        let wrong = GoodbyeTest.mistakes([a, b], settings: s, training: nil)
        let text = GoodbyeTest.report([a, b], settings: s, training: nil, version: "test")
        check("T-FACE-54", "Test on Finished Jobs: known selects lost and known bad shots found per rule and head direction; \"not selected\" is not bad; no names or paths in the report",
              t == want && e1 == (good: 0, goodOf: 4, bad: 1, badOf: 1) && e2 == (good: 1, goodOf: 1, bad: 1, badOf: 1)
                && wrong.count == 2 && wrong[0].job == 0 && wrong[0].picture == 1 && wrong[1].job == 1 && wrong[1].picture == 2
                && text.contains("2 of 4 selects and starred shots lost (50.0%).")
                && !text.contains("Example") && !text.contains("/Volumes") && !GoodbyeSettings().unusual,
              "\(t) \(e1) \(e2) \(wrong)\n\(text)")

        // alpha.173: any star is known good; a mark that says bad wins; rejected (-1) and no star say nothing.
        let tr = [GoodbyeTestJob.truth(marked: nil, selected: false, stars: 1), GoodbyeTestJob.truth(marked: nil, selected: false, stars: 5),
                  GoodbyeTestJob.truth(marked: nil, selected: true, stars: 3), GoodbyeTestJob.truth(marked: .badFace, selected: false, stars: 2),
                  GoodbyeTestJob.truth(marked: .badEyes, selected: true, stars: 0), GoodbyeTestJob.truth(marked: .good, selected: false, stars: 0),
                  GoodbyeTestJob.truth(marked: nil, selected: false, stars: 0), GoodbyeTestJob.truth(marked: nil, selected: false, stars: -1)]
        check("T-FACE-55", "a starred raw counts as good, whatever the number of stars; marked bad stays bad; rejected or unstarred says nothing",
              tr == [.starred, .starred, .select, .badFace, .badEyes, .good, nil, nil], "\(tr)")
    }
}
