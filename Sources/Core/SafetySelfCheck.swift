// SafetySelfCheck.swift
// Exercises every file operation inside a scratch folder in Find's own caches folder,
// checks the safety rules hold on this machine, then cleans up after itself.
// Anything sent to the Trash during the check is put back and removed with the scratch folder,
// so the check leaves nothing behind in the user's Trash.

import Foundation

final class SafetySelfCheck {
    let ops: FileOperations
    let files: AppFiles
    private(set) var passed = 0
    private(set) var failed = 0
    private(set) var skipped = 0
    private var failures: [String] = []
    private let report = Report(title: "PhotoLab Safety Self-Check")
    private var root = ""
    /// Items sent to the Trash during the check that must be removed from the Trash at the end.
    private var trashLeftovers: [String] = []
    private var trashBefore = Set<String>()

    init(ops: FileOperations, files: AppFiles) {
        self.ops = ops
        self.files = files
    }

    private func check(_ code: String, _ what: String, _ ok: Bool, _ detail: String = "") {
        if ok {
            passed += 1
            report.add("PASS \(code) \(what)")
        } else {
            failed += 1
            let line = "FAIL \(code) \(what)" + (detail.isEmpty ? "" : " -- \(detail)")
            failures.append(line)
            report.add(line)
        }
    }

    private func skip(_ code: String, _ what: String, _ why: String) {
        skipped += 1
        report.add("SKIP \(code) \(what) -- \(why)")
    }

    private func p(_ rel: String) -> String { return Paths.join(root, rel) }

    private func makeFile(_ rel: String, _ content: String) {
        files.writeText(content, to: p(rel))
    }

    private func read(_ path: String) -> String? {
        guard let d = FileManager.default.contents(atPath: path) else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// Run all checks. Returns the report text (numbered, ASCII).
    func run(appVersion: String, systemInfo: String) -> String {
        report.add("App version: \(appVersion)")
        report.add("System: \(systemInfo)")
        trashBefore = Set(ops.trashHistory)
        root = Paths.join(files.cachesDir, "selftest-\(Ascii.fileStamp())")
        guard files.makeDir(root) else {
            check("T-SAFE-0", "create scratch folder", false, root)
            return finish()
        }
        report.add("Scratch folder: \(root)")

        // 67 alpha.40: a report dialog is a summary however many items failed (its buttons stay on screen).
        do {
            var big = BatchReport()
            for i in 0..<300 { big.failed.append(("/Volumes/Share/Job/F_\(i).NEF", .notFound("/Volumes/Share/Job/F_\(i).NEF"))) }
            for i in 0..<40 { big.skipped.append("S_\(i).JPG") }
            for i in 0..<9 { big.notes.append("Note \(i)") }
            big.done = [("/a", "/b")]
            let text = big.dialogSummary
            let lines = text.components(separatedBy: "\n")
            check("T-SAFE-67", "report dialog: a summary (counts, one line per kind of failure), at most 16 lines for 300 failures",
                  lines.count <= 16 && text.contains("300 failed") && text.contains("300 items:") && text.count < 1500,
                  "\(lines.count) lines, \(text.count) characters")
        }

        // T-SAFE-91..93 (alpha.78): Global PhotoLab Mode's Desktop grid
        do {
            let L = DesktopLayout(width: 1000, height: 500, cellWidth: 100, cellHeight: 110)
            check("T-SAFE-91", "Desktop grid: filled like Finder's - right column first, top to bottom",
                  L.columns == 9 && L.rows == 4 && L.origin(L.slot(0)) == (890, 10) && L.slot(5).key == "1,1"
                    && L.slot(atX: 950, y: 20).key == "0,0" && L.slot(atX: 720, y: 240).key == "2,2")
            let p = L.place(["a", "b", "c", "d", "e"], saved: ["c": "2,1", "d": "2,1", "e": "99,0"])
            check("T-SAFE-92", "Desktop: a saved spot is kept, a clash or an off-grid spot takes the next free slot, nothing shares a slot",
                  p["c"]?.key == "2,1" && p["a"]?.key == "0,0" && p["b"]?.key == "0,1" && p["d"]?.key == "0,2" && p["e"]?.key == "0,3"
                    && Set(p.values).count == 5, "\(p.mapValues { $0.key })")
            let m = L.move([("a", DesktopSlot(col: 0, row: 0)), ("b", DesktopSlot(col: 0, row: 1))], grabbed: DesktopSlot(col: 0, row: 0),
                           to: DesktopSlot(col: 3, row: 2), others: [DesktopSlot(col: 3, row: 3)])
            check("T-SAFE-93", "Desktop: items dragged together keep their places relative to each other, around taken slots",
                  m["a"]?.key == "3,2" && m["b"]?.key == "2,3", "\(m.mapValues { $0.key })")
        }

        // T-SAFE-94 / 95 (alpha.84): custom icon files; Finder's Desktop arrangement
        do {
            let i = ICNSWriter.make([16: Data([1, 2, 3]), 32: Data([4]), 1024: Data([9, 9])])
            let el = ICNSWriter.elements(i) ?? []
            check("T-SAFE-94", "Custom icons: the icns file holds every size given, Retina ones under their own codes",
                  el.map { $0.type } == ["icp4", "icp5", "ic11", "ic10"] && el.map { $0.length } == [11, 9, 9, 10]
                    && ICNSWriter.pixelSizes == [16, 32, 64, 128, 256, 512, 1024], "\(el)")
            let ds = DSStore.build([("Jobs", 1200, 80), ("Caf\u{E9} name.jpg", -300, 500)])
            let pos = DSStore.iconPositions(ds)
            check("T-SAFE-95", "Finder's Desktop arrangement is read from .DS_Store (names, negative positions on a display to the left)",
                  pos.count == 2 && pos["Jobs"].map { $0.x == 1200 && $0.y == 80 } == true
                    && pos["Caf\u{E9} name.jpg"].map { $0.x == -300 && $0.y == 500 } == true
                    && DSStore.iconPositions(Data([0, 0, 0, 1, 66, 117, 100])).isEmpty, "\(pos.mapValues { "\($0.x),\($0.y)" })")
        }

        // T-SAFE-96 (alpha.90): the Contact Sheet's Include menu
        do {
            var inc = SheetInclude()
            let types = SheetInclude.typesPresent(["a.NEF", "b.nef", "c.jpg", "d.mov", "e.xmp", "README"]).map { $0.ext }
            // alpha.106 (user): everything shown at first
            let start = inc.shows(name: "a.NEF") && inc.shows(name: "c.jpg") && inc.shows(name: "d.mov") && inc.shows(name: "e.xmp")
                && inc.shows(name: "README") && inc.folders && inc.isDefault
            inc.toggle("mov")
            inc.toggle("nef")
            let mixed = inc.photosState(types) == -1 && !inc.shows(name: "d.MOV") && !inc.shows(name: "x.nef")
            inc.setPhotos(false, present: types)
            let off = inc.photosState(types) == 0 && !inc.shows(name: "c.jpg") && !inc.shows(name: "d.mov") && inc.shows(name: "e.xmp")
            inc.setPhotos(true, present: types)
            check("T-SAFE-96", "Contact Sheet Include: everything shown at first (alpha.106); each type and all photos switch on and off",
                  start && mixed && off && inc.photosState(types) == 1 && types == ["jpg", "nef", "", "mov", "xmp"] && !inc.isDefault,
                  "\(types) \(inc.overrides)")
            // alpha.109: remembered as a plain dictionary and read back the same
            inc.folders = false
            let back = SheetInclude(stored: inc.stored)
            check("T-SAFE-96b", "Contact Sheet Include remembered and read back unchanged; nothing stored = everything shown",
                  back == inc && SheetInclude(stored: nil).isDefault && SheetInclude(stored: ["junk": 1]).isDefault, "\(back.overrides)")
        }

        // T-SAFE-97 (alpha.95): File Info beside the preview - Photo Mechanic's variables, empty lines left out,
        // and what a preset needs read
        do {
            let rec: [String: Any] = ["Nikon:ShutterCount": 12345, "ExifIFD:DateTimeOriginal": "2026:11:26 14:30:05",
                                      "IFD0:Model": "NIKON Z 9", "Nikon:SerialNumber": "3000123", "ExifIFD:FocalLength": "70.0 mm",
                                      "ExifIFD:ISO": 400, "ExifIFD:FNumber": 2.8, "ExifIFD:ExposureTime": "1/500",
                                      "ExifIFD:ExposureCompensation": "+1/3", "Nikon:FlashExposureComp": 0,
                                      "ExifIFD:ExposureProgram": "Manual", "Nikon:FocusMode": "AF-C", "ExifIFD:WhiteBalance": "Auto",
                                      "Nikon:WhiteBalance": "Auto1", "ExifIFD:ColorSpace": "sRGB",
                                      "XMP-dc:Description": "A caption", "XMP-iptcExt:PersonInImage": ["Ann Example", "Bob Example"]]
            let out = InfoTemplate.render(InfoTemplate.defaultText, rec: rec, path: "/Volumes/Share/Job/Raws/A_0042.NEF")
            let want = "12345\nRaws\nDate: 2026-11-26 | 14:30:05\nCamera: NIKON Z 9 | 3000123\nFrame #: 0042\nLens (mm): 70\n"
                + "400 | f2.8 | 1/500s\nExp. Comp.: +1/3 | Flash Comp.: 0\nProgram: Manual\nFocus Mode: AF-C\nWhite Bal.: Auto1\n"
                + "Color: sRGB\n\nAnn Example, Bob Example\n\nA caption"
            let n1 = InfoTemplate.needs(InfoTemplate.defaultText)
            let n2 = InfoTemplate.needs("{filename}\n{folder-1} {fbas:0,3}")
            let n3 = InfoTemplate.needs("{caption} {EXIF:Make}")
            let back = InfoTemplate.decode(InfoTemplate.encode(InfoTemplate.builtIn + [InfoPreset(name: "Mine", text: "{iso}")]))
            check("T-SAFE-97", "File Info: Photo Mechanic's variables worked out, empty lines left out, maker-note values preferred; what a preset needs read",
                  out == want && n1.fields && n1.camera && !n2.fields && !n2.camera && n3.fields && n3.camera
                    && back.count == InfoTemplate.builtIn.count + 1 && back.last?.name == "Mine" && InfoTemplate.decode(nil) == InfoTemplate.builtIn,
                  out.replacingOccurrences(of: "\n", with: "|"))
        }

        // T-SAFE-98 (alpha.95): Comm - message-box messages read without their brackets; /clear
        do {
            let a = CommText.shown("[Lunch in 5] see you")
            let b = CommText.shown("[ Call me ]")
            let c = CommText.shown("file [1].jpg is ready")
            check("T-SAFE-98", "Comm: a message-box message shows without its square brackets; other text unchanged; /clear recognised",
                  a == "Lunch in 5 see you" && b == "Call me" && c == "file [1].jpg is ready"
                    && CommText.isClear(" /Clear ") && !CommText.isClear("/clear now"), "\(a) | \(b) | \(c)")
        }

        // T-SAFE-100 (alpha.97): Adjust Camera Dates and Times - the clock moved across days, months, years
        // and a leap day; fraction and time zone kept; IPTC date and time moved together; a date alone moves
        // as its noon; partial dates left alone; "all to one time"; the read-back check
        do {
            func moved(_ s: String, _ n: Int) -> String { return CaptureStamp.parse(s)?.shifted(by: n).text ?? "-" }
            let clocks = [moved("2026:12:31 23:30:00", 3600), moved("2024:02:28 22:00:00", 3 * 3600), moved("2025:03:01 01:00:00", -2 * 3600),
                          moved("2026:11:21 10:30:00.12+02:00", -3 * 3600), moved("2026:11:21", -3 * 3600), moved("2026:11:21", -86400),
                          moved("23:50:00+01:00", 1200), moved("1969:12:31 23:59:59", 2)]
            let clocksOK = clocks == ["2027:01:01 00:30:00", "2024:02:29 01:00:00", "2025:02:28 23:00:00", "2026:11:21 07:30:00.12+02:00",
                                      "2026:11:21", "2026:11:20", "00:10:00+01:00", "1970:01:01 00:00:01"]
            let rec: [String: Any] = ["ExifIFD:DateTimeOriginal": "2026:11:21 00:30:00", "IPTC:DateCreated": "2026:11:21",
                                      "IPTC:TimeCreated": "00:30:00+01:00", "XMP-photoshop:DateCreated": "2026", "IFD0:Model": "X"]
            let plan = CaptureTimes.plan(rec, .shift(-3600))
            let planOK = plan == ["ExifIFD:DateTimeOriginal": "2026:11:20 23:30:00", "IPTC:DateCreated": "2026:11:20", "IPTC:TimeCreated": "23:30:00+01:00"]
            let target = CaptureStamp.parse("2025:01:02 03:04:05") ?? CaptureStamp()
            let all = CaptureTimes.plan(["ExifIFD:CreateDate": "2026:11:21 10:30:00", "XMP-xmp:CreateDate": "2026:11:21 10:30:00.55-05:00"], .setAll(target))
            let allOK = all == ["ExifIFD:CreateDate": "2025:01:02 03:04:05", "XMP-xmp:CreateDate": "2025:01:02 03:04:05-05:00"]
            let checkOK = CaptureTimes.check(plan, readBack: plan) == nil && CaptureTimes.check(plan, readBack: rec) != nil
                && CaptureTimes.check(["IPTC:TimeCreated": "10:00:00"], readBack: ["IPTC:TimeCreated": "10:00:00+00:00"]) == nil
            let badOK = CaptureStamp.parse("0000:00:00 00:00:00") == nil && CaptureStamp.parse("2026:02:30 10:00:00") == nil
                && CaptureStamp.parse("junk") == nil && CaptureStamp.parse("2026") == nil && CaptureStamp.parse("2026:11") == nil
            let restOK = CaptureTimes.plan(rec, .shift(0)).isEmpty && CaptureTimes.seconds(days: 1, hours: -2, minutes: 0, seconds: 5) == 79205
                && CaptureTimes.describe(-10800) == "-3 h" && CaptureTimes.describe(90061) == "+1 day 1 h 1 min 1 s"
                && CaptureTimes.original(["IPTC:DateCreated": "2026:11:21", "IPTC:TimeCreated": "10:00:00"])?.text == "2026:11:21 10:00:00"
                && CaptureTimes.writeArgs(["IPTC:DateCreated": "2026:11:20"]) == ["-IPTC:DateCreated=2026:11:20"]
            // alpha.99: the forms PhotoLab's own writers take (in place, sidecars)
            let own = CaptureTimes.ownForm(["ExifIFD:DateTimeOriginal": "2026:11:20 23:30:00", "XMP-xmp:CreateDate": "2026:11:20 23:30:00.5+01:00",
                                            "IPTC:DateCreated": "2026:11:20", "IPTC:TimeCreated": "23:30:00+01:00", "XMP-exif:DateTimeOriginal": ""])
            let ownOK = own?.exif == [0x9003: "2026:11:20 23:30:00"] && own?.xmp.count == 2
                && own?.xmp.first(where: { $0.0.local == "CreateDate" })?.1 == ["2026-11-20T23:30:00.5+01:00"]
                && own?.xmp.first(where: { $0.0.local == "DateTimeOriginal" })?.1 == []
                && own?.iptc.first(where: { $0.0 == 55 })?.1 == ["20261120"] && own?.iptc.first(where: { $0.0 == 60 })?.1 == ["233000+0100"]
                && CaptureTimes.iim("10:00:00Z") == "100000+0000" && CaptureTimes.ownForm(["IFD0:ModifyDate": "2026:11:20 23:30:00"]) == nil
            check("T-SAFE-100", "Adjust Camera Dates and Times: the clock moves across days, months, years and leap days; fraction and time zone kept; IPTC date + time together; set all; checked",
                  clocksOK && planOK && allOK && checkOK && badOK && restOK && ownOK, "\(clocks) \(plan) \(all) own \(ownOK)")
        }

        // T-SAFE-101 (alpha.97): Delete Metadata - what each kind of file loses; Exif never from a RAW, the
        // colour profile never from a RAW or a Photoshop file; sidecars and unknown files left; the check
        do {
            let all = StripChoice()
            let jpg = MetaStrip.plan("/Volumes/Share/Job/A_0001.jpg", all)
            let nef = MetaStrip.plan("/Volumes/Share/Job/A_0001.NEF", all)
            let nefExif = MetaStrip.plan("/Volumes/Share/Job/A_0001.NEF", StripChoice(exif: true, iptc: false, xmp: false, tiff: false, icc: false))
            var withICC = all
            withICC.icc = true
            let psd = MetaStrip.plan("/Volumes/Share/Job/A_0001.psd", withICC)
            let tif = MetaStrip.plan("/Volumes/Share/Job/A_0001.tif", withICC)
            let ok = jpg.args == ["-EXIF:all=", "-IPTC:all=", "-XMP:all=", "-IFD0:ImageDescription=", "-IFD0:Artist="] && jpg.skip == nil
                && !nef.args.contains("-EXIF:all=") && nef.args.contains("-XMP:all=") && nef.exifKeptRaw && nef.skip == nil
                && nefExif.skip != nil && nefExif.args.isEmpty
                && psd.iccKept && !psd.args.contains("-ICC_Profile=") && psd.args.contains("-EXIF:all=") && tif.args.contains("-ICC_Profile=")
                && MetaStrip.plan("/Volumes/Share/Job/A_0001.xmp", all).skip != nil && MetaStrip.plan("/Volumes/Share/Job/notes.txt", all).skip != nil
                && !StripChoice().icc && StripChoice(exif: false, iptc: false, xmp: false, tiff: false, icc: false).isEmpty
                && MetaStrip.plan("/Volumes/Share/Job/A_0001.NEF", all, rawInside: false).skip != nil
                && MetaStrip.plan("/Volumes/Share/Job/A_0001.DNG", all, rawInside: false).skip == nil
                && MetaStrip.plan("/Volumes/Share/Job/A_0001.jpg", all, rawInside: false).skip == nil
            let checks = MetaStrip.check(jpg, file: "/x/a.jpg", readBack: ["SourceFile": "/x/a.jpg"]) == nil
                && MetaStrip.check(jpg, file: "/x/a.jpg", readBack: ["IPTC:Keywords": "a"]) != nil
                && MetaStrip.check(jpg, file: "/x/a.jpg", readBack: ["IFD0:Make": "a"]) != nil
                && MetaStrip.check(jpg, file: "/x/a.jpg", readBack: ["XMP-xmp:Rating": 3]) != nil
                && MetaStrip.check(tif, file: "/x/a.tif", readBack: ["IFD0:ImageWidth": 60]) == nil
                && MetaStrip.check(tif, file: "/x/a.tif", readBack: ["IFD0:Artist": "me"]) != nil
                && MetaStrip.check(tif, file: "/x/a.tif", readBack: ["ICC-header:ProfileClass": "x"]) != nil
                && MetaStrip.check(nef, file: "/x/a.NEF", readBack: ["ExifIFD:ISO": 400]) == nil
            check("T-SAFE-101", "Delete Metadata: what each file type loses; never Exif from a RAW, never the colour profile of a RAW or PSD; the read-back check",
                  ok && checks, "\(jpg.args) \(nef.args) \(psd.args)")
        }

        // T-SAFE-102 (alpha.99): Exif dates changed in place - the 20 bytes of the entry where they are, in a
        // TIFF-type file and in a JPEG's Exif segment; nothing else; refused when the entry is not there as asked
        do {
            var t = Data()
            func u16(_ v: Int) { t.append(UInt8(v & 0xFF)); t.append(UInt8(v >> 8 & 0xFF)) }
            func u32(_ v: Int) { u16(v & 0xFFFF); u16(v >> 16 & 0xFFFF) }
            t.append(contentsOf: [0x49, 0x49, 0x2A, 0x00]); u32(8)
            u16(2); u16(0x0112); u16(3); u32(1); u16(1); u16(0); u16(0x8769); u16(4); u32(1); u32(38); u32(0)
            u16(1); u16(0x9003); u16(2); u32(20); u32(56); u32(0)
            t.append(Data("2026:11:21 10:30:00".utf8)); t.append(0)
            let new = "2026:11:21 11:30:00"
            let tw = InPlaceMeta.exifTextWrites(ByteView(t), jpeg: false, [0x9003: new])
            var j = Data([0xFF, 0xD8, 0xFF, 0xE1, UInt8((8 + t.count) >> 8), UInt8((8 + t.count) & 0xFF)])
            j.append(Data("Exif".utf8)); j.append(contentsOf: [0, 0]); j.append(t); j.append(contentsOf: [0xFF, 0xD9])
            let jw = InPlaceMeta.exifTextWrites(ByteView(j), jpeg: true, [0x9003: new])
            let ok = tw?.count == 1 && tw?.first?.offset == 56 && tw?.first?.data == Data(new.utf8) + Data([0])
                && jw?.count == 1 && jw?.first?.offset == 68 && jw?.first?.data == Data(new.utf8) + Data([0])
                && InPlaceMeta.exifTextWrites(ByteView(t), jpeg: false, [0x9004: new]) == nil
                && InPlaceMeta.exifTextWrites(ByteView(t), jpeg: false, [0x9003: "2026:11:21 11:30"]) == nil
                && InPlaceMeta.exifTextWrites(ByteView(t), jpeg: true, [0x9003: new]) == nil
            check("T-SAFE-102", "Exif dates in place: the entry's 20 bytes where they are (TIFF-type file and JPEG); refused when not there as asked",
                  ok, "\(String(describing: tw?.first?.offset)) \(String(describing: jw?.first?.offset))")
        }

        // T-SAFE-103 (alpha.100, LAYOUT.md 3): which Contact Sheet takes "Open in Contact Sheet"
        do {
            typealias B = SheetRouting.Box
            let src = B(x: 0, y: 0, width: 400, height: 600)
            // right and level beats nearer ones below or to the left; then right below; then anything
            let a = SheetRouting.dockedTarget(source: src, sheets: [B(x: 0, y: 600, width: 400, height: 300),
                                                                    B(x: 900, y: 0, width: 400, height: 600),
                                                                    B(x: 401, y: 0, width: 400, height: 600)])
            let b = SheetRouting.dockedTarget(source: src, sheets: [B(x: -500, y: 0, width: 400, height: 600),
                                                                    B(x: 401, y: 700, width: 400, height: 300)])
            let c = SheetRouting.dockedTarget(source: src, sheets: [B(x: -900, y: 0, width: 400, height: 600),
                                                                    B(x: 0, y: 601, width: 400, height: 300)])
            let none = SheetRouting.dockedTarget(source: src, sheets: [])
            typealias F = SheetRouting.Floating
            let f1 = SheetRouting.floatingTarget([F(lastActive: 1, visible: true, minimized: false, onThisDesktop: true),
                                                  F(lastActive: 2, visible: true, minimized: false, onThisDesktop: true)])
            let f2 = SheetRouting.floatingTarget([F(lastActive: 1, visible: false, minimized: false, onThisDesktop: false),
                                                  F(lastActive: 2, visible: true, minimized: true, onThisDesktop: true),
                                                  F(lastActive: 0, visible: true, minimized: false, onThisDesktop: true)])
            let f3 = SheetRouting.floatingTarget([F(lastActive: 3, visible: true, minimized: false, onThisDesktop: false),
                                                  F(lastActive: 1, visible: false, minimized: false, onThisDesktop: false)])
            let f4 = SheetRouting.floatingTarget([F(lastActive: 3, visible: true, minimized: false, onThisDesktop: false)])
            check("T-SAFE-103", "Contact Sheet routing: docked - right and level first, then right, then nearest; floating - last active unless minimized or on another desktop, then visible here, then hidden with Esc, else a new one",
                  a == 2 && b == 1 && c == 1 && none == nil && f1 == 1 && f2 == 2 && f3 == 1 && f4 == nil,
                  "\(String(describing: a)) \(String(describing: b)) \(String(describing: c)) \(String(describing: f1)) \(String(describing: f2)) \(String(describing: f3)) \(String(describing: f4))")
        }

        // T-SAFE-104 (alpha.101, LAYOUT.md 4): the pane tree - split right / down, a window edge, close, move,
        // arrange, reopening (old flat windows, saved trees)
        do {
            var l = PaneLayout.leaf(1)
            l.insert(2, beside: 1, edge: .right)
            l.insert(3, beside: 2, edge: .bottom)
            l.insert(4, beside: 1, edge: .right)
            let a = l.leaves == [1, 4, 2, 3] && l.vertical && l.fractions == [0.25, 0.25, 0.5] && l.children[2].vertical == false
            l.insertAtWindowEdge(5, edge: .bottom)
            let b = l.leaves == [1, 4, 2, 3, 5] && !l.vertical && l.children.count == 2 && l.children[0].vertical
            l.remove(2)
            let c = l.leaves == [1, 4, 3, 5] && l.children[0].children.count == 3 && l.children[0].children[2].pane == 3
            let d = !l.move(1, by: -1) && l.move(1, by: 1) && l.leaves == [4, 1, 3, 5] && !l.canMove(4).earlier && l.canMove(4).later
            l.arrange(around: 4, vertical: false)
            let sum = l.fractions.reduce(0, +)
            let e = !l.vertical && l.children.count == 4 && l.leaves == [4, 1, 3, 5] && abs(sum - 1) < 1e-9 && l.parentVertical(of: 5) == false
            let back = (try? JSONEncoder().encode(l)).flatMap { try? JSONDecoder().decode(PaneLayout.self, from: $0) }
            let f = back?.leaves == l.leaves && back?.children.count == 4
                && l.renumbered([4: 0, 1: 1, 3: 2, 5: 3]).leaves == [0, 1, 2, 3]
            let flat = PaneLayout.flat([0, 1, 2], stacked: true, sizes: [100, 100, 200])
            var one = PaneLayout.leaf(7)
            let g = !flat.vertical && flat.fractions == [0.25, 0.25, 0.5] && PaneLayout.flat([0], stacked: false) == .leaf(0)
                && !one.remove(7) && one == .leaf(7) && one.parentVertical(of: 7) == nil
            // alpha.101: a whole window's panes docked at once, keeping their arrangement
            var m = PaneLayout.split(true, [.leaf(1), .leaf(2)])
            m.insert(node: .split(true, [.leaf(8), .leaf(9)]), beside: 2, edge: .right)
            let h = m.leaves == [1, 2, 8, 9] && m.children.count == 4 && m.fractions == [0.5, 0.25, 0.125, 0.125]
            m.insertAtWindowEdge(node: .split(false, [.leaf(5), .leaf(6)]), edge: .top)
            let i = m.leaves == [5, 6, 1, 2, 8, 9] && !m.vertical && m.children.count == 3 && m.children[2].vertical
            m.insert(node: .leaf(1), beside: 2, edge: .left)            // already there: nothing changes
            let j = m.leaves == [5, 6, 1, 2, 8, 9]
            check("T-SAFE-104", "Pane tree: split right and down, a window edge, close (its room to the neighbours), move, arrange (same-way splits merge), saved and read back, old flat windows, a window's panes docked at once",
                  a && b && c && d && e && f && g && h && i && j, "\(a) \(b) \(c) \(d) \(e) \(f) \(g) \(h) \(i) \(j) \(l.leaves) \(m.leaves)")
        }

        // T-SAFE-105 (alpha.108, Updater): which dropped file is an update, version order, newer only,
        // settled files only, the macOS minimum, and AppFiles refusing to replace any app but the running one
        do {
            func v(_ s: String) -> AppVersion? { return AppVersion(s) }
            let order = ["1.0.0-alpha.9", "1.0.0-alpha.10", "1.0.0-alpha.108", "1.0.0-beta", "1.0.0-beta.2", "1.0.0", "1.0.1", "1.2.0", "2.0.0"]
            let vs = order.compactMap(v)
            var sorted = vs.count == order.count
            for i in 1..<vs.count where !(vs[i - 1] < vs[i]) || vs[i] < vs[i - 1] { sorted = false }
            let a = sorted && v("1.0.0-alpha.108") == v("1.0.0-alpha.108") && !(v("1.0.0")! < v("1.0.0")!)
            let b = v("1.0") == nil && v("1.0.0-") == nil && v("1.0.0-alpha..1") == nil && v("x.0.0") == nil
                && v("1.0.0-alpha 1") == nil && v("") == nil && v("1.0.0-al/pha") == nil
            let names = ["PhotoLab-1.0.0-alpha.107.zip", "PhotoLab-1.0.0-alpha.110.zip", "PhotoLab-1.0.0-alpha.109.zip",
                         "PhotoLab-1.0.0-alpha.111 (1).zip", "PhotoLab-1.0.0-alpha.112.zip.download", "._PhotoLab-1.0.0-alpha.113.zip",
                         "PhotoLab-1.0.0-alpha.114.dmg", "Other-1.0.0-alpha.115.zip", "PhotoLab-.zip", ".DS_Store"]
            let cur = v("1.0.0-alpha.108")!
            let pick = UpdateDrop.newest(names, newerThan: cur)
            let c = pick?.name == "PhotoLab-1.0.0-alpha.110.zip" && pick?.version.text == "1.0.0-alpha.110"
                && UpdateDrop.newest(names, newerThan: v("1.0.0-alpha.110")!) == nil
                && UpdateDrop.newest(["PhotoLab-1.0.0-alpha.108.zip", "PhotoLab-1.0.0-alpha.100.zip"], newerThan: cur) == nil
                && UpdateDrop.fileName(for: "1.0.0-alpha.110") == "PhotoLab-1.0.0-alpha.110.zip"
                && UpdateDrop.folder(root: "/Volumes/Share/Software/") == "/Volumes/Share/Software/PhotoLabApp"
            let s1 = UpdateDrop.Seen(name: "PhotoLab-1.0.0-alpha.110.zip", size: 100, modified: 5)
            let s2 = UpdateDrop.Seen(name: "PhotoLab-1.0.0-alpha.110.zip", size: 200, modified: 6)
            let s0 = UpdateDrop.Seen(name: "PhotoLab-1.0.0-alpha.110.zip", size: 0, modified: 6)
            let d = !UpdateDrop.isSettled(previous: nil, now: s1) && !UpdateDrop.isSettled(previous: s1, now: s2)
                && UpdateDrop.isSettled(previous: s2, now: s2) && !UpdateDrop.isSettled(previous: s0, now: s0)
            let h = UpdateDrop.inside(["PhotoLab.app", "__MACOSX", ".DS_Store"]) == .app("PhotoLab.app")
                && UpdateDrop.inside(["PhotoLab-1.0.0-alpha.116.zip"]) == .zip("PhotoLab-1.0.0-alpha.116.zip")
                && UpdateDrop.inside(["a.zip", "b.zip"]) == .bad && UpdateDrop.inside([]) == .bad
                && UpdateDrop.inside(["A.app", "B.app"]) == .bad && UpdateDrop.inside(["readme.txt"]) == .bad
            let mins = [UpdateDrop.systemVersion("10.13"), UpdateDrop.systemVersion("11.0"), UpdateDrop.systemVersion("12.0.1")]
            let e = mins.allSatisfyCompat { $0 != nil } && UpdateDrop.systemVersion("x") == nil
                && UpdateDrop.systemMeets((10, 13, 6), minimum: (10, 13, 0)) && !UpdateDrop.systemMeets((10, 15, 7), minimum: (12, 0, 0))
                && UpdateDrop.systemMeets((26, 1, 0), minimum: (11, 0, 0)) && !UpdateDrop.systemMeets((12, 0, 0), minimum: (12, 0, 1))
            // AppFiles: only the running PhotoLab may be replaced (another app, a translocated copy: refused).
            let saved = files.ownBundle
            files.ownBundle = "/Applications/PhotoLab.app"
            let f = files.updateSibling(of: "/Applications/Other.app") == nil
                && files.swapAppUpdate(bundle: "/Applications/Other.app").error != nil
                && files.stageAppUpdate(Paths.join(root, "x.app"), bundle: "/Applications/Other.app") != nil
                && files.updateSibling(of: "/Applications/PhotoLab.app") == "/Applications/" + AppFiles.updateSiblingName
            files.ownBundle = "/private/var/folders/x/AppTranslocation/ABC/d/PhotoLab.app"
            let g = files.updateSibling(of: "/private/var/folders/x/AppTranslocation/ABC/d/PhotoLab.app") == nil
            files.ownBundle = saved
            check("T-SAFE-105", "Updates: version order, only PhotoLab-<version>.zip, one app or one zip inside, newer only, settled files only, macOS minimum, only the running PhotoLab replaced",
                  a && b && c && d && e && f && g && h, "\(a) \(b) \(c) \(d) \(e) \(f) \(g) \(h) \(String(describing: pick?.name))")
        }

        // T-SAFE-106 (alpha.110, plugin protocol 4): a plugin's working file replaced whole - only the allowed
        // extension, only an existing plain file, read back before it takes the old one's place, nothing left beside it
        do {
            makeFile("wf/Job.instabinder", "{\"v\":1}")
            makeFile("wf/Job.txt", "keep")
            let wf = p("wf/Job.instabinder")
            let okSave = (try? ops.writeWorkingFile(Data("{\"v\":2}".utf8), replacing: wf, allowedExtensions: ["instabinder"])) == wf
            let a = okSave && read(wf) == "{\"v\":2}"
            let b = (try? ops.writeWorkingFile(Data("x".utf8), replacing: p("wf/Job.txt"), allowedExtensions: ["instabinder"])) == nil
                && read(p("wf/Job.txt")) == "keep"
            let c = (try? ops.writeWorkingFile(Data("x".utf8), replacing: p("wf/Missing.instabinder"), allowedExtensions: ["instabinder"])) == nil
                && !Sys.exists(p("wf/Missing.instabinder"))
            _ = files.makeDir(p("wf/Folder.instabinder"))
            let d = (try? ops.writeWorkingFile(Data("x".utf8), replacing: p("wf/Folder.instabinder"), allowedExtensions: ["instabinder"])) == nil
            let left = ((try? FileManager.default.contentsOfDirectory(atPath: p("wf"))) ?? []).sorted()
            let e = left == ["Folder.instabinder", "Job.instabinder", "Job.txt"]
            check("T-SAFE-106", "Plugin working file: replaced whole and read back; other extensions, missing files and folders refused; nothing left beside it",
                  a && b && c && d && e, "\(a) \(b) \(c) \(d) \(left)")
        }

        // 1-2 New folder, and a second one gets a unique name
        do {
            let (f1, _) = try ops.createFolder(in: root, name: "untitled folder")
            let (f2, _) = try ops.createFolder(in: root, name: "untitled folder")
            check("T-SAFE-1", "new folder is created", Sys.exists(f1))
            check("T-SAFE-2", "second new folder gets a unique name, first untouched",
                  Paths.lastComponent(f2) == "untitled folder 2" && Sys.exists(f1), "got \(Paths.lastComponent(f2))")
        } catch {
            check("T-SAFE-1", "new folder is created", false, "\(error)")
        }

        // 3 Rename
        makeFile("a.txt", "AAA")
        makeFile("b.txt", "BBB")
        do {
            let (np, _) = try ops.rename(p("a.txt"), to: "renamed.txt")
            check("T-SAFE-3", "rename works and keeps content", np == p("renamed.txt") && read(np) == "AAA" && !Sys.exists(p("a.txt")))
        } catch {
            check("T-SAFE-3", "rename works and keeps content", false, "\(error)")
        }

        // alpha.96: a folder renamed while a pane shows it is found again under its new name (same folder)
        _ = files.makeDir(p("shown"))
        _ = files.makeDir(p("other"))
        let shownID = FolderIdentity.of(p("shown"))
        if let _ = try? ops.rename(p("shown"), to: "shown renamed") {
            let found = FolderWatchCheck.renamed(p("shown"), watched: shownID)
            let none = FolderWatchCheck.renamed(p("other-gone"), watched: FolderIdentity.of(p("other")).map { FolderIdentity(device: $0.device, inode: $0.inode &+ 99_999_999) })
            check("T-SAFE-99", "a renamed folder shown in a pane is found under its new name; an unknown one is not",
                  found == p("shown renamed") && none == nil, "\(String(describing: found))")
        } else {
            check("T-SAFE-99", "a renamed folder shown in a pane is found under its new name", false, "rename refused")
        }

        // 4 Rename onto an existing name is refused; both files intact
        do {
            _ = try ops.rename(p("renamed.txt"), to: "b.txt")
            check("T-SAFE-4", "rename onto existing name is refused", false, "rename was allowed")
        } catch {
            check("T-SAFE-4", "rename onto existing name is refused, both files intact",
                  read(p("renamed.txt")) == "AAA" && read(p("b.txt")) == "BBB")
        }

        // 5 Case-only rename
        makeFile("case.txt", "CASE")
        do {
            let (np, _) = try ops.rename(p("case.txt"), to: "CASE.txt")
            let names = files.list(root)
            check("T-SAFE-5", "case-only rename", names.contains("CASE.txt") && !names.contains("case.txt") && read(np) == "CASE",
                  "names: \(names.joined(separator: ","))")
        } catch {
            check("T-SAFE-5", "case-only rename", false, "\(error)")
        }

        // 6 Invalid names refused
        let bad = ["", "..", "a/b", "a:b", String(repeating: "x", count: 256)]
        var allRefused = true
        for n in bad {
            if (try? ops.rename(p("b.txt"), to: n)) != nil { allRefused = false }
        }
        check("T-SAFE-6", "invalid names are refused", allRefused && read(p("b.txt")) == "BBB")

        // 7-8 Trash and put back (undo)
        makeFile("trashme.txt", "TRASH")
        let tr = ops.trash([p("trashme.txt")])
        if let rec = tr.undo, tr.failed.isEmpty, let t = tr.done.first?.to {
            check("T-SAFE-7", "move to Trash: original gone, item present in Trash",
                  !Sys.exists(p("trashme.txt")) && read(t) == "TRASH")
            do {
                _ = try ops.undo(rec)
                check("T-SAFE-8", "undo Trash puts the item back intact", read(p("trashme.txt")) == "TRASH" && !Sys.exists(t))
            } catch {
                check("T-SAFE-8", "undo Trash puts the item back intact", false, "\(error)")
            }
        } else {
            let why = tr.failed.first?.error.description ?? "no result"
            check("T-SAFE-7", "move to Trash", false, why)
        }

        // 9 Trash of a missing item reports an error and changes nothing
        let tr2 = ops.trash([p("does-not-exist.txt")])
        check("T-SAFE-9", "trashing a missing item is reported as failed", tr2.failed.count == 1 && tr2.done.isEmpty)

        // 10 Move within a volume
        _ = files.makeDir(p("dest"))
        makeFile("m1.txt", "M1")
        let mv = ops.move([p("m1.txt")], into: p("dest"), choose: { _ in .cancel })
        check("T-SAFE-10", "move into folder", read(p("dest/m1.txt")) == "M1" && !Sys.exists(p("m1.txt")) && mv.failed.isEmpty)
        if let u = mv.undo {
            do {
                _ = try ops.undo(u)
                check("T-SAFE-11", "undo move puts it back", read(p("m1.txt")) == "M1" && !Sys.exists(p("dest/m1.txt")))
            } catch {
                check("T-SAFE-11", "undo move puts it back", false, "\(error)")
            }
        } else {
            check("T-SAFE-11", "undo move puts it back", false, "no undo record")
        }

        // 12 Move with a name clash: skip leaves both untouched
        makeFile("dest/m1.txt", "OTHER")
        let mv2 = ops.move([p("m1.txt")], into: p("dest"), choose: { _ in .skip })
        check("T-SAFE-12", "name clash + Skip: nothing overwritten",
              read(p("m1.txt")) == "M1" && read(p("dest/m1.txt")) == "OTHER" && mv2.skipped.count == 1)

        // 13 Keep both
        let mv3 = ops.move([p("m1.txt")], into: p("dest"), choose: { _ in .keepBoth })
        check("T-SAFE-13", "name clash + Keep Both: both kept",
              read(p("dest/m1 2.txt")) == "M1" && read(p("dest/m1.txt")) == "OTHER" && mv3.failed.isEmpty)

        // 14 Replace sends the existing item to the Trash, never overwrites in place
        makeFile("m2.txt", "NEW")
        makeFile("dest/m2.txt", "OLD")
        let mv4 = ops.move([p("m2.txt")], into: p("dest"), choose: { _ in .replace })
        check("T-SAFE-14", "name clash + Replace: new item in place, old one in Trash",
              read(p("dest/m2.txt")) == "NEW" && mv4.failed.isEmpty && mv4.notes.contains(where: { $0.contains("Trash") }))

        // 15 Folder can't be moved into itself
        _ = files.makeDir(p("outer"))
        _ = files.makeDir(p("outer/inner"))
        let mv5 = ops.move([p("outer")], into: p("outer/inner"), choose: { _ in .cancel })
        check("T-SAFE-15", "folder can't be moved into its own subfolder", mv5.failed.count == 1 && Sys.exists(p("outer/inner")))

        // 16 Copy with verification (nested folder + symlink)
        _ = files.makeDir(p("tree"))
        _ = files.makeDir(p("tree/sub"))
        makeFile("tree/one.txt", "1")
        makeFile("tree/sub/two.txt", "22")
        _ = files.makeDir(p("copydest"))
        let cp = ops.copy([p("tree")], into: p("copydest"), choose: { _ in .cancel })
        check("T-SAFE-16", "copy folder, verified, originals untouched",
              cp.failed.isEmpty && read(p("copydest/tree/sub/two.txt")) == "22" && read(p("tree/sub/two.txt")) == "22",
              cp.summaryLines.joined(separator: " / "))
        let partials = files.list(p("copydest")).filter { $0.hasPrefix(".find-partial-") }
        check("T-SAFE-17", "no temporary copy names left behind", partials.isEmpty)

        // 18 Copy onto existing name + Skip: nothing overwritten
        makeFile("copydest/one.txt", "EXISTING")
        makeFile("one.txt", "SOURCE")
        let cp2 = ops.copy([p("one.txt")], into: p("copydest"), choose: { _ in .skip })
        check("T-SAFE-18", "copy name clash + Skip: nothing overwritten", read(p("copydest/one.txt")) == "EXISTING" && cp2.skipped.count == 1)

        // 19 Cross-volume move path (simulated): copy, verify, originals to Trash
        _ = files.makeDir(p("xvol"))
        makeFile("xm.txt", "CROSS")
        let xm = ops.move([p("xm.txt")], into: p("xvol"), choose: { _ in .cancel }, forceCrossVolume: true)
        let xmOK = xm.failed.isEmpty && read(p("xvol/xm.txt")) == "CROSS" && !Sys.exists(p("xm.txt"))
        check("T-SAFE-19", "move across volumes: copy verified, original moved to Trash", xmOK, xm.summaryLines.joined(separator: " / "))
        if let u = xm.undo {
            do {
                _ = try ops.undo(u)
                check("T-SAFE-20", "undo cross-volume move restores original, copy to Trash",
                      read(p("xm.txt")) == "CROSS" && !Sys.exists(p("xvol/xm.txt")))
            } catch {
                check("T-SAFE-20", "undo cross-volume move", false, "\(error)")
            }
        }

        // 66 PhotoLab: the FTP console never shows a password.
        check("T-SAFE-66", "FTP console: the password line is masked, traffic lines kept, other output dropped",
              FTPClient.trafficLine("> PASS s3cret\r") == "> PASS ****" && FTPClient.trafficLine("< 230 Logged in") == "< 230 Logged in"
                && FTPClient.trafficLine("######## 40.0%") == nil && FTPClient.trafficLine("> pass x") == "> PASS ****")

        // 60-65 PhotoLab S1/S2: volumes without a Trash (simulated here).
        ops.simulateNoTrash = true
        _ = files.makeDir(p("nt"))
        makeFile("nt/r.txt", "OLD")
        makeFile("r.txt", "NEW")
        let nt1 = ops.copy([p("r.txt")], into: p("nt"), choose: { _ in .replace })
        check("T-SAFE-60", "no Trash, Replace not confirmed: refused, nothing changed",
              nt1.failed.count == 1 && read(p("nt/r.txt")) == "OLD" && read(p("r.txt")) == "NEW", nt1.summaryLines.joined(separator: " / "))
        let nt2 = ops.copy([p("r.txt")], into: p("nt"), choose: { _ in .replace }, replaceWithoutTrash: true)
        check("T-SAFE-61", "no Trash, Replace confirmed: new file in place, old deleted only after, no Undo, no \"name 2\" left",
              nt2.failed.isEmpty && read(p("nt/r.txt")) == "NEW" && !Sys.exists(p("nt/r 2.txt")) && nt2.undo == nil,
              nt2.summaryLines.joined(separator: " / "))
        _ = files.makeDir(p("nt/fold"))
        makeFile("nt/fold/keep.txt", "K")
        _ = files.makeDir(p("fold"))
        let nt3 = ops.copy([p("fold")], into: p("nt"), choose: { _ in .replace }, replaceWithoutTrash: true)
        check("T-SAFE-62", "no Trash: a folder is never replaced permanently", nt3.failed.count == 1 && read(p("nt/fold/keep.txt")) == "K")
        makeFile("mv.txt", "MOVE")
        let nt4 = ops.move([p("mv.txt")], into: p("nt"), choose: { _ in .cancel }, forceCrossVolume: true, deleteOriginalsWithoutTrash: true)
        check("T-SAFE-63", "no Trash, move to another volume confirmed: copy verified, original deleted, no Undo",
              nt4.failed.isEmpty && read(p("nt/mv.txt")) == "MOVE" && !Sys.exists(p("mv.txt")) && nt4.undo == nil,
              nt4.summaryLines.joined(separator: " / "))
        _ = files.makeDir(p("mvtree"))
        makeFile("mvtree/a.txt", "A")
        makeFile("mvtree/b.txt", "BB")
        let nt5 = ops.move([p("mvtree")], into: p("nt"), choose: { _ in .cancel }, forceCrossVolume: true, deleteOriginalsWithoutTrash: true)
        check("T-SAFE-64", "no Trash, folder moved to another volume: all copied, original folder deleted",
              nt5.failed.isEmpty && read(p("nt/mvtree/b.txt")) == "BB" && !Sys.exists(p("mvtree")), nt5.summaryLines.joined(separator: " / "))
        ops.simulateNoTrash = false
        makeFile("tr.txt", "T")
        let nt6 = ops.move([p("tr.txt")], into: p("nt"), choose: { _ in .cancel }, forceCrossVolume: true, deleteOriginalsWithoutTrash: true)
        check("T-SAFE-65", "with a Trash the confirmation changes nothing: original to the Trash, Undo offered",
              nt6.failed.isEmpty && !Sys.exists(p("tr.txt")) && nt6.undo != nil, nt6.summaryLines.joined(separator: " / "))
        if let u = nt6.undo { _ = try? ops.undo(u) }

        // 21 Undo rename
        do {
            makeFile("u.txt", "U")
            let (_, rec) = try ops.rename(p("u.txt"), to: "u2.txt")
            let redo = try ops.undo(rec)
            check("T-SAFE-21", "undo rename restores the old name", read(p("u.txt")) == "U" && !Sys.exists(p("u2.txt")))
            if let r = redo {
                _ = try ops.undo(r)
                check("T-SAFE-22", "redo rename", read(p("u2.txt")) == "U")
            } else {
                check("T-SAFE-22", "redo rename", false, "no redo record")
            }
        } catch {
            check("T-SAFE-21", "undo rename", false, "\(error)")
        }

        // 23-24 Undo new folder: only when still empty
        do {
            let (f, rec) = try ops.createFolder(in: root, name: "undo me")
            makeFile("undo me/keep.txt", "KEEP")
            do {
                _ = try ops.undo(rec)
                check("T-SAFE-23", "undo of a non-empty new folder is refused", false, "folder was removed")
            } catch {
                check("T-SAFE-23", "undo of a non-empty new folder is refused, contents kept", read(Paths.join(f, "keep.txt")) == "KEEP")
            }
            let (f2, rec2) = try ops.createFolder(in: root, name: "empty one")
            _ = try ops.undo(rec2)
            check("T-SAFE-24", "undo of an empty new folder sends it to the Trash", !Sys.exists(f2))
        } catch {
            check("T-SAFE-23", "undo new folder", false, "\(error)")
        }

        // 27-30 Compress and alias never overwrite and leave originals alone
        makeFile("z.txt", "ZIPME")
        makeFile("z.txt.zip", "EXISTING ZIP")
        do {
            let (zp, zrec) = try ops.compress([p("z.txt")])
            check("T-SAFE-27", "compress: new archive made, original and existing .zip untouched",
                  Paths.lastComponent(zp) == "z.txt 2.zip" && read(p("z.txt")) == "ZIPME" && read(p("z.txt.zip")) == "EXISTING ZIP",
                  "made \(Paths.lastComponent(zp))")
            _ = try ops.undo(zrec)
            check("T-SAFE-28", "undo compress sends the archive to the Trash", !Sys.exists(zp) && read(p("z.txt")) == "ZIPME")
        } catch {
            check("T-SAFE-27", "compress", false, "\(error)")
        }
        do {
            let (ap, _) = try ops.makeAlias(p("z.txt"))
            check("T-SAFE-29", "make alias: alias made next to the item, original untouched",
                  Paths.lastComponent(ap) == "z.txt alias" && Sys.exists(ap) && read(p("z.txt")) == "ZIPME")
            let (ap2, _) = try ops.makeAlias(p("z.txt"))
            check("T-SAFE-30", "second alias gets a new name, first kept", Paths.lastComponent(ap2) == "z.txt alias 2" && Sys.exists(ap))
        } catch {
            check("T-SAFE-29", "make alias", false, "\(error)")
        }

        // 31-34 Colour labels: tags change, contents untouched, other tags kept, undo restores
        makeFile("label.txt", "LABEL")
        do {
            _ = try ops.setTagNames(p("label.txt"), ["Project X"])
        } catch {
            check("T-SAFE-31", "set up a custom tag", false, "\(error)")
        }
        let lr = ops.toggleColorLabel([p("label.txt")], colorIndex: 0)
        let afterAdd = ops.tagNames(p("label.txt"))
        check("T-SAFE-31", "add Red label: other tags kept, contents untouched",
              lr.failed.isEmpty && afterAdd.contains("Red") && afterAdd.contains("Project X") && read(p("label.txt")) == "LABEL",
              "tags now \(afterAdd)")
        let lr2 = ops.toggleColorLabel([p("label.txt")], colorIndex: 0)
        let afterRemove = ops.tagNames(p("label.txt"))
        check("T-SAFE-32", "same colour again removes it, other tags kept", lr2.failed.isEmpty && !afterRemove.contains("Red") && afterRemove.contains("Project X"),
              "tags now \(afterRemove)")
        if let u = lr2.undo {
            do {
                _ = try ops.undo(u)
                check("T-SAFE-33", "undo label change restores the previous tags", ops.tagNames(p("label.txt")).contains("Red"))
            } catch {
                check("T-SAFE-33", "undo label change", false, "\(error)")
            }
        }
        makeFile("label2.txt", "L2")
        _ = ops.toggleColorLabel([p("label2.txt")], colorIndex: 4)
        let mixed = ops.toggleColorLabel([p("label.txt"), p("label2.txt")], colorIndex: 4)
        check("T-SAFE-34", "mixed selection: colour is added to items that lack it (Finder behaviour)",
              mixed.failed.isEmpty && ops.tagNames(p("label.txt")).contains("Blue") && ops.tagNames(p("label2.txt")).contains("Blue"))

        // 35-39 Folder watch events are checked on disk before Find leaves a folder
        _ = files.makeDir(p("watched"))
        let wid = FolderIdentity.of(p("watched"))
        check("T-SAFE-35", "watched folder still there: stay and refresh",
              wid != nil && FolderWatchCheck.verify(p("watched"), watched: wid, pause: 0) == .stillThere)
        _ = files.makeDir(p("watched/new folder"))
        check("T-SAFE-36", "new item inside the folder is not mistaken for the folder going away",
              FolderWatchCheck.verify(p("watched"), watched: wid, pause: 0) == .stillThere)
        _ = files.moveOwned(p("watched"), p("watched-renamed"))
        let goneVerdict = FolderWatchCheck.verify(p("watched"), watched: wid, pause: 0.2)
        check("T-SAFE-37", "folder really renamed away: confirmed gone", goneVerdict == .gone, goneVerdict.name)
        _ = files.makeDir(p("watched"))
        let repl = FolderWatchCheck.verify(p("watched"), watched: wid, pause: 0)
        check("T-SAFE-38", "different folder now has the name: stay (replaced)", repl == .replaced, repl.name)
        makeFile("watchfile", "x")
        let notDir = FolderWatchCheck.look(p("watchfile"), watched: nil)
        let blocked = FolderWatchCheck.look(p("watchfile/below"), watched: nil)
        check("T-SAFE-39", "a file at the path counts as gone; ENOTDIR counts as missing",
              notDir.verdict == .gone && notDir.isMissing && blocked.isMissing, "\(notDir.verdict.name) \(blocked.verdict.name)")

        // 40-43 Saving a new file (contact sheets): never overwrites, verified, undo goes to the Trash
        _ = files.makeDir(p("save"))
        makeFile("save/Sheet.pdf", "EXISTING")
        let payload = Data((0..<5000).map { UInt8($0 % 251) })
        do {
            let (saved, rec) = try ops.writeNewFile(payload, in: p("save"), name: "Sheet.pdf")
            let existing = (try? String(contentsOfFile: p("save/Sheet.pdf"))) ?? ""
            check("T-SAFE-40", "new file saved under a free name; the existing file is untouched",
                  Paths.lastComponent(saved) == "Sheet 2.pdf" && existing == "EXISTING", saved)
            check("T-SAFE-41", "saved file is byte-for-byte what was written", FileManager.default.contents(atPath: saved) == payload)
            let temps = files.list(p("save")).filter { $0.hasPrefix(".find-partial") }
            check("T-SAFE-42", "no temporary file left behind", temps.isEmpty, "\(temps)")
            _ = try ops.undo(rec)
            check("T-SAFE-43", "undo moves the saved file to the Trash", !Sys.exists(saved) && Sys.exists(p("save/Sheet.pdf")))
        } catch {
            check("T-SAFE-40", "save a new file", false, "\(error)")
        }

        // 44-49 Batch rename: swaps, case changes, all-or-nothing, one undo
        _ = files.makeDir(p("batch"))
        makeFile("batch/A.jpg", "AAA")
        makeFile("batch/B.jpg", "BBB")
        makeFile("batch/c.jpg", "CCC")
        makeFile("batch/keep.jpg", "KEEP")
        do {
            let (pairs, rec) = try ops.renameBatch([(p("batch/A.jpg"), "B.jpg"), (p("batch/B.jpg"), "A.jpg"), (p("batch/c.jpg"), "C.jpg")])
            let a = (try? String(contentsOfFile: p("batch/A.jpg"))) ?? ""
            let b = (try? String(contentsOfFile: p("batch/B.jpg"))) ?? ""
            let names = files.list(p("batch")).filter { !$0.hasPrefix(".") }.sorted()
            check("T-SAFE-44", "batch rename swaps two names safely (A <-> B)", pairs.count == 3 && a == "BBB" && b == "AAA", "\(a) \(b)")
            check("T-SAFE-45", "batch rename does a case-only change and leaves no temporary files",
                  names == ["A.jpg", "B.jpg", "C.jpg", "keep.jpg"] && files.list(p("batch")).filter { $0.hasPrefix(".find-rename") }.isEmpty, "\(names)")
            _ = try ops.undo(rec)
            let a2 = (try? String(contentsOfFile: p("batch/A.jpg"))) ?? ""
            let names2 = files.list(p("batch")).filter { !$0.hasPrefix(".") }.sorted()
            check("T-SAFE-46", "one undo puts the whole batch back", a2 == "AAA" && names2 == ["A.jpg", "B.jpg", "c.jpg", "keep.jpg"], "\(names2)")
        } catch {
            check("T-SAFE-44", "batch rename", false, "\(error)")
        }
        do {
            _ = try ops.renameBatch([(p("batch/A.jpg"), "new.jpg"), (p("batch/B.jpg"), "keep.jpg")])
            check("T-SAFE-47", "batch rename onto an existing file is refused", false, "it ran")
        } catch {
            let untouched = Sys.exists(p("batch/A.jpg")) && Sys.exists(p("batch/B.jpg")) && !Sys.exists(p("batch/new.jpg"))
                && ((try? String(contentsOfFile: p("batch/keep.jpg"))) ?? "") == "KEEP"
            check("T-SAFE-47", "batch rename onto an existing file is refused before anything changes", untouched)
        }
        do {
            _ = try ops.renameBatch([(p("batch/A.jpg"), "x.jpg"), (p("batch/B.jpg"), "x.jpg")])
            check("T-SAFE-48", "two items to the same name refused", false, "it ran")
        } catch {
            check("T-SAFE-48", "two items to the same name refused, nothing changed",
                  Sys.exists(p("batch/A.jpg")) && Sys.exists(p("batch/B.jpg")) && !Sys.exists(p("batch/x.jpg")))
        }
        do {
            _ = try ops.renameBatch([(p("batch/A.jpg"), "y.jpg"), (p("batch/gone.jpg"), "z.jpg")])
            check("T-SAFE-49", "batch with a missing item refused", false, "it ran")
        } catch {
            check("T-SAFE-49", "batch with a missing item refused before anything changes", Sys.exists(p("batch/A.jpg")) && !Sys.exists(p("batch/y.jpg")))
        }

        // 50-55 Phase 5: recovery after an interrupted operation, and clean-up of Find's own stores.
        // A separate set of "Find folders" inside the scratch folder, with a stand-in user folder beside it.
        do {
            let mroot = p("maint")
            let mf = AppFiles(supportDir: Paths.join(mroot, "support"), cachesDir: Paths.join(mroot, "caches"), logsDir: Paths.join(mroot, "logs"))
            let user = p("maint-user")
            _ = files.makeDir(user)
            makeFile("maint-user/DSC_1.NEF", "raw")
            makeFile("maint-user/DSC_1.xmp", "sidecar")
            let old = Date(timeIntervalSinceNow: -40 * 86400)
            _ = mf.makeDir(mf.tempDir)
            mf.writeText("old", to: Paths.join(mf.tempDir, "old.tmp"))
            _ = mf.setDates(Paths.join(mf.tempDir, "old.tmp"), modified: old)
            _ = mf.makeSymlink(Paths.join(mf.tempDir, "link-to-user"), to: user)
            _ = mf.setDates(Paths.join(mf.tempDir, "link-to-user"), modified: old)
            let previews = PreviewCache(files: mf)
            let idx = IndexStore(files: mf, folder: Paths.join(mf.supportDir, "Indexes"))
            _ = idx.addRoot(user)
            let orphan = Paths.join(idx.folder, IndexStore.fileName(for: "/Volumes/NoLongerIndexed"))
            mf.writeText("orphan", to: orphan)
            _ = mf.setDates(orphan, modified: old)
            mf.writeText("old log", to: Paths.join(mf.logsDir, "find-old.log"))
            _ = mf.setDates(Paths.join(mf.logsDir, "find-old.log"), modified: old)
            mf.writeText("current log", to: Paths.join(mf.logsDir, "find-now.log"))
            _ = mf.setDates(Paths.join(mf.logsDir, "find-now.log"), modified: old)
            let J = OperationJournal(files: mf)
            let maint = Maintenance(files: mf, previews: previews, indexes: idx, journal: J)
            maint.currentLogPath = Paths.join(mf.logsDir, "find-now.log")
            Activity.shared.begin(.fileOperation)
            let waited = maint.cleanUp(MaintenancePolicy(), trigger: "self-check")
            Activity.shared.end(.fileOperation)
            check("T-SAFE-50", "clean-up waits while a file operation is running", !waited.ran && Sys.exists(Paths.join(mf.tempDir, "old.tmp")))
            let r = maint.cleanUp(MaintenancePolicy(), trigger: "self-check")
            check("T-SAFE-51", "clean-up removes old temporary files and orphan indexes",
                  r.ran && !Sys.exists(Paths.join(mf.tempDir, "old.tmp")) && !Sys.exists(orphan), r.lines.joined(separator: " | "))
            check("T-SAFE-56", "clean-up removes old logs but never the log being written (checked in the optimised app)",
                  !Sys.exists(Paths.join(mf.logsDir, "find-old.log")) && Sys.exists(Paths.join(mf.logsDir, "find-now.log")), r.lines.joined(separator: " | "))
            let userOK = Sys.exists(Paths.join(user, "DSC_1.NEF")) && Sys.exists(Paths.join(user, "DSC_1.xmp"))
            check("T-SAFE-52", "clean-up never touches files outside PhotoLab's folders (a link into them is removed, not its target)", userOK)
            _ = maint.clearDisposable()
            check("T-SAFE-53", "Clear All Disposable Caches keeps the indexed-folder list and user files",
                  Sys.exists(Paths.join(idx.folder, "config.json")) && Sys.exists(Paths.join(user, "DSC_1.NEF")))
            // Interrupted batch rename + interrupted copy, as left by a crash.
            makeFile("maint-user/.find-rename-selfcheck-0", "renamed item")
            makeFile("maint-user/.find-partial-selfcheck-big.tif", "half a copy")
            let saved = ops.journal
            ops.journal = J
            _ = J.begin(["RENAME \(Paths.join(user, ".find-rename-selfcheck-0"))\t\(Paths.join(user, "IMG_1.jpg"))\t\(Paths.join(user, "IMG_1 new.jpg"))",
                         "PARTIAL \(Paths.join(user, ".find-partial-selfcheck-big.tif"))",
                         "PARTIAL \(Paths.join(user, "DSC_1.NEF"))"])
            let rec = ops.recoverInterrupted(J)
            ops.journal = saved
            check("T-SAFE-54", "after a crash, an item under a temporary rename name gets its name back",
                  read(Paths.join(user, "IMG_1.jpg")) == "renamed item", rec.joined(separator: " | "))
            check("T-SAFE-55", "after a crash, an unfinished copy goes to the Trash; a user file named in a note is never touched",
                  !Sys.exists(Paths.join(user, ".find-partial-selfcheck-big.tif")) && read(Paths.join(user, "DSC_1.NEF")) == "raw" && J.pendingCount == 0,
                  rec.joined(separator: " | "))
            // Review #3 (alpha.123): an in-place change interrupted by a crash is put back only over that change -
            // never over a file saved since by someone else; notes from before alpha.123 still work.
            makeFile("maint-user/patch-ours.bin", "AAAAyyyyBBBB")        // our change ("xxxx" -> "yyyy") landed
            makeFile("maint-user/patch-half.bin", "AAAAxyyxBBBB")        // stopped halfway through the write
            makeFile("maint-user/patch-theirs.bin", "AAAAzzzzBBBB")      // another Mac saved it since
            makeFile("maint-user/patch-old.bin", "AAAAyyyyBBBB")         // a note in the older form
            func note(_ name: String, after: Bool) -> String {
                return "PATCH " + Paths.join(user, name) + "\t12\t4:78787878" + (after ? "\t12\t4:79797979" : "")
            }
            ops.journal = J
            _ = J.begin([note("patch-ours.bin", after: true), note("patch-half.bin", after: true),
                         note("patch-theirs.bin", after: true), note("patch-old.bin", after: false)])
            let rec3 = ops.recoverInterrupted(J)
            ops.journal = saved
            check("T-SAFE-107", "after a crash, an in-place change is put back over itself (whole or half written), never over another Mac's later save",
                  read(Paths.join(user, "patch-ours.bin")) == "AAAAxxxxBBBB" && read(Paths.join(user, "patch-half.bin")) == "AAAAxxxxBBBB"
                    && read(Paths.join(user, "patch-theirs.bin")) == "AAAAzzzzBBBB" && read(Paths.join(user, "patch-old.bin")) == "AAAAxxxxBBBB"
                    && J.pendingCount == 0, rec3.joined(separator: " | "))
            // Review #6, #8 (alpha.123): paths others hand PhotoLab - "." and ".." refused; PhotoLab's own folders
            // (the folder itself, inside it, a folder not made yet inside it, a folder holding it) refused.
            let plainOK = Paths.isPlain("/Volumes/Share/Job/a.jpg") && Paths.isPlain("/Volumes/Share/Job/") && !Paths.isPlain("/Volumes/Share/.")
                && !Paths.isPlain("/Volumes/Share/Job/..") && !Paths.isPlain("/Volumes//Share") && !Paths.isPlain("Volumes/Share")
            let refusalOK = FileOperations.deleteRefusal("/Volumes/Share/.") != nil && FileOperations.deleteRefusal("/Volumes/Share/Job/..") != nil
                && FileOperations.deleteRefusal("/Volumes/Share/Job/a.jpg") == nil
            let ownOK = mf.touchesOwn(mf.supportDir) && mf.touchesOwn(Paths.join(mf.supportDir, "Journals"))
                && mf.touchesOwn(Paths.join(mf.supportDir, "NotYet/Sub/file.txt")) && mf.touchesOwn(mroot)
                && !mf.touchesOwn(Paths.join(user, "DSC_1.NEF")) && !mf.touchesOwn(Paths.join(user, "NotYet/file.txt"))
            check("T-SAFE-108", "paths handed to PhotoLab to change: \".\" and \"..\" refused; PhotoLab's own folders refused (inside, not made yet, or holding them)",
                  plainOK && refusalOK && ownOK, "plain \(plainOK) refusal \(refusalOK) own \(ownOK)")
        }

        // 109 Review #21 (alpha.123): the ingested-before list drops its OLDEST entries when it is full.
        do {
            let jf = AppFiles(supportDir: p("ij-support"), cachesDir: p("ij-caches"), logsDir: p("ij-logs"))
            let keep = IngestJournal.limit
            IngestJournal.limit = 3
            defer { IngestJournal.limit = keep }
            let ij = IngestJournal(files: jf)
            func f(_ n: Int) -> IngestFile { return IngestFile(path: "/Volumes/CARD/DCIM/F_\(n).JPG", rel: "DCIM/F_\(n).JPG", size: Int64(n), mtime: 0) }
            for n in 1...5 { ij.mark("CARD", [f(n)]) }
            let again = IngestJournal(files: jf)
            let ok = !ij.isDone("CARD", f(1)) && !ij.isDone("CARD", f(2)) && (3...5).allSatisfy { ij.isDone("CARD", f($0)) }
                && (3...5).allSatisfy { again.isDone("CARD", f($0)) } && !again.isDone("CARD", f(2))
            check("T-SAFE-109", "the ingested-before list keeps the newest shots when it is full (the oldest are dropped)", ok)
        }

        // 111 Review #22 (alpha.125): XMP padding goes inside the packet, before <?xpacket end?>, also when the
        // packet is followed by a line break and NULs.
        do {
            let pk = "<?xpacket begin='\u{FEFF}' id='W5M0MpCehiHzreSzNTczkc9d'?>\n<x:xmpmeta xmlns:x='adobe:ns:meta/'>"
                + "<rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><rdf:Description rdf:about=''"
                + " xmlns:xmp='http://ns.adobe.com/xap/1.0/' xmp:Rating='1'/></rdf:RDF></x:xmpmeta>\n<?xpacket end='w'?>\n\0\0"
            let out = XMPEditor.edit(pk, [(XMPEditor.colorClass, ["3"])]).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let sized = XMPEditor.edit(pk, [(XMPEditor.colorClass, ["3"])], sizeTo: 4096).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            check("T-SAFE-111", "XMP: the padding stays inside the packet (it ends with <?xpacket end?>), also after trailing line breaks and NULs",
                  out.hasSuffix("<?xpacket end='w'?>") && sized.hasSuffix("<?xpacket end='w'?>") && sized.utf8.count == 4096,
                  "\(out.suffix(30).debugDescription) / \(sized.utf8.count)")
        }

        // 57-58 alpha.55: a plugin's shared settings (File Router) - only the named files in their folder,
        // replaced whole (temporary name, read back, then renamed), nothing else written.
        do {
            let sf = AppFiles(supportDir: p("shared-support"), cachesDir: p("shared-caches"), logsDir: p("shared-logs"))
            let tool = p("shared-tool")
            sf.sharedTools = [tool: ["settings.json", "history.jsonl"]]
            let a = sf.writeSharedToolText("{\"v\": 1}", to: Paths.join(tool, "settings.json"))
            let b = sf.writeSharedToolText("{\"v\": 2}", to: Paths.join(tool, "settings.json"))
            let left = ((try? FileManager.default.contentsOfDirectory(atPath: tool)) ?? []).sorted()
            check("T-SAFE-57", "a tool's shared settings file is replaced whole, with no temporary file left",
                  a && b && read(Paths.join(tool, "settings.json")) == "{\"v\": 2}" && left == ["settings.json"], left.joined(separator: ","))
            makeFile("shared-user.txt", "user")
            let refused = !sf.writeSharedToolText("x", to: Paths.join(tool, "other.json")) && !sf.writeSharedToolText("x", to: p("shared-user.txt"))
                && !sf.appendSharedToolText("x", to: p("shared-user.txt"))
            check("T-SAFE-58", "nothing but the named files in their folder can be written for a plugin",
                  refused && read(p("shared-user.txt")) == "user" && !Sys.exists(Paths.join(tool, "other.json")))
        }

        // 59 alpha.60: a PSD's metadata may change, nothing else (PSDImageCheck).
        do {
            let a = PSDImageCheck.sample(xmp: "<x>one</x>", pixel: 0x40)
            let sameMeta = PSDImageCheck.samePicture(a, PSDImageCheck.sample(xmp: "<x>two, longer now</x>", iptc: true, pixel: 0x40,
                                                                             exif: [0x4d, 0x4d, 0, 0x2a, 0, 0, 0, 8, 0, 0]))
            let pixel = PSDImageCheck.samePicture(a, PSDImageCheck.sample(xmp: "<x>one</x>", pixel: 0x41))
            let icc = PSDImageCheck.samePicture(a, PSDImageCheck.sample(xmp: "<x>one</x>", pixel: 0x40, icc: 0x02))
            var cut = a; cut.removeLast(40)
            let broken = PSDImageCheck.samePicture(a, cut)
            var psb = a; psb[5] = 2
            let why = PSDImageCheck.difference(a, PSDImageCheck.sample(xmp: "<x>one</x>", pixel: 0x40, icc: 0x02)) ?? "?"
            // Review #9 (alpha.124): the same answers when the files are read in pieces (as on a share).
            func f(_ name: String, _ d: Data) -> String { files.writeData(d, to: p(name)); return p(name) }
            let fa = f("psd-a.psd", a)
            let piecesOK = PSDImageCheck.differenceInPieces(fa, f("psd-meta.psd", PSDImageCheck.sample(xmp: "<x>two, longer now</x>", iptc: true, pixel: 0x40,
                                                                                                    exif: [0x4d, 0x4d, 0, 0x2a, 0, 0, 0, 8, 0, 0]))) == ""
                && PSDImageCheck.differenceInPieces(fa, f("psd-pixel.psd", PSDImageCheck.sample(xmp: "<x>one</x>", pixel: 0x41))) == "the layers and picture data"
                && PSDImageCheck.differenceInPieces(fa, f("psd-icc.psd", PSDImageCheck.sample(xmp: "<x>one</x>", pixel: 0x40, icc: 0x02))) == "image resource 1039 (colour profile)"
                && PSDImageCheck.differenceInPieces(fa, f("psd-cut.psd", cut)) != ""
            check("T-SAFE-110", "PSD check read in pieces (shares): the same answers as the mapped check", piecesOK)
            check("T-SAFE-59", "PSD: a metadata-only change passes (XMP, IPTC, EXIF re-laid out); a changed pixel, a changed colour profile or a cut file fails; a PSB is not read",
                  sameMeta == true && pixel == false && icc == false && broken != true && PSDImageCheck.layout(psb) == nil
                    && !NativePictureCheck.handles("/Volumes/Share/Job/a.psb") && NativePictureCheck.handles("/Volumes/Share/Job/a.PSD")
                    && why == "image resource 1039 (colour profile)",
                  "meta \(String(describing: sameMeta)) pixel \(String(describing: pixel)) icc \(String(describing: icc)) cut \(String(describing: broken))")
        }

        // 112 alpha.132: a PDF's metadata write may only APPEND an update; the original part must stay byte for byte.
        do {
            let orig = Data("%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\ntrailer << /Root 1 0 R >>\n%%EOF\n".utf8)
            var updated = orig; updated.append(Data("2 0 obj << /Type /Metadata >> stream\n<x:xmpmeta/>\nendstream endobj\nstartxref 9\n%%EOF\n".utf8))
            var changed = updated; changed[12] = 0x39
            var noEnd = orig; noEnd.append(Data("2 0 obj << >> endobj\n".utf8))
            func f(_ name: String, _ d: Data) -> String { files.writeData(d, to: p(name)); return p(name) }
            let fo = f("pdf-a.pdf", orig)
            let filesOK = PDFUpdateCheck.difference(fo, f("pdf-upd.pdf", updated)) == ""
                && (PDFUpdateCheck.difference(fo, f("pdf-chg.pdf", changed)) ?? "").hasPrefix("the original part changed at byte 12")
                && PDFUpdateCheck.difference(fo, f("pdf-cut.pdf", orig.prefix(20))) == "the new file is shorter than the original"
                && PDFUpdateCheck.difference(fo, f("pdf-noend.pdf", noEnd)) == "the appended update has no end marker"
                && PDFUpdateCheck.difference(f("not-pdf.pdf", Data("hello world".utf8)), fo) == nil
            check("T-SAFE-112", "PDF metadata: only an appended update passes; a changed byte in the original part, a cut file, an update without its end marker or a non-PDF fails",
                  filesOK && PDFUpdateCheck.difference(orig, updated) == "" && PDFUpdateCheck.difference(orig, changed) == "the original part changed"
                    && NativePictureCheck.handles("/Volumes/Share/Job/a.PDF")
                    && MetaPlan.targets(["/Volumes/Share/Job/a.pdf"]).first.map({ t -> Bool in if case .embedded(let iptc) = t.kind { return !iptc }; return false }) == true)
        }

        // 113 alpha.142 (Undo History): a change can't be undone on its own while a later change still in effect touched
        // the same items (same path, or one inside the other); unrelated later changes don't stop it.
        do {
            let r1 = UndoRecord.renamed(from: "/Volumes/Share/Job/a.jpg", to: "/Volumes/Share/Job/b.jpg")
            let r2 = UndoRecord.moved([(from: "/Volumes/Share/Job/b.jpg", to: "/Volumes/Share/Done/b.jpg")])
            let r3 = UndoRecord.createdFolder(path: "/Volumes/Share/Other")
            let r4 = UndoRecord.trashed([(original: "/Volumes/Share/Job", trashed: "/Users/x/.Trash/Job")])
            let list: [(paths: [String], inEffect: Bool)] = [r1, r2, r3, r4].map { (paths: UndoTouch.paths($0), inEffect: true) }
            var undone = list
            undone[1].inEffect = false
            let inside = UndoTouch.overlaps(["/Volumes/Share/Job"], ["/Volumes/Share/Job/x/y.jpg"])
            let apart = !UndoTouch.overlaps(["/Volumes/Share/Job"], ["/Volumes/Share/Jobs/y.jpg"])
            check("T-SAFE-113", "Undo History: a change is not undone on its own while a later change touched the same items; unrelated ones don't stop it",
                  UndoTouch.blocker(0, list) == 1 && UndoTouch.blocker(1, list) == 3 && UndoTouch.blocker(2, list) == nil
                    && UndoTouch.blocker(3, list) == nil && UndoTouch.blocker(0, undone) == 3 && inside && apart,
                  "\(UndoTouch.blocker(0, list) as Any) \(UndoTouch.blocker(1, list) as Any) \(UndoTouch.blocker(0, undone) as Any)")
        }

        // T-SAFE-114 (alpha.168): the tutorial's fence - while on, changes only inside its folder; off, as before
        do {
            let fenceDir = p("fence"), practice = p("fence/practice"), outside = p("fence/outside")
            _ = files.makeDir(practice)
            _ = files.makeDir(outside)
            let saved = FileFence.shared.current()
            FileFence.shared.set([practice], own: nil)
            let inside = (try? ops.createFolder(in: practice, name: "made inside")) != nil
            var refusedFolder = false, refusedFile = false, refusedRename = false
            do { _ = try ops.createFolder(in: outside, name: "made outside") } catch FileOpError.refused { refusedFolder = true } catch {}
            do { _ = try ops.writeNewFile(Data("x".utf8), in: outside, name: "new.txt") } catch FileOpError.refused { refusedFile = true } catch {}
            makeFile("fence/outside/a.txt", "a")
            do { _ = try ops.rename(Paths.join(outside, "a.txt"), to: "b.txt") } catch { refusedRename = true }
            let stillA = Sys.exists(Paths.join(outside, "a.txt")) && !Sys.exists(Paths.join(outside, "b.txt"))
            FileFence.shared.set([], own: nil)
            let offWorks = (try? ops.createFolder(in: outside, name: "made after")) != nil
            FileFence.shared.restore(saved)
            check("T-SAFE-114", "tutorial fence: while on, nothing is made or renamed outside its folder (inside works); off, everything as before",
                  inside && refusedFolder && refusedFile && refusedRename && stillA && offWorks && !Sys.exists(Paths.join(outside, "made outside")),
                  "\(inside) \(refusedFolder) \(refusedFile) \(refusedRename) \(stillA) \(offWorks)")
            _ = fenceDir
        }

        // 25-26 Cleanup guard refuses paths outside Find's folders
        let outside = Paths.join(Paths.parent(files.cachesDir), "find-guard-test-should-not-exist")
        check("T-SAFE-25", "cleanup refuses a path outside PhotoLab's folders", files.removeOwned(outside) == false && files.isOwned(outside) == false)
        check("T-SAFE-26", "cleanup refuses the user's home folder", files.isOwned(NSHomeDirectory()) == false)

        return finish()
    }

    private func finish() -> String {
        // Bring back anything this check sent to the Trash, so it is removed with the scratch folder.
        if !root.isEmpty && Sys.exists(root) {
            for t in ops.trashHistory where !trashBefore.contains(t) && Sys.exists(t) {
                if !ops.reclaimFromTrash(t, into: root) { trashLeftovers.append(t) }
            }
        }
        // Remove the scratch folder (inside Find's caches folder only).
        if !root.isEmpty && Sys.exists(root) {
            let removed = files.removeOwned(root)
            check("T-SAFE-90", "scratch folder removed", removed && !Sys.exists(root))
        }
        if !trashLeftovers.isEmpty {
            report.add("NOTE test items left in the Trash: \(trashLeftovers.joined(separator: ", "))")
        }
        report.addSummary("RESULT \(failed == 0 ? "ALL PASSED" : "FAILURES PRESENT")")
        report.addSummary("PASSED \(passed) FAILED \(failed) SKIPPED \(skipped)")
        for f in failures { report.addSummary(f) }
        return report.render()
    }
}
