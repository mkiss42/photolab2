// PhotoSelfTest.swift
// Checks the inspector's metadata reading on this Mac with a test JPEG whose camera values are known,
// and proves reading never changes a file. Works only inside its own scratch folder in
// ~/Library/Caches/PhotoLab (written through AppFiles), which it removes afterwards.
// Exit code for build.sh: 0 all passed, 2 a "file unchanged" check failed (stops the build),
// 1 other failures (reported as a warning; the app is still packaged).

import Foundation
import ImageIO

final class PhotoSelfTest {
    let files: AppFiles
    private let report = Report(title: "PhotoLab Photo Metadata Self-Test")
    private(set) var passed = 0
    private(set) var failed = 0
    private(set) var skipped = 0
    private(set) var safetyFailed = 0
    private var failures: [String] = []
    private var root = ""

    init(files: AppFiles) { self.files = files }

    private func check(_ code: String, _ what: String, _ ok: Bool, _ detail: String = "", safety: Bool = false) {
        if ok {
            passed += 1
            report.add("PASS \(code) \(what)")
        } else {
            failed += 1
            if safety { safetyFailed += 1 }
            let line = "FAIL \(code) \(what)" + (detail.isEmpty ? "" : " -- \(detail)")
            failures.append(line)
            report.add(line)
        }
    }

    private func skip(_ code: String, _ what: String) {
        skipped += 1
        report.add("SKIP \(code) \(what)")
    }

    private func p(_ rel: String) -> String { return Paths.join(root, rel) }

    var exitCode: Int32 { return safetyFailed > 0 ? 2 : (failed > 0 ? 1 : 0) }

    func run(appVersion: String, systemInfo: String) -> String {
        report.addSummary("App \(appVersion)")
        report.addSummary("System \(systemInfo)")
        root = Paths.join(files.cachesDir, "phototest-\(Ascii.fileStamp())")
        guard files.makeDir(root) else {
            check("T-PHOTO-0", "make scratch folder", false, root)
            return finish()
        }
        report.add("Scratch folder \(root)")

        // 1 Make a 60 x 40 JPEG with known camera values (in memory, then saved through AppFiles).
        guard let jpeg = makeTestJPEG() else {
            check("T-PHOTO-1", "make test JPEG with ImageIO", false, "ImageIO could not create it")
            return finish()
        }
        let jpg = p("test.jpg")
        check("T-PHOTO-1", "test JPEG written", files.writeData(jpeg, to: jpg) && Sys.exists(jpg))
        let before = fingerprint(jpg)

        // alpha.77 (P3): thumbnail lanes and the background pass's order. Pictures and PDFs on the fast
        // lane, Quick Look types on the slow one, big Photoshop files never to Quick Look; the pass goes from
        // the screen onwards, then backwards; failures remembered; the fast lane never calls Quick Look.
        let txt = p("note.txt")
        _ = files.writeData(Data("not a picture".utf8), to: txt)
        let fails = ThumbFailures(limit: 2)
        fails.add("a"); fails.add("b"); fails.add("c")
        let lanesOK = ThumbTrack.lane("A_1.NEF") == .fast && ThumbTrack.lane("a.jpg") == .fast && ThumbTrack.lane("a.PDF") == .fast
            && ThumbTrack.lane("clip.mov") == .slow && ThumbTrack.lane("layout.indd") == .slow && ThumbTrack.lane("a.txt") == .none
            && !ThumbTrack.hasThumbnail("notes.rtf") && ThumbTrack.hasThumbnail("logo.eps")
            && !ThumbTrack.quickLookAfterOwn(name: "big.psd", size: 1000) && ThumbTrack.quickLookAfterOwn(name: "a.tif", size: 1000)
            && ThumbTrack.quickLookAfterOwn(name: "a.jpg", size: 1000)
        let orderOK = ThumbTrack.order(count: 10, start: 4) == [4, 5, 6, 7, 8, 9, 3, 2, 1, 0]
            && ThumbTrack.order(count: 0, start: 0).isEmpty && ThumbTrack.order(count: 3, start: 99) == [2, 1, 0]
            && ThumbTrack.batches(Array(0..<7), size: 3).map { $0.count } == [3, 3, 1]
        // alpha.79: details held by another Mac count only for the same sidecar state.
        check("T-PHOTO-94", "lab details: used only when both have no sidecar or the same sidecar date (2 ms)",
              LabFactsStamp.sidecarMatches(-1, -1) && LabFactsStamp.sidecarMatches(100.0, 100.001)
                && !LabFactsStamp.sidecarMatches(-1, 100) && !LabFactsStamp.sidecarMatches(100, -1)
                && !LabFactsStamp.sidecarMatches(100.0, 100.5))
        // alpha.80 (P13): the combo window's favourites, greyed-out check and tree rules.
        let favs = ComboPlaces.added(["/Volumes/Share/Job"], ["/Volumes/Share/Job/", "/Users/me/Pictures", "/Volumes/Share/Job"])
        let mounts = ["/", "/Volumes/Share"]
        check("T-PHOTO-95", "combo favourites: added once each (trailing / ignored), removed; greyed when the drive is not mounted; packages left out of the tree; 15/70/15",
              favs == ["/Volumes/Share/Job", "/Users/me/Pictures"] && ComboPlaces.removed(favs, "/Users/me/Pictures/") == ["/Volumes/Share/Job"]
                && ComboPlaces.onMountedVolume("/Volumes/Share/Job/Day 1", mounts: mounts)
                && !ComboPlaces.onMountedVolume("/Volumes/Other/Job", mounts: mounts)
                && !ComboPlaces.onMountedVolume("/Volumes/Shared/Job", mounts: mounts)
                && ComboPlaces.onMountedVolume("/Users/me/Pictures", mounts: mounts)
                && ComboPlaces.isPackage("Catalog.lrdata") && ComboPlaces.isPackage("PhotoLab.app") && !ComboPlaces.isPackage("Job 2026.12")
                && ComboPlaces.defaultFractions == [0.15, 0.70, 0.15],
              "\(favs)")
        // alpha.81: combo windows are saved for next time with each tab's Subfolders; older files still read.
        let oldTab = try? JSONDecoder().decode(SavedTab.self, from: Data("{\"path\":\"/Volumes/Share/Job\"}".utf8))
        let newTab = SavedTab(path: "/Volumes/Share/Job", recursive: true)
        let back = (try? JSONEncoder().encode(newTab)).flatMap { try? JSONDecoder().decode(SavedTab.self, from: $0) }
        check("T-PHOTO-96", "saved windows: a tab's Subfolders and a combo window survive saving; files without them still read",
              oldTab?.path == "/Volumes/Share/Job" && oldTab?.recursive == nil && back == newTab && back?.recursive == true,
              "\(String(describing: oldTab)) \(String(describing: back))")
        // alpha.84 (Comm): a message and its paths survive the wire and the history; the bracket rule only at
        // the start; a share path never climbs out with ".."; the history keeps the newest 300, each message once.
        let share = LabSharePath(host: "server", share: "Share", rel: "Job/Day 1/A_0001.NEF")
        var msg = CommMessage(id: "m1", time: 1_800_000_000, fromID: "a", fromName: "Mac A", toID: "", toName: "All",
                              text: "here is the latest file:", items: [CommItem(path: "/Volumes/Share/Job/Day 1/A_0001.NEF", isDir: false, share: share),
                                                                     CommItem(path: "/Users/me/Desktop/Notes", isDir: true, share: nil)])
        msg.outgoing = true
        msg.failed = ["Mac B"]
        let wired = CommMessage(msg.wire)
        let storedBack = CommMessage(msg.stored)
        let badShare = CommItem(["path": "/Volumes/Share/x", "share": ["host": "h", "share": "Share", "rel": "Job/../../etc"]])
        var hist: [CommMessage] = []
        for i in 0..<305 { hist = CommHistory.adding(CommMessage(id: "h\(i)", time: Double(i), fromID: "a", fromName: "A", toID: "", toName: "All", text: "x", items: []), to: hist) }
        let again = CommHistory.adding(hist[hist.count - 1], to: hist)
        check("T-PHOTO-98", "Comm: messages and paths survive the wire and the history; [..] only at the start; no '..' in a share path; history 300, once each",
              wired?.items == msg.items && wired?.outgoing == false && wired?.failed.isEmpty == true && wired?.text == msg.text && wired?.toAll == true
                && storedBack?.outgoing == true && storedBack?.failed == ["Mac B"] && storedBack?.items.count == 2
                && CommText.alert(in: " [Turnover due in 30 minutes!] ") == "Turnover due in 30 minutes!"
                && CommText.alert(in: "[Turnover] and more") == "Turnover" && CommText.alert(in: "file A_[1].jpg") == nil
                && CommText.alert(in: "[]") == nil && CommText.alert(in: "[no end") == nil
                && badShare?.share == nil && CommMessage(["id": "e", "text": "  "]) == nil
                && hist.count == 300 && hist.first?.id == "h5" && hist.last?.id == "h304" && again.count == 300,
              "wired \(wired != nil) stored \(storedBack != nil) hist \(hist.count)")

        // alpha.89: watch limits per share and over the app; the viewport rule's grace.
        let wb = WatchBudget(perShare: 2, appLimit: 3)
        let b1 = wb.take("/Volumes/Share/A", network: true), b2 = wb.take("/Volumes/Share/B", network: true)
        let b3 = wb.take("/Volumes/Share/C", network: true)          // over the share's 2
        let b4 = wb.take("/Volumes/Other/A", network: true)          // another share: allowed (3 in all)
        let b5 = wb.take("/Users/x/Local", network: false)           // over the app's 3
        wb.give("/Volumes/Share/A", network: true)
        let b6 = wb.take("/Volumes/Share/C", network: true)          // a place freed on that share
        let vp = ViewportPlan(grace: 10)
        let t0 = Date(timeIntervalSince1970: 1000)
        let p1 = vp.plan(wanted: ["/a", "/b"], watched: ["/b", "/c"], now: t0)
        let p2 = vp.plan(wanted: ["/a"], watched: ["/a", "/b", "/c"], now: t0.addingTimeInterval(5))
        let p3 = vp.plan(wanted: ["/a", "/b"], watched: ["/a", "/b", "/c"], now: t0.addingTimeInterval(8))
        let p4 = vp.plan(wanted: ["/a"], watched: ["/a", "/b", "/c"], now: t0.addingTimeInterval(11))
        let p5 = vp.plan(wanted: ["/a"], watched: ["/a", "/b"], now: t0.addingTimeInterval(19))
        let p6 = vp.plan(wanted: ["/a"], watched: ["/a", "/b"], now: t0.addingTimeInterval(21.5))
        check("T-PHOTO-99", "watch limits: 2 per share, 3 in all, a freed place reused; viewport: start what shows, stop after 10 s off screen, back on screen resets the grace",
              b1 && b2 && !b3 && b4 && !b5 && b6 && wb.live == 3 && wb.refused == 2
                && p1.start == ["/a"] && p1.stop.isEmpty && p1.next == t0.addingTimeInterval(10)
                && p2.start.isEmpty && p2.stop.isEmpty
                && p3.stop.isEmpty
                && p4.stop == ["/c"] && p4.next == t0.addingTimeInterval(21)
                && p5.stop.isEmpty && p6.stop == ["/b"] && p6.next == nil,
              "\(b1) \(b2) \(b3) \(b4) \(b5) \(b6) live \(wb.live) p1 \(p1.start) \(p1.stop) p4 \(p4.stop) p6 \(p6.stop)")
        // alpha.90: FTP without a port is port 21; the colour classes are named by their colour; Lockdown.
        let hp = ["192.168.1.20", "192.168.1.20:", "server.local:2121", "server.local:0", "server.local:x", "[::1]:2121", "[::1]", "::1"]
            .map { FTPServer.hostPort($0) }
        let ftpAddr = NetworkAddress.parse("ftp://192.168.1.20:/Jobs")
        check("T-PHOTO-100", "FTP: no port (or an empty or impossible one) is port 21; the host keeps no stray ':'",
              hp.map { $0.1 } == [21, 21, 2121, 21, 21, 2121, 21, 21]
                && hp.map { $0.0 } == ["192.168.1.20", "192.168.1.20", "server.local", "server.local", "server.local", "::1", "::1", "::1"]
                && FTPServer.normalizedHost("server.local:21") == "server.local" && FTPServer.normalizedHost("server.local:2121") == "server.local:2121"
                && ftpAddr?.host == "192.168.1.20" && ftpAddr?.subpath == ["Jobs"]
                && NetworkAddress.parse("ftp://user@server.local:2121")?.host == "server.local:2121",
              "\(hp) \(String(describing: ftpAddr))")
        MetaPlan.classNames = ColorClassNames.pm6
        let pm6 = ["Red", "Yellow", "Green", "Blue", "Purple", "Cyan", "Brown", "Trash"]
        let pmNames = ["Winner", "Winner alt", "Superior", "Superior alt", "Typical", "Typical alt", "Extras", "Trash"]
        let mine = ColorClassNames.resolved(saved: ["Keep", "Winner alt", "", "Second"], chosen: false)
        var lrFacts = PhotoFacts(); lrFacts.label = " cyan "
        var bothFacts = PhotoFacts(); bothFacts.label = "Cyan"; bothFacts.colorClass = 2
        var otherFacts = PhotoFacts(); otherFacts.label = "Winner"
        check("T-PHOTO-101", "colour classes as Photo Mechanic 6's default (names = xmp:Label words, matched back by name); Classic and Bridge sets offered; an untouched old default reads as the new one, a chosen one stays",
              MetaPlan.classNames == pm6 && MetaPlan.labelName(7) == "Brown" && MetaPlan.labelName(8) == "Trash" && MetaPlan.labelName(0) == nil
                && MetaPlan.colorClass(forLabel: " blue ") == 4 && MetaPlan.colorClass(forLabel: "Winner") == nil && MetaPlan.colorClass(forLabel: "") == nil
                && lrFacts.shownColorClass == 6 && bothFacts.shownColorClass == 2 && otherFacts.shownColorClass == nil
                && ColorClassNames.resolved(saved: pmNames, chosen: false) == pm6
                && ColorClassNames.resolved(saved: pmNames, chosen: true) == pmNames
                && ColorClassNames.resolved(saved: [], chosen: true) == pm6
                && mine == ["Keep", "Winner alt", "Green", "Second", "Purple", "Cyan", "Brown", "Trash"]
                && ColorClassNames.preset(of: pm6) == 0 && ColorClassNames.preset(of: pmNames) == 1
                && ColorClassNames.preset(of: ColorClassNames.adobeBridge) == 2 && ColorClassNames.preset(of: mine) == nil
                && ColorClassNames.adobeBridge[0] == "Select" && ColorClassNames.adobeBridge[4] == "To Do"
                && ColorClassNames.sameColours(["#E5413B", "#F08A24"], ["#E6403B", "#F08A24"]) && !ColorClassNames.sameColours(["#E5413B"], ["#F2CB2C"]),
              "\(mine)")
        var pmc = MetaChange(); pmc.colorClass = 5
        let pmWith = InPlaceValues(pmc, current: [PMPrefs.key: "1:3:2:000123"]).xmpChanges()
        let pmWithout = InPlaceValues(pmc, current: [:]).xmpChanges()
        check("T-PHOTO-103", "Photo Mechanic's Prefs field: class and rating parts changed, tag and frame kept, never added; an unreadable one left alone",
              PMPrefs.updated("1:3:2:000123", colorClass: 5, rating: nil) == "1:5:2:000123"
                && PMPrefs.updated("0:0:5:-00001", colorClass: nil, rating: 0) == "0:0:0:-00001"
                && PMPrefs.updated("0:0:5:-00001", colorClass: 9, rating: 7) == "0:8:5:-00001"
                && PMPrefs.updated("Tagged:0, ColorClass:1", colorClass: 2, rating: nil) == nil
                && PMPrefs.updated("1:3:2:000123", colorClass: nil, rating: nil) == nil
                && pmWith.contains { $0.0.local == "Prefs" && $0.1 == ["1:5:2:000123"] } && !pmWithout.contains { $0.0.local == "Prefs" }
                && (PMPrefs.exifToolArg(colorClass: 5, rating: nil) ?? "").hasPrefix("-XMP-photomech:Prefs#<${XMP-photomech:Prefs#;"),
              "\(pmWith.map { "\($0.0.local)=\($0.1)" })")
        let lk = LockdownRules([.delete, .move])
        let lkBack = LockdownRules(saved: lk.saved + ["nonsense"])
        let base = ["copy", "move", "generic"]
        check("T-PHOTO-102", "Lockdown: blocks only what is ticked, survives saving, drags out offer only what is allowed (Trash only without No Delete)",
              lk.blocks(.delete) && lk.blocks(move: true) && !lk.blocks(move: false) && !lk.blocks(.rename)
                && lkBack == lk && lk.saved == ["delete", "move"] && !LockdownRules().isOn && LockdownRules().reportLine == "LOCKDOWN off"
                && lk.reportLine == "LOCKDOWN delete,move"
                && LockdownRules().dragMask(base: base, trash: true) == ["copy", "move", "generic", "delete"]
                && lk.dragMask(base: base, trash: true) == ["copy"]
                && LockdownRules([.copy]).dragMask(base: base, trash: false) == ["move", "generic"]
                && LockdownRules([.copy, .move]).dragMask(base: base, trash: true) == ["delete"]
                && LockdownRules.refusal(.rename).text.contains("Nothing was changed"),
              "\(lk.saved) \(lk.dragMask(base: base, trash: true))")
        let ownJPEG = ImageMeta.preview(path: jpg, maxPixels: 64, way: .own) != nil
        let ownText = ImageMeta.preview(path: txt, maxPixels: 64, way: .own)
        check("T-PHOTO-93", "thumbnail lanes: pictures/PDF fast, Quick Look types slow, no Quick Look for big Photoshop files or on the fast lane; background order from the screen; failures remembered",
              lanesOK && orderOK && fails.contains("c") && !fails.contains("a") && fails.count == 1 && ownJPEG && ownText == nil,
              "lanes \(lanesOK) order \(orderOK) fails \(fails.count) ownJPEG \(ownJPEG) ownText \(ownText?.source ?? "nil")")

        // 2-8 Read it back through the same code the inspector uses.
        let secs = ImageMeta.read(path: jpg)
        var rows: [String: String] = [:]
        for s in secs { for (k, v) in s.rows { rows[k] = v } }
        for s in secs { for l in s.asciiLines { report.add("READ \(l)") } }
        func has(_ k: String, _ v: String) -> Bool { return rows[k] == v }
        check("T-PHOTO-2", "dimensions and aspect", has("Dimensions", "60 x 40 pixels") && has("Aspect ratio", "3:2"),
              "\(rows["Dimensions"] ?? "-") \(rows["Aspect ratio"] ?? "-")")
        check("T-PHOTO-3", "camera make and model", has("Make", "FindTestCam") && has("Model", "Model T1"),
              "\(rows["Make"] ?? "-") / \(rows["Model"] ?? "-")")
        check("T-PHOTO-4", "aperture, shutter, ISO, focal length",
              has("Aperture", "f/2.8") && has("Shutter speed", "1/250 s") && has("ISO", "400") && has("Focal length", "85 mm"),
              "\(rows["Aperture"] ?? "-") \(rows["Shutter speed"] ?? "-") \(rows["ISO"] ?? "-") \(rows["Focal length"] ?? "-")")
        check("T-PHOTO-5", "exposure compensation", has("Exposure comp.", "-0.7 EV"), rows["Exposure comp."] ?? "-")
        check("T-PHOTO-6", "lens", has("Lens", "Test Lens 85mm"), rows["Lens"] ?? "-")
        let g = rows["GPS"] ?? ""
        check("T-PHOTO-7", "GPS position", g.hasPrefix("34\u{00B0}03'") && g.hasSuffix("W") && has("Decimal", "34.052300, -118.243700"),
              "\(g) | \(rows["Decimal"] ?? "-")")
        check("T-PHOTO-8", "IPTC keywords and copyright", has("Keywords", "alpha, beta") && has("Copyright", "(c) Find Test"),
              "\(rows["Keywords"] ?? "-") | \(rows["Copyright"] ?? "-")")

        // 9 Thumbnail
        let thumb = ImageMeta.thumbnail(path: jpg, maxPixels: 32)
        check("T-PHOTO-9", "thumbnail made, no larger than asked", thumb != nil && thumb!.width <= 32 && thumb!.height <= 32,
              thumb.map { "\($0.width)x\($0.height)" } ?? "none")

        // 9b Embedded RAW preview: the test JPEG inside a NEF-style file marked "rotate 90 CW".
        files.writeData(nefWrapping(jpeg, orientation: 6), to: p("wrapped.NEF"))
        let pv = ImageMeta.preview(path: p("wrapped.NEF"), maxPixels: 1024)
        check("T-PHOTO-18", "RAW preview taken from the embedded JPEG and turned upright",
              pv?.source == "embedded camera preview" && pv?.image.width == 40 && pv?.image.height == 60,
              pv.map { "\($0.source) \($0.image.width)x\($0.image.height)" } ?? "none")
        let big = ImageMeta.preview(path: jpg, maxPixels: 1024)
        check("T-PHOTO-19", "JPEG preview decoded from the image itself (not its tiny EXIF thumbnail)",
              big?.image.width == 60 && big?.image.height == 40, big.map { "\($0.image.width)x\($0.image.height)" } ?? "none")

        // 115 alpha.128: a preview that lost its rotation (a vertical shown lying down) is turned as the file says
        if let ctx = CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let img = ctx.makeImage() {
            let md = NSMutableData()
            if let dst = CGImageDestinationCreateWithData(md, "public.jpeg" as CFString, 1, nil) {
                CGImageDestinationAddImage(dst, img, [kCGImagePropertyOrientation: 6] as CFDictionary)
                CGImageDestinationFinalize(dst)
            }
            let op = p("turned.jpg")
            _ = files.writeData(md as Data, to: op)
            FileReads.forget([op])
            let shape = ImageMeta.displayShape(op)
            let fixed = ImageMeta.matchingOrientation(img, path: op)
            let upright = ImageMeta.matchingOrientation(ImageMeta.rotate(img, 6), path: op)
            let plain = ImageMeta.matchingOrientation(img, path: jpg)
            check("T-PHOTO-115", "a preview lying the other way from its file is turned as the file's orientation says; others are left",
                  shape?.width == 40 && shape?.height == 60 && shape?.orientation == 6 && fixed.turned && fixed.image.width == 40
                    && fixed.image.height == 60 && !upright.turned && !plain.turned,
                  "shape \(String(describing: shape)) fixed \(fixed.image.width)x\(fixed.image.height) \(fixed.turned) upright \(upright.turned) plain \(plain.turned)")
        }

        // 40-44 PhotoLab: embedded previews through the shared reader (CameraPreviews, FileReads).
        embeddedPreviewChecks()
        // 59 alpha.35: Photography mode's own sort (natural filenames by default; folders first).
        do {
            func fe(_ n: String, dir: Bool = false, size: Int64 = 0, mod: Double = 0) -> FileEntry {
                return FileEntry(name: n, path: "/Volumes/Share/Job/" + n, kind: dir ? .directory : .file, size: size, modified: mod,
                                 created: 0, isHidden: false, linkToDirectory: false, device: 0, inode: 0, permissions: 0)
            }
            let es = [fe("DSC_10.NEF", size: 5, mod: 3), fe("dsc_2.NEF", size: 9, mod: 1), fe("Sub", dir: true),
                      fe("A_1.JPG", size: 1, mod: 2), fe("DSC_1.NEF", size: 7, mod: 4)]
            var facts: [String: PhotoFacts] = [:]
            var a = PhotoFacts(); a.rating = 3; a.dateTaken = "2026:11:29 14:05:09"; facts["/Volumes/Share/Job/DSC_10.NEF"] = a
            var b = PhotoFacts(); b.rating = 5; b.dateTaken = "2026:11:29 09:00:00"; facts["/Volumes/Share/Job/A_1.JPG"] = b
            func order(_ k: PhotoSortKey, _ d: Bool) -> String {
                return PhotoSort.sorted(es, by: k, descending: d, facts: facts).map { $0.name }.joined(separator: " ")
            }
            let byName = order(.filename, false), byTime = order(.captureTime, false), byRating = order(.rating, true)
            check("T-PHOTO-59", "Contact Sheet sort: natural filenames (DSC_2 before DSC_10), folders first; capture time and rating, unknown last",
                  byName == "Sub A_1.JPG DSC_1.NEF dsc_2.NEF DSC_10.NEF" && byTime == "Sub A_1.JPG DSC_10.NEF DSC_1.NEF dsc_2.NEF"
                    && byRating == "Sub A_1.JPG DSC_10.NEF DSC_1.NEF dsc_2.NEF",
                  "name [\(byName)] time [\(byTime)] rating [\(byRating)]")
        }
        // 60 alpha.41: the "no colour" dot (class 0) - no colour class and no label of a class.
        do {
            var f = PhotoFilter(); f.colorClasses = [0]; f.classNames = [1: "Winner", 2: "Red"]
            var none = PhotoFacts(); none.colorClass = 0
            var red = PhotoFacts(); red.colorClass = 2; red.label = "Red"
            var lbl = PhotoFacts(); lbl.label = "Red"
            let v = [none, red, lbl, PhotoFacts()].map { f.verdict(name: "a.NEF", hasSidecar: false, facts: $0) }
            f.colorClasses = [0, 2]
            let both = f.verdict(name: "a.NEF", hasSidecar: false, facts: red) == .show && f.verdict(name: "a.NEF", hasSidecar: false, facts: none) == .show
            check("T-PHOTO-60", "no-colour dot: shows pictures without a colour class or class label, hides coloured ones; with a colour dot: both",
                  v == [.show, .hide, .hide, .show] && both, "\(v)")
        }
        // 63 alpha.50/53: embedding a sidecar (host.files.embedSidecars, used by the Turnover QC plugin's
        // Prepare for Archive) through the checked swap: new version beside, read back, picture unchanged,
        // the sidecar only read, no working files left.
        do {
            let embDir = p("embed")
            _ = files.makeDir(embDir)
            let pic = Paths.join(embDir, "pic.jpg"), side = Paths.join(embDir, "pic.xmp")
            let xmpText = "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">"
                + "<rdf:Description rdf:about=\"\" xmlns:photoshop=\"http://ns.adobe.com/photoshop/1.0/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" photoshop:Headline=\"Test\">"
                + "<photoshop:SupplementalCategories><rdf:Bag><rdf:li>Event</rdf:li><rdf:li>Embedded</rdf:li></rdf:Bag></photoshop:SupplementalCategories>"
                + "<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">Embedded caption</rdf:li></rdf:Alt></dc:description>"
                + "</rdf:Description></rdf:RDF></x:xmpmeta>"
            _ = files.writeData(jpeg, to: pic)
            _ = files.writeData(Data(xmpText.utf8), to: side)
            let wops = FileOperations(platform: DarwinPlatform())
            wops.metadataTool = ExifToolMetadata()
            wops.journal = OperationJournal(files: AppFiles(supportDir: p("embed-notes"), cachesDir: files.cachesDir, logsDir: files.logsDir))
            let sideBefore = FileManager.default.contents(atPath: side)
            let hashBefore = ExifToolMetadata().imageHashes([pic])[pic]
            let er = wops.embedSidecars([(image: pic, sidecar: side)])
            let back = ExifToolMetadata().read(["-XMP-dc:Description"], files: [pic])[pic] ?? [:]
            let hashAfter = ExifToolMetadata().imageHashes([pic])[pic]
            let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: embDir)) ?? []).filter { $0.hasPrefix(".find-") }
            let caption = (back["XMP-dc:Description"] as? String) ?? ""
            let embOK = er.embedded == [pic] && er.failed.isEmpty && caption == "Embedded caption"
                && FileManager.default.contents(atPath: side) == sideBefore && hashBefore == hashAfter && leftovers.isEmpty
            check("T-PHOTO-63", "embedding a sidecar (Prepare for Archive): through the checked swap, read back, picture unchanged, sidecar untouched, no working files left",
                  embOK, "embedded \(er.embedded.count) failed \(er.failed.map { $0.why }) caption [\(caption)] same picture \(hashBefore == hashAfter) leftovers \(leftovers.count)", safety: true)
        }
        // 48 PhotoLab: sets (RAW + JPEG + sidecar as one row).
        let setDir = p("sets")
        _ = files.makeDir(setDir)
        for n in ["DSC_1.NEF", "DSC_1.JPG", "DSC_1.xmp", "DSC_2.JPG", "notes.txt", "DSC_3.xmp"] {
            _ = files.writeData(Data("x".utf8), to: Paths.join(setDir, n))
        }
        let setRows = FileSets.rows(DirectoryReader.read(setDir, includeHidden: false).entries)
        let set1 = setRows.first { $0.entry.name == "DSC_1.NEF" }
        let ren = set1.flatMap { FileSets.renames(members: $0.members, repName: "DSC_1.NEF", newName: "Job_1.NEF") } ?? []
        check("T-PHOTO-48", "sets: DSC_1 NEF+JPG+XMP one row (RAW shown), others alone; renaming the row renames all three",
              setRows.count == 4 && set1.map { FileSets.extLabel($0.entry.name, members: $0.members) } == "NEF+JPG+XMP"
                && set1?.entry.size == 3 && Set(ren.map { $0.newName }) == ["Job_1.NEF", "Job_1.JPG", "Job_1.xmp"]
                && FileSets.renames(members: set1?.members ?? [], repName: "DSC_1.NEF", newName: "Job_1.TIF") == nil,
              "\(setRows.map { $0.entry.name + "/" + "\($0.members.count)" }) \(ren.map { $0.newName })")

        // 49 A DNG is never in a set with another RAW or a sidecar (its metadata stays its own).
        let dngDir = p("sets-dng")
        _ = files.makeDir(dngDir)
        for n in ["DSC_5.NEF", "DSC_5.DNG", "DSC_5.JPG", "DSC_5.xmp", "DSC_6.DNG", "DSC_6.JPG"] {
            _ = files.writeData(Data("x".utf8), to: Paths.join(dngDir, n))
        }
        let dngRows = FileSets.rows(DirectoryReader.read(dngDir, includeHidden: false).entries)
        let dngLabels = Set(dngRows.map { FileSets.extLabel($0.entry.name, members: $0.members) + ":" + $0.entry.name })
        check("T-PHOTO-49", "sets: a DNG never shares a row with a same-named NEF or an XMP; DNG+JPG alone is a set",
              dngLabels == ["DNG:DSC_5.DNG", "NEF+JPG+XMP:DSC_5.NEF", "DNG+JPG:DSC_6.DNG"],
              dngLabels.sorted().joined(separator: " "), safety: true)

        // 50 PhotoLab S6: metadata dates decide when both sides have one; else file dates.
        let dA = MetaPlan.xmpDate("2026-11-27T10:30:00+01:00"), dB = MetaPlan.xmpDate("2026-11-27T09:30:00Z")
        let dC = MetaPlan.xmpDate("2026:11:27 09:30:05")
        let byDate = MetaPlan.current(imageModified: 200, sidecarModified: 100, imageMetadataDate: 10, sidecarMetadataDate: 20)
        let byFile = MetaPlan.current(imageModified: 200, sidecarModified: 100, imageMetadataDate: nil, sidecarMetadataDate: 20)
        let tie = MetaPlan.current(imageModified: 200, sidecarModified: 100, imageMetadataDate: 20, sidecarMetadataDate: 20)
        check("T-PHOTO-50", "S6: newer MetadataDate wins over file dates (tie = sidecar); one side without a date: file dates; XMP dates parsed with zones",
              byDate == .sidecar && byFile == .embedded && tie == .sidecar && dA != nil && dA == dB && dC.map { $0 - dB! } == 5
                && MetaPlan.xmpDate("not a date") == nil,
              "\(byDate) \(byFile) \(tie) \(String(describing: dA)) \(String(describing: dB)) \(String(describing: dC))")

        // 51 PhotoLab P18: the editor's smart field.
        let sm1 = MetaPlan.smartMerge("Ann, Bob", "bob; Cy", list: true, set: false)
        let sm2 = MetaPlan.smartMerge("Ann at the lake", "ann, Cy", list: false, set: false)
        let sm3 = MetaPlan.smartMerge("", "Cy", list: false, set: false)
        let sm4 = MetaPlan.smartMerge("old", "new", list: true, set: true)
        check("T-PHOTO-51", "smart field: lists add only new values, texts append what is missing, Set replaces",
              sm1 == "Ann, Bob, Cy" && sm2 == "Ann at the lake, Cy" && sm3 == "Cy" && sm4 == "new",
              "\(sm1) | \(sm2) | \(sm3) | \(sm4)")

        // 52-54 PhotoLab P19: template tokens, field references, joining with the picture's values.
        let trec: [String: Any] = ["XMP-dc:Subject": ["Lake", "Boat"], "XMP-photoshop:City": "Springfield",
                                   "ExifIFD:DateTimeOriginal": "2026:11:26 14:30:05", "IFD0:Make": "NIKON CORPORATION"]
        let tpath = "/Volumes/Share/Job/Raws/_ABC1234.NEF"
        var tt = MetaTemplate()
        tt.typed = [.personsShown: "Ann, Bob", .caption: "{persons} in {city}", .headline: "{caption}!"]
        let tk1 = tt.render("{filenamebase}_{seq:4}_{datesort} {time} {folder} {folder-1} {extension}", rec: trec, path: tpath, seq: 7)
        let tk2 = tt.render("{EXIF:Make[0:5]} {=seq*10+1} {pathto:Job} {pathfrom:/Volumes/Share} {nothing}", rec: trec, path: tpath, seq: 3)
        check("T-PHOTO-52", "template tokens: names, folders, dates, {seq:4}, slices, sums, paths, ExifTool tags; unknown kept",
              tk1 == "_ABC1234_0007_20261126 14:30:05 Raws Job NEF"
                && tk2 == "NIKON 31 /Volumes/Share/Job Job/Raws/_ABC1234.NEF {nothing}", "\(tk1) | \(tk2)")
        let hv = tt.render("{headline}", rec: trec, path: tpath, seq: 1)
        var loop = MetaTemplate()
        loop.typed = [.headline: "A {caption}", .caption: "B {headline}"]
        let lv1 = loop.render("{headline}", rec: ["XMP-photoshop:Headline": "old"], path: tpath, seq: 1)
        check("T-PHOTO-53", "field references use the template's values (chains), a loop stops at the picture's own value and is reported",
              hv == "Ann, Bob in Springfield!" && lv1 == "A B old" && loop.loops().count == 1, "\(hv) | \(lv1) | \(loop.loops())")
        var pm = tt
        pm.seqWidth = 4
        let pm1 = pm.render("{fbas:0,3}|{filenamebase:-4}|{filename:0,-4}|{city:0:UC}|{monthname} {day0}, {year4} {dow}|{seqn}|{frame}|{caption:0:tr: /_}|{make}|{sup1}",
                            rec: trec, path: tpath, seq: 12)
        check("T-PHOTO-55", "Photo Mechanic's variables, short forms and changes ({fbas:0,3}, {x:-4}, {x:0,-4}, UC, tr, dates, {seqn} digits)",
              pm1 == "_AB|1234|_ABC1234|SPRINGFIELD|November 26, 2026 Thursday|0012|1234|Ann,_Bob_in_Springfield|NIKON CORPORATION|", pm1)
        var rr = RenameRule()
        rr.mode = .variables
        let rtext = "{datesort}_{city}/{sup1}_{seqn}"
        rr.template = rtext
        var rt = MetaTemplate()
        rt.seqWidth = 3
        rr.render = { p, i in rt.render(rtext, rec: trec, path: p, seq: 1 + i) }
        let rn = rr.apply(to: "_ABC1234.NEF", index: 4, isFolder: false, path: tpath)
        check("T-PHOTO-56", "Batch Rename with variables: worked out per file, \"/\" made \"-\", extension kept", rn == "20261126_Springfield-_005.NEF", rn)

        // 115-116 alpha.131: one rule for picture groups (List and Contact Sheet); a separate view acts on exactly the files picked.
        do {
            let gn = ["A.NEF", "A.JPG", "a.heic", "A.xmp", "B.DNG", "B.JPG", "B.xmp", "C.NEF", "C.DNG", "C.JPG", "C.xmp", "C.DNG.xmp",
                      "D.NEF", "D.CR2", "D.JPG", "E.JPG", "E.xmp", "F.NEF", "F.NEF.xmp", "F.JPG", "notes.txt"]
            let gs = Set(PictureGroups.groups(gn).map { $0.joined(separator: "|") })
            let wantGroups: Set<String> = ["A.NEF|A.JPG|a.heic|A.xmp", "B.DNG|B.JPG|B.xmp", "C.NEF|C.JPG|C.xmp", "F.NEF|F.JPG|F.NEF.xmp"]
            let lst: (String) -> [String] = { _ in gn }
            let sepRaw = PictureGroups.forOperation(["/d/A.NEF"], combined: false, list: lst)
            let sepJpg = PictureGroups.forOperation(["/d/A.JPG", "/d/A.xmp"], combined: false, list: lst)
            let comb = PictureGroups.forOperation(["/d/A.JPG"], combined: true, list: lst)
            let alone = PictureGroups.forOperation(["/d/E.JPG", "/d/C.DNG", "/d/D.NEF", "/d/notes.txt"], combined: true, list: lst)
            check("T-PHOTO-115", "picture groups: RAW + JPG/HEIC + XMP; a DNG owns them only with no camera RAW; JPG+XMP, two RAWs, a converted DNG stand alone; separate = exactly the files picked",
                  gs == wantGroups && sepRaw == ["/d/A.NEF"] && sepJpg == ["/d/A.JPG", "/d/A.xmp"]
                    && comb == ["/d/A.JPG", "/d/A.NEF", "/d/a.heic", "/d/A.xmp"] && alone == ["/d/E.JPG", "/d/C.DNG", "/d/D.NEF", "/d/notes.txt"],
                  "\(gs.sorted()) | \(sepRaw) | \(sepJpg) | \(comb) | \(alone)", safety: true)
            var fr = RenameRule()
            fr.mode = .format
            fr.baseName = "Job"
            let og = PictureGroups.operationGroups(["/d/A.NEF", "/d/A.JPG", "/d/E.JPG", "/d/F.NEF"], combined: true, list: lst)
            let bp = RenamePlan.make(groups: og, isFolder: { _ in false }, rule: fr, existing: { _ in gn })
            let bn = Set(bp.items.map { "\($0.oldName)>\($0.newName)" })
            let wantNames: Set<String> = ["A.NEF>Job_001.NEF", "A.JPG>Job_001.JPG", "a.heic>Job_001.heic", "A.xmp>Job_001.xmp",
                                          "E.JPG>Job_002.JPG", "F.NEF>Job_003.NEF", "F.JPG>Job_003.JPG", "F.NEF.xmp>Job_003.NEF.xmp"]
            var sq = FindReplaceQuery()
            sq.steps = [FindReplaceStep(find: "F", replaceWith: "Shot_7")]
            let fp = FindReplace.namesPlan(groups: PictureGroups.operationGroups(["/d/F.NEF"], combined: true, list: lst), isFolder: { _ in false },
                                           query: sq, existing: { _ in gn })
            let fn = Set(fp.items.map { $0.newName })
            check("T-PHOTO-116", "a group renamed as one: Batch Rename numbers each picture once, every file keeps its own ending (.NEF.xmp); Find and Replace renames the group by its RAW",
                  bn == wantNames && bp.canRun && fn == ["Shot_7.NEF", "Shot_7.JPG", "Shot_7.NEF.xmp"],
                  "\(bn.sorted()) | \(fn.sorted())")
        }

        // 117 alpha.136: Open With - types from extensions (no disk read), typed extensions cleaned, every listed type
        // known to macOS, and the apps for JPEG and PDF found. Read only: nothing is changed in Launch Services here.
        do {
            let jpg = OpenWithTypes.utis(["jpg", "jpeg"])
            let clean = [OpenWithTypes.cleanExtension(" .CR3 "), OpenWithTypes.cleanExtension("*.nef"), OpenWithTypes.cleanExtension("a/b"),
                         OpenWithTypes.cleanExtension("")]
            let unknown = OpenWithTypes.builtIn.filter { OpenWithTypes.utis($0.exts).isEmpty }.map { $0.name }
            let jpegApps = OpenWithTypes.handlers("public.jpeg"), pdfApps = OpenWithTypes.handlers("com.adobe.pdf")
            check("T-PHOTO-117", "Open With: a type from its extension (jpg and jpeg are one), extensions typed cleanly, every listed type known, apps for JPEG and PDF found",
                  jpg == ["public.jpeg"] && clean[0] == "cr3" && clean[1] == "nef" && clean[2] == nil && clean[3] == nil
                    && unknown.isEmpty && !jpegApps.isEmpty && !pdfApps.isEmpty,
                  "jpg \(jpg) clean \(clean) unknown \(unknown) jpeg apps \(jpegApps.count) pdf apps \(pdfApps.count)")
        }

        // 118-120 alpha.138: Print - Enhance spreads a flat picture's tones; the layouts fit the page; the pages
        // (count, Board turned to the picture) - drawn in memory, nothing written or printed.
        do {
            var hist = [Int](repeating: 0, count: 256)
            for v in 60...90 { hist[v] = 100 }
            let lut = PrintEnhance.lookup(hist, count: 31 * 100) ?? []
            let flat = PrintEnhance.lookup([Int](repeating: 0, count: 120) + [500] + [Int](repeating: 0, count: 135), count: 500)
            var img: CGImage? = nil
            if let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                for x in 0..<64 {
                    let g = CGFloat(60 + x / 2) / 255
                    ctx.setFillColor(CGColor(red: g, green: g, blue: g, alpha: 1))
                    ctx.fill(CGRect(x: x, y: 0, width: 1, height: 64))
                }
                img = ctx.makeImage()
            }
            var spread = 0
            if let i = img, let e = PrintEnhance.apply(i), let ctx = CGContext(data: nil, width: 64, height: 1, bitsPerComponent: 8, bytesPerRow: 256,
                                                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                ctx.draw(e, in: CGRect(x: 0, y: 0, width: 64, height: 1))
                if let raw = ctx.data {
                    let px = raw.bindMemory(to: UInt8.self, capacity: 256)
                    spread = Int(px[63 * 4]) - Int(px[0])
                }
            }
            check("T-PHOTO-118", "Print Enhance: a flat picture's tones spread over the whole range (a one-tone picture left alone)",
                  lut.count == 256 && lut[60] < 10 && lut[90] > 245 && (100...160).contains(Int(lut[75])) && flat == nil && spread > 200,
                  "lut 60/75/90 \(lut.count == 256 ? "\(lut[60])/\(lut[75])/\(lut[90])" : "-") flat \(flat == nil) spread \(spread)")
            let letter = CGSize(width: 612, height: 792)
            var inside = true
            for k in PrintKind.all {
                let pg = PrintLayout.page(k, paper: letter, pictureIsWide: false)
                let page = CGRect(origin: .zero, size: pg)
                let sl = PrintLayout.slots(k, page: pg)
                if sl.count != k.perPage { inside = false }
                for s in sl where !page.contains(s.picture) || !page.contains(s.text) || s.picture.intersects(s.text) || s.picture.height < 60 { inside = false }
            }
            let fitted = PrintLayout.fit(CGSize(width: 300, height: 200), in: CGRect(x: 0, y: 0, width: 100, height: 100), centreVertically: false)
            check("T-PHOTO-119", "Print layouts: every slot on the page, pictures and text apart, the right number per page; a picture fitted at the top",
                  inside && fitted.width == 100 && abs(fitted.height - 200.0 / 3.0) < 0.01 && fitted.minY == 0
                    && PrintLayout.page(.board, paper: letter, pictureIsWide: true).width == 792 && PrintLayout.pages(.six, count: 7) == 2)
            var pageInfo = "no test JPEG"
            if let jd = makeTestJPEG() {
                let items: [PrintItem] = (0..<7).map { i in
                    let it = PrintItem(FileEntry(name: "P_\(i).JPG", path: "/Volumes/Share/Job/P_\(i).JPG", kind: .file, size: 1, modified: 0, created: 0,
                                                 isHidden: false, linkToDirectory: false, device: 0, inode: 0, permissions: 0o644))
                    it.jpeg = i == 6 ? nil : jd
                    it.text = "P_\(i).JPG\nCaption"
                    return it
                }
                func pages(_ k: PrintKind) -> (Int, CGRect) {
                    guard let d = PrintRenderer.pdf(items, kind: k, paper: letter, enhance: false), let prov = CGDataProvider(data: d as CFData),
                          let doc = CGPDFDocument(prov) else { return (0, .zero) }
                    return (doc.numberOfPages, doc.page(at: 1)?.getBoxRect(.mediaBox) ?? .zero)
                }
                let one = pages(.one), six = pages(.six), board = pages(.board)
                pageInfo = "1-up \(one.0) six \(six.0) board \(board.0) \(board.1.size)"
                check("T-PHOTO-120", "Print pages: 7 pictures make 7 pages 1-up and 2 pages 6-up; Board turns the page to a wide picture; a missing picture still makes its page",
                      one.0 == 7 && six.0 == 2 && board.0 == 7 && board.1.width > board.1.height && one.1.height > one.1.width, pageInfo)
            } else {
                check("T-PHOTO-120", "Print pages", false, pageInfo)
            }
        }

        // 118 alpha.142: What's New - the release notes are in the app, their newest section is this version, the
        // testers' checklists are left out, and after an update the releases since the last start are shown.
        do {
            let all = WhatsNewWindow.allSections()
            let md = "## 1.0.0-alpha.3 \u{2014} Three\n- **New** thing\n\n**Test (5 minutes):**\n1. step\n\n## 1.0.0-alpha.2 - Two\n- two\n\nTest checklist (5 minutes):\n[ ] 1  x\n\n## 1.0.0-alpha.1 \u{2014} One\n- one\n"
            let s3 = WhatsNewText.sections(md)
            let since = WhatsNewText.since(s3, seen: "1.0.0-alpha.1", current: "1.0.0-alpha.3").map { $0.version }
            let leak = all.prefix(20).contains { $0.lines.contains { $0.contains("[ ]") || $0.lowercased().hasPrefix("**test") } }
            check("T-PHOTO-118", "What's New: the release notes are in the app, newest = this version; checklists left out; the releases since the last start",
                  all.first?.version == App.version && !leak && s3.count == 3 && s3[0].lines == ["- **New** thing"] && s3[1].lines == ["- two"]
                    && since == ["1.0.0-alpha.3", "1.0.0-alpha.2"] && WhatsNewText.since(s3, seen: nil, current: "1.0.0-alpha.3").isEmpty,
                  "bundled \(all.count), first \(all.first?.version ?? "none"), leak \(leak), parsed \(s3.map { $0.lines }), since \(since)")
        }

        // 112-114 alpha.127: Find and Replace in steps (recipes).
        do {
            var pathSteps = [FindReplaceStep(find: "/Volumes/Share/Clients/", replaceWith: "")]
            pathSteps += FindReplaceRecipes.builtIn[0].steps
            pathSteps.append(FindReplaceStep(find: "^raws$", replaceWith: "", regex: true))
            var fq = FindReplaceQuery()
            fq.steps = pathSteps
            fq.fields = [.keywords, .caption]
            let frRecs: [String: [String: Any]] = [
                "/V/a.NEF": ["XMP-dc:Subject": ["/Volumes/Share/Clients/Project Name/Shoot  Day/03.Selects/01_RAWs", "Selects"]],
                "/V/b.NEF": ["XMP-dc:Subject": ["Boat", "boat"], "XMP-dc:Description": "Nothing to change"],
            ]
            let fp = FindReplace.metadataPlan(records: frRecs, order: ["/V/a.NEF", "/V/b.NEF"], query: fq)
            let fkw = fp.first?.change.set[.keywords] ?? "-"
            let ftrace = fp.first?.fields.first?.trace ?? []
            check("T-PHOTO-112", "Find and Replace steps: one pass, in order; keywords split again after each step, numbers and empty values dropped, each value once; unchanged pictures not written",
                  fp.count == 1 && fkw == "Project Name, Shoot Day, Selects" && ftrace.count == pathSteps.count + 1,
                  "\(fp.count) | \(fkw) | \(ftrace.count)")
            var tq = FindReplaceQuery()
            tq.steps = FindReplaceRecipes.builtIn[1].steps
            let tidyRunner = FindReplaceRunner(tq)
            let tidy = tidyRunner.text("  Ann  and   Bob , at the__lake  ") ?? "-"
            let tidyName = FindReplace.namesPlan(paths: ["/V/A__B  C.NEF", "/V/Fine.NEF"], isFolder: { _ in false }, query: tq,
                                                 existing: { _ in ["A__B  C.NEF", "Fine.NEF"] })
            let tnames = tidyName.items.map { $0.newName }
            var bad = FindReplaceQuery()
            bad.steps = [FindReplaceStep(find: "abc"), FindReplaceStep(find: "(", regex: true)]
            var cs = FindReplaceQuery()
            cs.steps = [FindReplaceStep(find: "(\\w+) (\\w+)", replaceWith: "$2 $1", regex: true), FindReplaceStep(find: "X", replaceWith: "y", caseSensitive: true)]
            let csOut = FindReplaceRunner(cs).text("ann Xx") ?? "-"
            check("T-PHOTO-113", "Find and Replace steps: Tidy (spaces, double underscores, before commas, ends) on text and names, extension kept; a bad regex is reported; $1 and match case",
                  tidy == "Ann and Bob, at the_lake" && tnames == ["A_B C.NEF"] && bad.problem?.hasPrefix("Step 2:") == true && csOut == "yx ann",
                  "\(tidy) | \(tnames) | \(bad.problem ?? "nil") | \(csOut)")
            let own = [FindReplaceRecipe(name: "Mine", steps: [FindReplaceStep(find: "a", replaceWith: "b", regex: true, caseSensitive: true)])]
            let back = FindReplaceRecipes.decode(FindReplaceRecipes.encode(own + FindReplaceRecipes.builtIn))
            let merged = FindReplaceRecipes.merge(FindReplaceRecipe(name: "Mine", steps: []), into: back, keepBoth: true)
            let replaced = FindReplaceRecipes.merge(FindReplaceRecipe(name: "Mine", steps: []), into: back, keepBoth: false)
            check("T-PHOTO-114", "recipes: own ones saved and read back (built-ins never saved), import keeps both as \"(imported)\" or replaces; names unique against built-ins",
                  back == own && merged.map { $0.name } == ["Mine", "Mine (imported)"] && replaced.count == 1 && replaced[0].steps.isEmpty
                    && FindReplaceRecipes.uniqueName("Tidy spaces and underscores", in: own) == "Tidy spaces and underscores 2",
                  "\(back.map { $0.name }) | \(merged.map { $0.name }) | \(replaced.count)")
        }

        // 121-122 alpha.165 (user): variables in Find and Replace steps and in every rename mode, per file.
        do {
            let rf: (String, [String: Any]) -> FindReplaceRender = { p, rec in { t, w in MetaTemplate().render(t, rec: rec, path: p, seq: 1, wrap: w) } }
            var vq = FindReplaceQuery()
            vq.steps = [FindReplaceStep(find: "{make}", replaceWith: "{make:0,3:UC}"),
                        FindReplaceStep(find: "^{folder}_", replaceWith: "", regex: true),       // "Job.A": the dot is a dot
                        FindReplaceStep(find: "x$", replaceWith: "{model}", regex: true),         // "$1 Z9" goes in as it is
                        FindReplaceStep(find: "{city}", replaceWith: "never")]                    // empty for this file: skipped
            vq.fields = [.caption]
            let vimg = "/V/Job.A/JobxA_DSC1.NEF"
            let vrecs: [String: [String: Any]] = [vimg: ["EXIF:Make": "Nikon", "EXIF:Model": "$1 Z9", "XMP-dc:Description": "JobxA_Nikon x"]]
            let vp = FindReplace.metadataPlan(records: vrecs, order: [vimg], query: vq, render: rf)
            let vcap = vp.first?.change.set[.caption] ?? "-"
            var nq = FindReplaceQuery()
            nq.steps = [FindReplaceStep(find: "{folder}_", replaceWith: "{make:0,1}")]
            let nimg = "/V/Job.A/Job.A_DSC1.NEF"
            let np = FindReplace.namesPlan(groups: [[nimg]], isFolder: { _ in false }, query: nq, existing: { _ in ["Job.A_DSC1.NEF"] },
                                           render: { p in rf(p, ["EXIF:Make": "Nikon"]) })
            check("T-PHOTO-121", "Find and Replace with variables: worked out per file, values taken literally in a regular expression ({folder} \"Job.A\", \"$1\"), a step whose Find is empty for that file skipped; names too; a regex with a variable checks as valid",
                  vcap == "JobxA_NIK $1 Z9" && np.items.first?.newName == "NDSC1.NEF" && vq.problem == nil && vq.hasVariables,
                  "\(vcap) | \(np.items.first?.newName ?? "-") | \(vq.problem ?? "nil")")
            var rr = RenameRule()
            rr.mode = .addText
            rr.addText = "_{make:0,3:UC}/{model}"
            rr.vars = { t, p, i in MetaTemplate().render(t, rec: ["EXIF:Make": "Nikon", "EXIF:Model": "Z9"], path: p, seq: i + 1) }
            let r1 = rr.apply(to: "DSC1.NEF", index: 0, isFolder: false, path: "/V/DSC1.NEF")
            rr.mode = .replace
            rr.find = "DSC"
            rr.replaceWith = "{make}_"
            let r2 = rr.apply(to: "DSC1.NEF", index: 0, isFolder: false, path: "/V/DSC1.NEF")
            rr.vars = { _, _, _ in nil }        // details still being read: the name stays for now
            let r3 = rr.apply(to: "DSC1.NEF", index: 0, isFolder: false, path: "/V/DSC1.NEF")
            check("T-PHOTO-122", "Rename with variables in Add Text and Replace (per file; \"/\" becomes \"-\"); while the details are read the name stays",
                  r1 == "DSC1_NIK-Z9.NEF" && r2 == "Nikon_1.NEF" && r3 == "DSC1.NEF", "\(r1) | \(r2) | \(r3)")
        }

        // 123 alpha.165: the lab's shared lists (caption presets) - newest change wins, the same on every Mac whatever
        // order the changes arrive in; a deletion travels; a change made here is stamped after what it replaces.
        do {
            let a1 = LabShared.Record(id: "p1", at: 1000, by: "macA", deleted: false, json: "{\"name\":\"A\"}")
            let b1 = LabShared.Record(id: "p1", at: 2000, by: "macB", deleted: false, json: "{\"name\":\"B\"}")
            let tie = LabShared.Record(id: "p1", at: 2000, by: "macC", deleted: false, json: "{\"name\":\"C\"}")
            let del = LabShared.Record(id: "p2", at: 3000, by: "macA", deleted: true, json: "")
            let p2 = LabShared.Record(id: "p2", at: 1500, by: "macB", deleted: false, json: "{\"name\":\"Two\"}")
            let x = LabShared.merge(LabShared.merge([a1, p2], [b1]).merged, [tie, del]).merged
            let y = LabShared.merge(LabShared.merge([del, tie], [a1]).merged, [b1, p2]).merged
            let same = Set(x.map { "\($0.id)|\($0.json)|\($0.deleted)" }) == Set(y.map { "\($0.id)|\($0.json)|\($0.deleted)" })
            let won = x.first { $0.id == "p1" }?.json == tie.json && x.first { $0.id == "p2" }?.deleted == true
            let again = LabShared.merge(x, x).changed
            let st = LabShared.stamp("p1", json: "{}", by: "macA", now: 500, existing: tie)
            let bad = LabShared.decode([["id": "", "at": 1], ["id": "q", "at": 1, "json": ""], ["id": "ok", "at": 5, "json": "{}"]])
            check("T-PHOTO-123", "lab shared lists: newest change wins (ties by Mac), any order gives the same list, deletions travel, merging again changes nothing, a change here is stamped later, bad records refused",
                  same && won && !again && st.at == 2001 && bad.count == 1 && LabShared.Record(LabShared.Record(id: "z", at: 9, by: "m", deleted: false, json: "{}").dict) != nil,
                  "\(same) \(won) \(again) \(st.at) \(bad.count)")
        }
        let j1 = tt.value(.keywords, template: "boat, Dock", mode: .append, rec: trec, path: tpath, seq: 1)
        let j2 = tt.value(.city, template: "", mode: .append, rec: trec, path: tpath, seq: 1)
        let j3 = tt.value(.city, template: "", mode: .replace, rec: trec, path: tpath, seq: 1)
        let j4 = tt.value(.city, template: "North", mode: .prepend, rec: trec, path: tpath, seq: 1)
        let j5 = tt.value(.city, template: "Springfield", mode: .replace, rec: trec, path: tpath, seq: 1)
        check("T-PHOTO-54", "joining: list append adds only new values; empty append = no change; empty replace clears; prepend; same value = no write",
              j1 == "Lake, Boat, Dock" && j2 == nil && j3 == "" && j4 == "North Springfield" && j5 == nil,
              "\(String(describing: j1)) | \(String(describing: j2)) | \(String(describing: j3)) | \(String(describing: j4)) | \(String(describing: j5))")

        // 45 PhotoLab: xmp:Label follows the colour class (ColorClass is the master).
        var lc = MetaChange()
        lc.colorClass = 4
        let lv = InPlaceValues(lc, current: [:]).xmpChanges()
        var lc0 = MetaChange()
        lc0.colorClass = 0
        let lv0 = InPlaceValues(lc0, current: [:]).xmpChanges()
        check("T-PHOTO-45", "colour class 4 writes its name as xmp:Label (Photo Mechanic 6 default: Blue); class 0 removes it",
              lv.contains { $0.0.local == "Label" && $0.1 == ["Blue"] } && lv0.contains { $0.0.local == "Label" && $0.1.isEmpty },
              "\(lv.map { "\($0.0.local)=\($0.1)" }) / \(lv0.map { "\($0.0.local)=\($0.1)" })")

        // 46 Opening a selection: one request per application (one Camera Raw session for many RAWs)
        let fakeApps: [String: String] = ["nef": "/Applications/PS.app", "cr3": "/Applications/PS.app", "pdf": "/Applications/Acro.app"]
        let og = OpenGroups.group(["/V/J/a.NEF", "/V/J/b.pdf", "/V/J/c.nef", "/V/J/d.CR3", "/V/J/e.xyz", "/V/J/f.xyz"],
                                  appForExtension: { fakeApps[$0] })
        let ogWant = [OpenGroup(app: "/Applications/PS.app", paths: ["/V/J/a.NEF", "/V/J/c.nef", "/V/J/d.CR3"]),
                      OpenGroup(app: "/Applications/Acro.app", paths: ["/V/J/b.pdf"]),
                      OpenGroup(app: nil, paths: ["/V/J/e.xyz"]),
                      OpenGroup(app: nil, paths: ["/V/J/f.xyz"])]
        let ogAll = OpenGroups.all(["/V/J/a.NEF", "/V/J/b.pdf"], app: "/Applications/PS.app")
        check("T-PHOTO-46", "a selection opens with one request per application, in selection order",
              og == ogWant && ogAll.count == 1 && ogAll[0].paths.count == 2 && OpenGroups.all([], app: "x").isEmpty,
              "\(og.map { "\($0.app ?? "-"):\($0.paths.count)" })")

        // 20-22 Photography mode facts and the contact sheet
        let nf = PhotoFactsReader.readNative(path: jpg)
        check("T-PHOTO-20", "photo facts read by macOS (camera, size)",
              nf.readable && nf.facts.camera == "FindTestCam Model T1" && nf.facts.width == 60, "\(nf.facts)")
        var sheetOpts = ContactSheetOptions()
        sheetOpts.title = "Self-Test"
        var err: Int32 = 0
        let sheetEntries = [jpg, p("wrapped.NEF")].compactMap { FileEntry.make(path: $0, err: &err) }
        let pdf = ContactSheetMaker.render(sheetEntries, options: sheetOpts, progress: { _ in })
        let head = pdf.map { String(data: $0.prefix(5), encoding: .ascii) ?? "" } ?? ""
        check("T-PHOTO-21", "contact sheet PDF rendered", head == "%PDF-" && (pdf?.count ?? 0) > 1000, "\(head) \(pdf?.count ?? 0) bytes")
        check("T-PHOTO-22", "making the contact sheet left the pictures unchanged", fingerprint(jpg) == before, safety: true)

        // 24-27 Fast folder listing (getattrlistbulk) gives exactly what readdir + lstat gives.
        let ld = p("listing")
        _ = files.makeDir(ld)
        _ = files.makeDir(Paths.join(ld, "a folder"))
        files.writeText("x", to: Paths.join(ld, ".hidden"))
        files.writeText("caf\u{00E9} \u{00FC}", to: Paths.join(ld, "caf\u{00E9} \u{00FC} \u{2605}.txt"))
        files.writeData(Data(count: 123_457), to: Paths.join(ld, "big.bin"))
        _ = files.makeSymlink(Paths.join(ld, "link"), to: Paths.join(ld, "a folder"))
        for i in 0..<300 { files.writeText("\(i)", to: Paths.join(ld, String(format: "file %03d.txt", i))) }
        let d1 = BulkLister.compareWithClassic(ld)
        check("T-LIST-1", "fast listing equals classic listing (test folder, 305 items)", d1.isEmpty, d1.joined(separator: " | "), safety: true)
        let d2 = BulkLister.compareWithClassic(ld, bufferSize: 2048)
        check("T-LIST-2", "fast listing with a tiny buffer (many requests) equals classic", d2.isEmpty, d2.joined(separator: " | "), safety: true)
        let d3 = BulkLister.compareWithClassic(NSHomeDirectory())
        check("T-LIST-3", "fast listing equals classic listing (home folder; warning only, it may change meanwhile)", d3.isEmpty, d3.joined(separator: " | "))
        let d4 = BulkLister.compareWithClassic("/Applications")
        check("T-LIST-4", "fast listing equals classic listing (/Applications; warning only)", d4.isEmpty, d4.joined(separator: " | "))
        // alpha.126: metadata lanes - big pictures (100 MB+, not sidecars) one at a time on their own, the rest in
        // groups of 6 in order; worker 0 takes the big ones first, the others the small ones; each helps the other.
        do {
            let mb: Int64 = 1 << 20
            let sizes: [Int64] = [5 * mb, 200 * mb, 5 * mb, 150 * mb, 99 * mb, 300 * mb, 5 * mb, 5 * mb, 5 * mb, 5 * mb, 120 * mb]
            let side = [false, false, false, false, false, true, false, false, false, false, false]
            let on = MetaLanes(sizes: sizes, sidecar: side, lanes: true)
            let off = MetaLanes(sizes: sizes, sidecar: side, lanes: false)
            func drain(_ l: MetaLanes, _ w: Int) -> [[Int]] {
                var ns = 0, nb = 0, out: [[Int]] = []
                while let j = l.next(worker: w, nextSmall: &ns, nextBig: &nb) { out.append(j) }
                return out
            }
            let o0 = drain(on, 0), o1 = drain(on, 1)
            let each = (on.small + on.big).flatMap { $0 }.sorted() == Array(sizes.indices)
                && (off.small + off.big).flatMap { $0 }.sorted() == Array(sizes.indices)
            let ok = each && on.big == [[1], [3], [10]] && on.small == [[0, 2, 4, 5, 6, 7], [8, 9]] && off.big.isEmpty
                && off.small == [[0, 1, 2, 3, 4, 5], [6, 7, 8, 9, 10]] && on.workers(usual: 3) == 4 && off.workers(usual: 3) == 2
                && o0 == [[1], [3], [10], [0, 2, 4, 5, 6, 7], [8, 9]] && o1 == [[0, 2, 4, 5, 6, 7], [8, 9], [1], [3], [10]]
            check("T-PHOTO-111", "metadata lanes: every file in exactly one job; big pictures on their own; each lane helps the other", ok,
                  "big \(on.big) small \(on.small) off \(off.small) w0 \(o0) w1 \(o1)", safety: true)
        }
        // alpha.125: Date Added is asked for only when shown; the shorter records must list the same.
        let d6 = BulkLister.compareWithClassic(ld, wantAdded: false)
        check("T-LIST-6", "fast listing without Date Added equals classic listing (test folder)", d6.isEmpty, d6.joined(separator: " | "), safety: true)
        let d7 = BulkLister.compareWithClassic(ld, bufferSize: 2048, wantAdded: false)
        check("T-LIST-7", "fast listing without Date Added, tiny buffer, equals classic", d7.isEmpty, d7.joined(separator: " | "), safety: true)
        let d5 = BulkLister.checkCapturedRecords()
        check("T-LIST-5", "folder records from the lab's SMB servers (108 bytes, no size field) parse as folders", d5.isEmpty,
              d5.joined(separator: " | "), safety: true)

        // 10 Not an image inside: handled without a crash, says so.
        files.writeText("not really a raw file", to: p("fake.NEF"))
        let fake = ImageMeta.read(path: p("fake.NEF"))
        check("T-PHOTO-10", "unreadable RAW handled gracefully", !fake.isEmpty, "\(fake.count) sections")

        // 11 Sidecar beside a RAW file
        files.writeText("<x:xmpmeta><rdf:RDF><rdf:Description xmp:Rating=\"3\" xmp:Label=\"Green\"/></rdf:RDF></x:xmpmeta>", to: p("fake.xmp"))
        let sc = Sidecars.find(for: p("fake.NEF"))
        let fields = sc.flatMap { XMPReader.read(path: $0) }
        check("T-PHOTO-11", "sidecar found and read", sc == p("fake.xmp") && fields?.rating == 3 && fields?.label == "Green",
              "\(sc ?? "none") \(String(describing: fields?.rating))")

        // 47 DNGs never have a sidecar (alpha.6, user's rule): "twin.xmp" is the NEF's only, the DNG is written
        // inside itself only - also with embedded writing off in Settings - so stars/metadata never cross over.
        files.writeText("not really a raw file", to: p("twin.NEF"))
        files.writeText("not really a dng file", to: p("twin.DNG"))
        files.writeText("not really a raw file", to: p("solo.DNG"))
        files.writeText("<x:xmpmeta><rdf:RDF><rdf:Description xmp:Rating=\"4\"/></rdf:RDF></x:xmpmeta>", to: p("twin.xmp"))
        files.writeText("<x:xmpmeta><rdf:RDF><rdf:Description xmp:Rating=\"2\"/></rdf:RDF></x:xmpmeta>", to: p("solo.xmp"))
        files.writeText("not really a jpeg", to: p("twin.JPG"))
        let tNef = Sidecars.find(for: p("twin.NEF")), tDng = Sidecars.find(for: p("twin.DNG")), tSolo = Sidecars.find(for: p("solo.DNG"))
        let tJpg = Sidecars.find(for: p("twin.JPG"))
        let tAssoc = Sidecars.associate(["twin.NEF", "twin.DNG", "twin.xmp", "twin.JPG", "solo.DNG", "solo.xmp"]).pairs
        let tCopy = PictureGroups.expand([p("twin.DNG")]) { _ in ["twin.NEF", "twin.DNG", "twin.xmp", "twin.JPG"] }
        let keepXMP = MetaPlan.writeEmbeddedXMP, keepIPTC = MetaPlan.writeEmbeddedIPTC, keepSide = MetaPlan.writeSidecar
        MetaPlan.writeEmbeddedXMP = true; MetaPlan.writeEmbeddedIPTC = true; MetaPlan.writeSidecar = true
        let tIn = MetaPlan.targets([p("twin.DNG"), p("solo.DNG")])
        MetaPlan.writeEmbeddedXMP = false; MetaPlan.writeEmbeddedIPTC = false
        let tOff = MetaPlan.targets([p("twin.DNG"), p("solo.DNG")])
        let tOffXMP = tOff.allSatisfyCompat { MetaPlan.places(for: $0).xmp }
        let tNefWrite = MetaPlan.targets([p("twin.NEF")]).map { $0.file }
        let tJpgWrite = MetaPlan.targets([p("twin.JPG")]).map { $0.file }
        MetaPlan.writeEmbeddedXMP = keepXMP; MetaPlan.writeEmbeddedIPTC = keepIPTC; MetaPlan.writeSidecar = keepSide
        // alpha.131 (user): a DNG beside a NEF of its name: inside only; a DNG with no camera RAW beside it owns its sidecar.
        let dngWant = [p("twin.DNG"), p("solo.DNG"), p("solo.xmp")]
        let dngOK: ([MetaTarget]) -> Bool = { t in
            t.map { $0.file } == dngWant
                && t[0].kind == .embeddedRaw && t[1].kind == .embeddedRaw && t[2].kind == .sidecarExisting }
        check("T-PHOTO-47", "DNG and JPG sidecars: a DNG beside a NEF never has one (the NEF's is not its); a DNG alone owns its own, written with it; a JPG never reads or writes one",
              tNef == p("twin.xmp") && tDng == nil && tSolo == p("solo.xmp") && tJpg == nil
                && tAssoc["twin.NEF"] == "twin.xmp" && tAssoc["twin.JPG"] == nil && tAssoc["twin.DNG"] == nil && tAssoc["solo.DNG"] == "solo.xmp"
                && tCopy == [p("twin.DNG")] && dngOK(tIn) && dngOK(tOff) && tOffXMP && tNefWrite == [p("twin.xmp")] && tJpgWrite == [p("twin.JPG")],
              "nef=\(tNef == nil ? "-" : "xmp") dng=\(tDng == nil ? "-" : "xmp") solo=\(tSolo == nil ? "-" : "xmp") jpg=\(tJpg == nil ? "-" : "xmp") "
                + "assoc=\(tAssoc) copy=\(tCopy.count) in=\(tIn.map { Paths.lastComponent($0.file) }) off=\(tOff.count) offXMP=\(tOffXMP) nef=\(tNefWrite.count) jpg=\(tJpgWrite)",
              safety: true)

        // 12 Reading never changed the files.
        check("T-PHOTO-12", "reading metadata left the JPEG byte-for-byte unchanged", before != nil && fingerprint(jpg) == before, safety: true)

        // 13 ExifTool (optional)
        report.add("ExifTool: \(ExifTool.path ?? "not available")\(ExifTool.isBundled ? " (bundled)" : "")")
        if ExifTool.path != nil {
            let r = ExifTool.allMetadata(of: jpg)
            check("T-PHOTO-13", "ExifTool reads the test JPEG", r.error == nil && r.lines.contains { $0.contains("FindTestCam") },
                  r.error ?? "\(r.lines.count) lines")
            check("T-PHOTO-14", "ExifTool left the JPEG byte-for-byte unchanged", fingerprint(jpg) == before, safety: true)
            let sum = ExifTool.summary(of: jpg)
            var srows: [String: String] = [:]
            for sec in sum.sections { for (k, v) in sec.rows { srows[k] = v } }
            check("T-PHOTO-16", "ExifTool summary (used for RAW formats macOS can't read)",
                  srows["Make"] == "FindTestCam" && srows["Aperture"] == "f/2.8" && srows["Shutter speed"] == "1/250 s" && srows["ISO"] == "400",
                  sum.error ?? "\(srows)")
            check("T-PHOTO-17", "ExifTool summary left the JPEG byte-for-byte unchanged", fingerprint(jpg) == before, safety: true)
            let bf = PhotoFactsReader.readBatchExifTool([jpg, p("wrapped.NEF")])
            check("T-PHOTO-23", "ExifTool batch facts (used for RAW macOS can't read)", bf[jpg]?.camera == "FindTestCam Model T1", "\(bf)")
            // 24-30 (0.12) Ratings and metadata written with the real ExifTool, the way Find writes them:
            // copy, write the copy, verify (values + identical picture data), swap. Scratch files only.
            let platform = DarwinPlatform()
            platform.trashOverride = p("Trash")   // previous versions go here, not into your Trash
            // 0.18.5: tested with RAW written inside and the default (fingerprint) mode, whatever you set.
            // 0.18.6: all three places (sidecar, embedded XMP, embedded IPTC), whatever you set.
            let saved = (MetaPlan.writeSidecar, MetaPlan.writeEmbeddedXMP, MetaPlan.writeEmbeddedIPTC, MetaPlan.writeMode)
            let saved2 = (MetaPlan.inPlaceExifToolCheck, MetaPlan.nativeRead, MetaPlan.nativeSidecar, MetaPlan.nativeExifToolDoubleCheck, MetaPlan.inPlace)
            MetaPlan.writeSidecar = true
            MetaPlan.writeEmbeddedXMP = true
            MetaPlan.writeEmbeddedIPTC = true
            MetaPlan.writeMode = .fingerprint
            // 0.18.11: the same settings every time, whatever Settings say (the native path is tested on).
            MetaPlan.inPlaceExifToolCheck = true
            MetaPlan.nativeRead = true
            MetaPlan.nativeSidecar = true
            MetaPlan.nativeExifToolDoubleCheck = false
            // 0.18.11.1: the normal (rewrite) path first, whatever Settings say (PhotoLab: T-PHOTO-28 checks that
            // no previous version goes to the Trash). T-PHOTO-32/33 turn the in-place change on.
            MetaPlan.inPlace = false
            defer {
                (MetaPlan.writeSidecar, MetaPlan.writeEmbeddedXMP, MetaPlan.writeEmbeddedIPTC, MetaPlan.writeMode) = saved
                (MetaPlan.inPlaceExifToolCheck, MetaPlan.nativeRead, MetaPlan.nativeSidecar, MetaPlan.nativeExifToolDoubleCheck, MetaPlan.inPlace) = saved2
            }
            let ops = FileOperations(platform: platform)
            let tool = ExifToolMetadata()
            ops.metadataTool = tool
            // 0.18.3: the test's own notes folder inside its scratch folder. The shared one may hold notes
            // of a Find that is running at the same time (e.g. while you build), which made T-PHOTO-30
            // count them as left behind.
            ops.journal = OperationJournal(files: AppFiles(supportDir: p("notes"), cachesDir: files.cachesDir, logsDir: files.logsDir))
            // 57 PhotoLab: ingest - folder and names from variables, shots kept together, "ingested before"
            // skipped, a taken name gives the whole shot "_1", the card left as it was.
            do {
                let card = p("card/DCIM/100TEST"), dst = p("ingest-dest")
                try? ops.ensureFolders(card)
                try? ops.ensureFolders(dst)
                files.writeData(jpeg, to: Paths.join(card, "DSC_0001.JPG"))
                _ = files.writeText("<x:xmpmeta xmlns:x='adobe:ns:meta/'/>", to: Paths.join(card, "DSC_0001.XMP"))
                files.writeData(jpeg, to: Paths.join(card, "DSC_0002.JPG"))
                var ist = IngestSettings()
                ist.source = p("card/DCIM")
                ist.destination = dst
                ist.folderTemplate = "{folder}_{seqn}"
                ist.runSeqText = "07"
                ist.renameTemplate = "{datesort}_{seqn}"
                ist.shotSeqText = "001"
                let ij = IngestJournal(files: AppFiles(supportDir: p("ijournal"), cachesDir: files.cachesDir, logsDir: files.logsDir))
                let shotsI = IngestPlan.shots(IngestEngine.scan(ist.source), onlyPictures: false)
                let prims = shotsI.map { $0.primary.path }
                let recsI = tool.read(MetaTemplate.extraTags([ist.folderTemplate, ist.renameTemplate]), files: prims)
                let r1 = IngestEngine(settings: ist, ops: ops, journal: ij).run(shots: shotsI, cardID: "TESTCARD", records: recsI)
                let land = Paths.join(dst, "100TEST_07")
                let ok1 = r1.copied == 2 && Sys.exists(Paths.join(land, "20261121_001.JPG")) && Sys.exists(Paths.join(land, "20261121_001.XMP"))
                    && Sys.exists(Paths.join(land, "20261121_002.JPG")) && r1.nextShotSeq == "003" && r1.nextRunSeq == "08"
                let r2 = IngestEngine(settings: ist, ops: ops, journal: ij).run(shots: shotsI, cardID: "TESTCARD", records: recsI)
                ist.skipIngested = false
                let r3 = IngestEngine(settings: ist, ops: ops, journal: ij).run(shots: shotsI, cardID: "TESTCARD", records: recsI)
                let ok3 = r3.copied == 2 && Sys.exists(Paths.join(land, "20261121_001_1.JPG")) && Sys.exists(Paths.join(land, "20261121_001_1.XMP"))
                let cardLeft = IngestEngine.scan(ist.source).count == 3
                check("T-PHOTO-57", "ingest: folder/names from variables, RAW+sidecar together, ingested-before skipped, taken name -> _1, card untouched",
                      ok1 && r2.copied == 0 && r2.skipped == 2 && ok3 && cardLeft && r1.failures.isEmpty,
                      "r1 \(r1.copied) \(r1.nextRunSeq) \(r1.nextShotSeq) \(r1.failures) r2 \(r2.copied)/\(r2.skipped) r3 \(r3.copied) card \(cardLeft) "
                        + ((try? FileManager.default.contentsOfDirectory(atPath: land))?.sorted().joined(separator: ",") ?? "-"))
            }
            // 58 PhotoLab: erase the card only after a run where everything worked.
            do {
                let card2 = p("card2/DCIM/100ER"), card3 = p("card3/DCIM/100BAD"), dst2 = p("ingest-dest2")
                try? ops.ensureFolders(card2)
                try? ops.ensureFolders(card3)
                try? ops.ensureFolders(dst2)
                files.writeData(jpeg, to: Paths.join(card2, "E_0001.JPG"))
                _ = files.writeText("<x:xmpmeta xmlns:x='adobe:ns:meta/'/>", to: Paths.join(card2, "E_0001.XMP"))
                files.writeData(jpeg, to: Paths.join(card3, "B_0001.JPG"))
                // A FILE where card3's folder must go: that ingest fails, so card3 must not be erased.
                _ = files.writeText("in the way", to: Paths.join(dst2, "100BAD"))
                var es = IngestSettings()
                es.destination = dst2
                es.folderTemplate = "{folder}"
                es.eraseCard = true
                es.skipIngested = false
                let ej = IngestJournal(files: AppFiles(supportDir: p("ijournal2"), cachesDir: files.cachesDir, logsDir: files.logsDir))
                es.source = p("card2/DCIM")
                let rOK = IngestEngine(settings: es, ops: ops, journal: ej).run(shots: IngestPlan.shots(IngestEngine.scan(es.source), onlyPictures: false), cardID: "C2", records: [:])
                let erasedOK = IngestEngine.scan(es.source).isEmpty && Sys.exists(Paths.join(dst2, "100ER/E_0001.JPG"))
                    && Sys.exists(Paths.join(dst2, "100ER/E_0001.XMP")) && rOK.erased == 2
                es.source = p("card3/DCIM")
                let rBad = IngestEngine(settings: es, ops: ops, journal: ej).run(shots: IngestPlan.shots(IngestEngine.scan(es.source), onlyPictures: false), cardID: "C3", records: [:])
                let keptBad = IngestEngine.scan(es.source).count == 1 && rBad.erased == 0 && rBad.eraseNote.contains("NOT erased")
                // And the erase itself refuses a file that is not the one copied.
                let other = Paths.join(card3, "B_0001.JPG")
                var e0: Int32 = 0
                let sz = Sys.lstatInfo(other, &e0)?.size ?? 0
                let refused = ops.eraseIngested([(other, sz + 1, 0, [other])]).done.isEmpty && Sys.exists(other)
                check("T-PHOTO-58", "erase after ingest: only after a run where everything was copied; a failed run leaves the card as it is; a changed file is never erased",
                      erasedOK && keptBad && refused,
                      "ok \(erasedOK) (\(rOK.erased), \(rOK.eraseNote)) bad \(keptBad) (\(rBad.eraseNote)) refused \(refused)", safety: true)
                // Review #7 (alpha.123): a metadata template that could not be written at all (no ExifTool):
                // a problem, so the card is not erased.
                let card4 = p("card4/DCIM/100NT"), dst4 = p("ingest-dest4")
                try? ops.ensureFolders(card4)
                try? ops.ensureFolders(dst4)
                files.writeData(jpeg, to: Paths.join(card4, "N_0001.JPG"))
                var ns = es
                ns.destination = dst4
                ns.source = p("card4/DCIM")
                var tv = IngestSettings.TemplateValues()
                tv.ticked = [.caption]
                tv.values[.caption] = "self-test"
                ns.template = tv
                let noTool = FileOperations(platform: platform)       // no metadataTool
                let rNT = IngestEngine(settings: ns, ops: noTool, journal: ej).run(shots: IngestPlan.shots(IngestEngine.scan(ns.source), onlyPictures: false), cardID: "C4", records: [:])
                let keptNT = IngestEngine.scan(ns.source).count == 1 && rNT.erased == 0 && rNT.metadataProblems > 0 && rNT.eraseNote.contains("NOT erased")
                check("T-PHOTO-110", "erase after ingest: not when the metadata template could not be written at all (no ExifTool)",
                      keptNT, "erased \(rNT.erased) problems \(rNT.metadataProblems) \(rNT.eraseNote)", safety: true)
            }
            let rate = p("rate.jpg")
            files.writeData(jpeg, to: rate)
            try? platform.setTagNames(rate, ["Red"])
            let nefBefore = fingerprint(p("wrapped.NEF"))
            let nefHashBefore = tool.imageHashes([p("wrapped.NEF")])[p("wrapped.NEF")]
            let hashBefore = tool.imageHashes([rate])[rate]
            var c = MetaChange()
            c.rating = 3
            c.set[.caption] = "Find self-test caption \u{00E9}"
            c.set[.keywords] = "one, two"
            let wr = ops.writeMetadata([rate, p("wrapped.NEF")], change: c)
            check("T-PHOTO-24", "rating, caption and keywords written to all 3 places (JPEG: XMP + IPTC inside; RAW: inside + new sidecar)",
                  wr.done.count == 3 && wr.failed.isEmpty, wr.summaryLines.joined(separator: " | "))
            let back = tool.read(MetaPlan.readTags(for: MetaTarget(image: "", file: "", kind: .embedded(iptc: true))), files: [rate])[rate] ?? [:]
            let native = PhotoFactsReader.readNative(path: rate).facts.rating
            check("T-PHOTO-25", "read back as Photo Mechanic reads them (XMP rating; XMP and IPTC caption and keywords; macOS sees the rating)",
                  MetaPlan.verify(c, readBack: back, target: MetaTarget(image: rate, file: rate, kind: .embedded(iptc: true))) == nil && native == 3,
                  "\(back) native=\(String(describing: native))")
            check("T-PHOTO-26", "the picture data is bit-for-bit unchanged after writing metadata",
                  hashBefore != nil && tool.imageHashes([rate])[rate] == hashBefore, safety: true)
            // alpha.90: a picture Photo Mechanic has marked (its Prefs field) keeps that field in step - by
            // ExifTool and by PhotoLab's own writer; a picture without one gets none. Label = the class name.
            let pmj = p("pm.jpg"), plain = p("plain.jpg")
            // The JPEG with Photo Mechanic's fields already inside (an XMP APP1 segment after SOI), as PM leaves it.
            var pmData = Data()
            if let pkt = XMPEditor.edit(nil, [(XMPEditor.pmPrefs, ["1:3:2:000123"]), (XMPEditor.colorClass, ["3"])]), jpeg.count > 2 {
                let body = Data("http://ns.adobe.com/xap/1.0/".utf8) + Data([0]) + pkt
                let len = body.count + 2
                pmData = jpeg.prefix(2) + Data([0xFF, 0xE1, UInt8(len >> 8), UInt8(len & 0xFF)]) + body + jpeg.dropFirst(2)
            }
            files.writeData(pmData, to: pmj)
            files.writeData(jpeg, to: plain)
            let pmTags = ["-" + PMPrefs.key + "#", "-XMP-xmp:Label", "-XMP-photomech:ColorClass", "-XMP-xmp:Rating"]
            let setupBack = MetaPlan.values((tool.read(pmTags, files: [pmj])[pmj] ?? [:])[PMPrefs.key])
            let pmDiag = "setup \(pmData.count) bytes, Prefs read back \(setupBack)"
            let wasInPlace = MetaPlan.inPlace
            var pmResults: [String] = []
            for (k, native) in [(0, false), (1, true)] {
                MetaPlan.inPlace = native
                var pc = MetaChange()
                pc.colorClass = k == 0 ? 5 : 2
                if k == 1 { pc.rating = 4 }
                let pr = ops.writeMetadata([pmj] + (k == 0 ? [plain] : []), change: pc)
                let rb = tool.read(pmTags, files: [pmj, plain])
                let got = rb[pmj] ?? [:], gotPlain = rb[plain] ?? [:]
                let want = k == 0 ? "1:5:2:000123" : "1:2:4:000123"
                let ok = pr.failed.isEmpty && MetaPlan.values(got[PMPrefs.key]).first == want
                    && MetaPlan.values(got["XMP-xmp:Label"]).first == (k == 0 ? "Purple" : "Yellow")
                    && (k == 1 || (gotPlain[PMPrefs.key] == nil && MetaPlan.values(gotPlain["XMP-xmp:Label"]).first == "Purple"))
                pmResults.append("\(native ? "own" : "ExifTool") \(ok ? "ok" : "BAD") prefs=\(MetaPlan.values(got[PMPrefs.key])) label=\(MetaPlan.values(got["XMP-xmp:Label"])) plain=\(MetaPlan.values(gotPlain[PMPrefs.key])) \(pr.summaryLines.joined(separator: " "))")
            }
            MetaPlan.inPlace = wasInPlace
            check("T-PHOTO-104", "a Photo Mechanic picture: class (and rating) also changed in its Prefs field, tag and frame kept, Label = class name - ExifTool and PhotoLab's own writer; none added to a picture without one",
                  !pmResults.isEmpty && pmResults.allSatisfyCompat { $0.contains(" ok ") }, Ascii.clean(pmDiag + " | " + pmResults.joined(separator: " | ")))
            // alpha.60 (user): a PSD's metadata is written; its picture and other resources are proven unchanged.
            let psd = p("layered.psd"), psb = p("large.psb")
            // alpha.64: EXIF laid out as another program writes it (values before the IFD, padding after) -
            // ExifTool re-serializes it when writing XMP/IPTC to a PSD, as with Photoshop's own files.
            let psExif: [UInt8] = [0x4d, 0x4d, 0, 0x2a, 0, 0, 0, 16, 0x4e, 0x69, 0x6b, 0x6f, 0x6e, 0, 0, 0,
                                   0, 1, 0x01, 0x0f, 0, 2, 0, 0, 0, 6, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
            let psdData = PSDImageCheck.sample(xmp: "<?xpacket begin='' id='W5M0MpCehiHzreSzNTczkc9d'?><x:xmpmeta xmlns:x='adobe:ns:meta/'></x:xmpmeta><?xpacket end='w'?>", pixel: 0x40, exif: psExif)
            files.writeData(psdData, to: psd)
            var psbData = psdData; psbData[5] = 2
            files.writeData(psbData, to: psb)
            var pc = MetaChange()
            pc.rating = 4
            pc.set[.headline] = "PSD self-test headline"
            let pw = ops.writeMetadata([psd, psb], change: pc)
            let pback = tool.read(MetaPlan.readTags(for: MetaTarget(image: "", file: "", kind: .embedded(iptc: true))), files: [psd])[psd] ?? [:]
            let pnow = (try? Data(contentsOf: URL(fileURLWithPath: psd))) ?? Data()
            check("T-PHOTO-91", "PSD (with Photoshop-style EXIF): rating and headline written inside (XMP + IPTC), picture and colour profile unchanged; a PSB is left alone",
                  pw.done.count == 1 && MetaPlan.verify(pc, readBack: pback, target: MetaTarget(image: psd, file: psd, kind: .embedded(iptc: true))) == nil
                    && PSDImageCheck.samePicture(psdData, pnow) == true && pnow != psdData
                    && ((try? Data(contentsOf: URL(fileURLWithPath: psb))) ?? Data()) == psbData,
                  pw.summaryLines.joined(separator: " | ") + " \(pback)", safety: true)
            // alpha.73: Rotate Right then Left - the orientation is written (EXIF + XMP inside the JPEG), the
            // picture data stays bit-for-bit the same, and Left brings it back.
            let oTags = ["-XMP-tiff:Orientation#", "-EXIF:Orientation#"]
            let o0 = MetaPlan.orientation(in: tool.read(oTags, files: [rate])[rate] ?? [:])
            var rc = MetaChange(); rc.rotate = 1
            let rw = ops.writeMetadata([rate], change: rc)
            let o1rec = tool.read(oTags, files: [rate])[rate] ?? [:]
            var lc = MetaChange(); lc.rotate = -1
            let lw = ops.writeMetadata([rate], change: lc)
            let o2 = MetaPlan.orientation(in: tool.read(oTags, files: [rate])[rate] ?? [:])
            check("T-PHOTO-92", "Rotate Right writes the next orientation (EXIF and XMP), Rotate Left turns it back; the picture data is unchanged",
                  rw.done.count == 1 && lw.done.count == 1 && MetaPlan.currentOrientation(o1rec["IFD0:Orientation"]) == MetaPlan.rotated(o0, 1)
                    && MetaPlan.currentOrientation(o1rec["XMP-tiff:Orientation"]) == MetaPlan.rotated(o0, 1) && o2 == o0
                    && MetaPlan.rotated(1, 1) == 6 && MetaPlan.rotated(6, -1) == 1 && MetaPlan.rotated(8, 1) == 1 && MetaPlan.rotated(2, 1) == 7
                    && XMPOrientation.read("<x tiff:Orientation=\"8\"/>") == 8 && XMPOrientation.read("<tiff:Orientation>3</tiff:Orientation>") == 3
                    && tool.imageHashes([rate])[rate] == hashBefore,
                  "\(o0) \(o1rec) \(o2) " + (rw.summaryLines + lw.summaryLines).joined(separator: " | "), safety: true)
            check("T-PHOTO-27", "Finder tag kept", platform.tagNames(rate).contains("Red"), "\(platform.tagNames(rate))")
            // 0.18: the RAW's own IPTC/XMP is written (not its picture data); no new sidecar; the previous
            // version kept (in the test's own Trash folder, as it would be in yours).
            let nefNow = tool.read(["-XMP-xmp:Rating", "-IPTC:Caption-Abstract"], files: [p("wrapped.NEF")])[p("wrapped.NEF")] ?? [:]
            let nefHashAfter = tool.imageHashes([p("wrapped.NEF")])[p("wrapped.NEF")]
            let kept = files.list(p("Trash")).filter { $0.hasPrefix("wrapped (before metadata edit)") }
            let keptSame = kept.first.map { fingerprint(Paths.join(p("Trash"), $0)) == nefBefore } ?? false
            let side = tool.read(["-XMP-xmp:Rating", "-XMP-dc:Description"], files: [p("wrapped.xmp")])[p("wrapped.xmp")] ?? [:]
            _ = keptSame
            check("T-PHOTO-28", "RAW: values written inside and into its new sidecar, picture data unchanged, no previous version in the Trash (PhotoLab S4)",
                  MetaPlan.currentRating(in: nefNow) == 3 && (nefHashBefore == nil || nefHashAfter == nefHashBefore)
                    && kept.isEmpty && MetaPlan.currentRating(in: side) == 3 && MetaPlan.current(.caption, in: side) == "Find self-test caption \u{00E9}",
                  "rating=\(MetaPlan.currentRating(in: nefNow)) hash \(nefHashBefore ?? "none") -> \(nefHashAfter ?? "none") kept=\(kept) sidecar=\(side)",
                  safety: true)
            report.add("INFO RAW embedded IPTC caption: " + Ascii.clean(String(describing: nefNow["IPTC:Caption-Abstract"] ?? "(none - this RAW type has no IPTC, or it was skipped)")))
            if let u = wr.undo { _ = try? ops.undo(u) }
            let undone = tool.read(["-XMP-xmp:Rating", "-XMP-dc:Description"], files: [rate])[rate] ?? [:]
            let nefUndone = tool.read(["-XMP-xmp:Rating", "-XMP-dc:Description"], files: [p("wrapped.NEF")])[p("wrapped.NEF")] ?? [:]
            check("T-PHOTO-29", "Undo puts the old values back (JPEG and RAW)",
                  MetaPlan.currentRating(in: undone) == 0 && MetaPlan.current(.caption, in: undone).isEmpty
                    && MetaPlan.currentRating(in: nefUndone) == 0 && MetaPlan.current(.caption, in: nefUndone).isEmpty,
                  "\(undone) \(nefUndone)")
            let hiddenLeft = files.list(root).filter { $0.hasPrefix(".find-") || $0.contains("_exiftool_tmp") }
            check("T-PHOTO-30", "no working copies or notes left behind", hiddenLeft.isEmpty && (ops.journal?.pendingCount ?? 0) == 0,
                  "hidden=\(hiddenLeft) notes=\(ops.journal?.pendingCount ?? 0)", safety: true)
            // 0.18.6: the kept-running ExifTool answered (no ExifTool started per command), and a caption with
            // a line break arrives exactly as typed (it is sent as a C string to the running ExifTool).
            var ml = MetaChange()
            ml.set[.caption] = "Line one\nLine two \u{00E9}"
            let mlr = ops.writeMetadata([rate], change: ml)
            check("T-PHOTO-31", "kept-running ExifTool used, multi-line caption written exactly and checked",
                  mlr.done.count == 1 && mlr.failed.isEmpty && ExifToolPool.shared.served > 0,
                  "served=\(ExifToolPool.shared.served) " + mlr.summaryLines.joined(separator: " | "))
            if let u = mlr.undo { _ = try? ops.undo(u) }
            // alpha.102: PhotoLab's own reader reads pieces (pread), byte for byte what is in the file - across
            // the 64 KB piece boundaries and at the end - and says when a range is outside the file
            do {
                _ = DarwinPlatform()
                var bytes = [UInt8](repeating: 0, count: 200_003)
                for i in 0..<bytes.count { bytes[i] = UInt8((i * 7 + i / 300) & 0xFF) }
                let bf = p("pieces.bin")
                _ = files.writeData(Data(bytes), to: bf)
                var ok = FileBytes.source != nil
                if let fb = FileBytes(path: bf) {
                    ok = ok && fb.size == bytes.count
                    for r in [0..<10, 65_530..<65_545, 131_000..<140_000, 199_990..<200_003, 0..<200_003] {
                        ok = ok && fb.read(r) == Array(bytes[r])
                    }
                    ok = ok && fb.byte(65_536) == bytes[65_536] && fb.byte(200_002) == bytes[200_002] && !fb.failed
                    _ = fb.read(199_999..<200_010)
                    ok = ok && fb.failed
                } else { ok = false }
                check("T-PHOTO-109", "metadata reader reads only pieces, byte for byte (piece boundaries, end of file)", ok, "", safety: true)
            }
            // alpha.94: groups written side by side - 14 pictures (three groups at once and a fourth), every one
            // written once and checked, progress counted 1, 2 ... 14 in order, nothing left behind.
            do {
                let many = p("many")
                _ = files.makeDir(many)
                let bytes = FileManager.default.contents(atPath: rate) ?? Data()
                let pics = (1...14).map { Paths.join(many, String(format: "m%02d.jpg", $0)) }
                for f in pics { _ = files.writeData(bytes, to: f) }
                var mc = MetaChange()
                mc.rating = 4
                var seen: [Int] = []
                let seenLock = NSLock()
                let mr = ops.writeMetadata(pics.map { ($0, mc) }, progress: { n, _ in seenLock.lock(); seen.append(n); seenLock.unlock() })
                let back = tool.read(["-XMP-xmp:Rating"], files: pics)
                let left = files.list(many).filter { $0.hasPrefix(".") }
                check("T-PHOTO-105", "metadata groups side by side: 14 pictures written once each, checked, progress in order, nothing left",
                      mr.done.count == 14 && mr.failed.isEmpty && Set(mr.done.map { $0.to }).count == 14 && seen == Array(1...14)
                        && pics.allSatisfy { MetaPlan.currentRating(in: back[$0] ?? [:]) == 4 } && left.isEmpty
                        && (mr.undo.map { u -> Bool in if case .metadata(let l) = u { return l.count == 14 }; return false } ?? false),
                      "done \(mr.done.count) seen \(seen) left \(left) " + mr.summaryLines.joined(separator: " | "), safety: true)
            }
            // alpha.97: Adjust Camera Dates and Times with the real ExifTool - moved by 1 h 30 min (Exif read back),
            // the creation date set to the new time, the picture unchanged; Undo puts the time back; then
            // every picture set to one time; nothing left behind.
            do {
                let dt = p("dates.jpg")
                files.writeData(jpeg, to: dt)
                let h0 = tool.imageHashes([dt])[dt]
                let ar = ops.adjustCaptureTimes([dt], .shift(CaptureTimes.seconds(days: 0, hours: 1, minutes: 30, seconds: 0)), setCreationDate: true)
                let t1 = CaptureTimes.stamp((tool.read(CaptureTimes.readArgs, files: [dt])[dt] ?? [:])["ExifIFD:DateTimeOriginal"])?.text ?? "-"
                var dc = DateComponents()
                dc.year = 2026; dc.month = 11; dc.day = 21; dc.hour = 12; dc.minute = 0; dc.second = 0
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = TimeZone.current
                let want = cal.date(from: dc)?.timeIntervalSince1970 ?? 0
                let created = FileOperations.creationDate(dt) ?? -1
                if let u = ar.undo { _ = try? ops.undo(u) }
                let t2 = CaptureTimes.stamp((tool.read(CaptureTimes.readArgs, files: [dt])[dt] ?? [:])["ExifIFD:DateTimeOriginal"])?.text ?? "-"
                let sr = ops.adjustCaptureTimes([dt], .setAll(CaptureStamp.parse("2025:01:02 03:04:05") ?? CaptureStamp()), setCreationDate: false)
                let t3 = CaptureTimes.stamp((tool.read(CaptureTimes.readArgs, files: [dt])[dt] ?? [:])["ExifIFD:DateTimeOriginal"])?.text ?? "-"
                let h1 = tool.imageHashes([dt])[dt]
                let left = files.list(root).filter { $0.hasPrefix(".find-") }
                check("T-PHOTO-106", "Adjust Camera Dates and Times: Exif time moved and read back, creation date set, picture unchanged; Undo puts it back; all set to one time; nothing left",
                      ar.done.count == 1 && ar.failed.isEmpty && t1 == "2026:11:21 12:00:00" && abs(created - want) < 2 && t2 == "2026:11:21 10:30:00"
                        && sr.done.count == 1 && t3 == "2025:01:02 03:04:05" && h0 != nil && h1 == h0 && left.isEmpty && (ops.journal?.pendingCount ?? 0) == 0,
                      "t1 \(t1) created \(created - want) t2 \(t2) t3 \(t3) left \(left) " + (ar.summaryLines + sr.summaryLines).joined(separator: " | "), safety: true)
            }
            // alpha.97: Delete Metadata with the real ExifTool - Exif, IPTC and XMP out of a JPEG (read back: none
            // left), the picture unchanged, nothing left behind; no Undo offered.
            do {
                let st = p("strip.jpg")
                files.writeData(jpeg, to: st)
                var sc = MetaChange()
                sc.rating = 2
                _ = ops.writeMetadata([st], change: sc)          // XMP to take out too
                let h0 = tool.imageHashes([st])[st]
                let before = tool.read(["-EXIF:all", "-IPTC:all", "-XMP:all"], files: [st])[st] ?? [:]
                let had = before.keys.contains { $0.hasPrefix("ExifIFD:") } && before.keys.contains { $0.hasPrefix("IPTC:") } && before.keys.contains { $0.hasPrefix("XMP") }
                let dr = ops.deleteMetadata([st], StripChoice())
                let after = tool.read(["-EXIF:all", "-IPTC:all", "-XMP:all"], files: [st])[st] ?? [:]
                let still = after.keys.filter { $0 != "SourceFile" }.sorted()
                let left = files.list(root).filter { $0.hasPrefix(".find-") }
                check("T-PHOTO-107", "Delete Metadata: Exif, IPTC and XMP taken out of a JPEG and read back gone, picture unchanged, nothing left",
                      had && dr.done.count == 1 && dr.failed.isEmpty && still.isEmpty && h0 != nil && tool.imageHashes([st])[st] == h0
                        && dr.undo == nil && left.isEmpty,
                      "had \(had) still \(still) left \(left) " + dr.summaryLines.joined(separator: " | "), safety: true)
            }
            // alpha.99: both tools follow Settings. (a) In place: a TIFF-type RAW's Exif time rewritten where it is
            // (same file, same size, only those bytes), checked by ExifTool; Undo the same way. (b) RAW metadata
            // to sidecars only: the RAW untouched, a new sidecar (PhotoLab's own writer) with exif:DateTimeOriginal;
            // Undo sends it to the Trash. (c) Fast write mode: Delete Metadata on a JPEG; the RAW skipped.
            do {
                let keep = (MetaPlan.inPlace, MetaPlan.inPlaceExifToolCheck, MetaPlan.writeEmbeddedXMP, MetaPlan.writeEmbeddedIPTC, MetaPlan.writeMode)
                defer { (MetaPlan.inPlace, MetaPlan.inPlaceExifToolCheck, MetaPlan.writeEmbeddedXMP, MetaPlan.writeEmbeddedIPTC, MetaPlan.writeMode) = keep }
                let rawData = rawWithDate("2026:11:21 10:30:00", tail: jpeg)
                let r1 = p("inplace.NEF")
                files.writeData(rawData, to: r1)
                var e: Int32 = 0
                let ino0 = Sys.statInfo(r1, &e)?.inode
                MetaPlan.inPlace = true
                MetaPlan.inPlaceExifToolCheck = true
                let a1 = ops.adjustCaptureTimes([r1], .shift(3600), setCreationDate: false)
                let t1 = CaptureTimes.stamp((tool.read(CaptureTimes.readArgs, files: [r1])[r1] ?? [:])["ExifIFD:DateTimeOriginal"])?.text ?? "-"
                let sameFile = Sys.statInfo(r1, &e)?.inode == ino0 && Sys.statInfo(r1, &e)?.size == Int64(rawData.count)
                let now = fingerprint(r1) ?? Data()
                let onlyDate = now.count == rawData.count && now.prefix(56) == rawData.prefix(56) && now.suffix(from: 76) == rawData.suffix(from: 76)
                if let u = a1.undo { _ = try? ops.undo(u) }
                let back1 = fingerprint(r1) == rawData
                MetaPlan.inPlace = false
                MetaPlan.writeEmbeddedXMP = false
                MetaPlan.writeEmbeddedIPTC = false
                let r2 = p("sideonly.NEF"), s2 = p("sideonly.xmp")
                files.writeData(rawData, to: r2)
                let a2 = ops.adjustCaptureTimes([r2], .shift(-7200), setCreationDate: false)
                let t2 = CaptureTimes.stamp((tool.read(["-XMP-exif:DateTimeOriginal"], files: [s2])[s2] ?? [:])["XMP-exif:DateTimeOriginal"])?.text ?? "-"
                let rawUntouched = fingerprint(r2) == rawData
                if let u = a2.undo { _ = try? ops.undo(u) }
                let sideGone = !Sys.exists(s2)
                MetaPlan.writeMode = .fast
                let fj = p("fast.jpg")
                files.writeData(jpeg, to: fj)
                let d3 = ops.deleteMetadata([fj, r2], StripChoice())
                let left3 = (tool.read(["-EXIF:all", "-IPTC:all"], files: [fj])[fj] ?? [:]).keys.filter { $0 != "SourceFile" }
                let rawSkipped = d3.skipped.contains { $0.hasPrefix("sideonly.NEF") } && fingerprint(r2) == rawData
                let left = files.list(root).filter { $0.hasPrefix(".find-") }
                check("T-PHOTO-108", "the tools follow Settings: Exif time in place (same file, only its bytes) and back; RAW to sidecars only - RAW untouched, new sidecar, Undo to the Trash; fast mode delete, RAW skipped",
                      a1.done.count == 1 && t1 == "2026:11:21 11:30:00" && sameFile && onlyDate && back1
                        && a2.done.count == 1 && t2 == "2026:11:21 08:30:00" && rawUntouched && sideGone
                        && d3.done.count == 1 && left3.isEmpty && rawSkipped && left.isEmpty && (ops.journal?.pendingCount ?? 0) == 0,
                      "a1 \(t1) same \(sameFile) only \(onlyDate) back \(back1) a2 \(t2) raw \(rawUntouched) gone \(sideGone) d3 \(left3) skipped \(rawSkipped) left \(left) "
                        + (a1.summaryLines + a2.summaryLines + d3.summaryLines).joined(separator: " | "), safety: true)
            }
            // 0.18.8: "change in place" with the real ExifTool checking: the RAW (TIFF-based) and the JPEG
            // (its XMP has room now) - values right, picture data identical, file only grown by a few KB.
            MetaPlan.inPlace = true
            let nef = p("wrapped.NEF")
            var se: Int32 = 0
            let sizeBefore = Sys.lstatInfo(nef, &se)?.size ?? 0
            let nefHash0 = tool.imageHashes([nef])[nef]
            let jpgHash0 = tool.imageHashes([rate])[rate]
            var ip = MetaChange()
            ip.rating = 2
            ip.set[.headline] = "In place \u{00FC}"
            let ipr = ops.writeMetadata([nef, rate], change: ip)
            MetaPlan.inPlace = false
            let nefHash1 = tool.imageHashes([nef])[nef]
            let jpgHash1 = tool.imageHashes([rate])[rate]
            let nb = tool.read(["-XMP-photoshop:Headline", "-XMP-xmp:Rating", "-IPTC:Headline"], files: [nef])[nef] ?? [:]
            let grown = (Sys.lstatInfo(nef, &se)?.size ?? 0) - sizeBefore
            check("T-PHOTO-32", "in place: RAW and JPEG values right, picture data identical, RAW grew by KBs only",
                  ipr.failed.isEmpty && ipr.done.count >= 2 && MetaPlan.current(.headline, in: nb) == "In place \u{00FC}" && MetaPlan.currentRating(in: nb) == 2
                    && (nefHash0 == nil || nefHash0 == nefHash1) && jpgHash0 != nil && jpgHash0 == jpgHash1 && grown < 64 * 1024,
                  "grown=\(grown) nef \(nefHash0 ?? "-")/\(nefHash1 ?? "-") jpg \(jpgHash0 ?? "-")/\(jpgHash1 ?? "-") \(nb) " + ipr.summaryLines.joined(separator: " | "),
                  safety: true)
            report.add("INFO in place: " + Ascii.clean(String(describing: nb["IPTC:Headline"] ?? "(no IPTC headline in this RAW)")))
            if let u = ipr.undo { _ = try? ops.undo(u) }
            // 0.18.11: Find's own reader and sidecar writer, and the fast in-place check, judged by the real
            // ExifTool: every value Find wrote reads back exactly in ExifTool, and Find reads what ExifTool reads.
            MetaPlan.inPlace = true
            MetaPlan.inPlaceExifToolCheck = false
            var nv = MetaChange()
            nv.rating = 4
            nv.colorClass = 5
            nv.set[.caption] = "Native \u{00E9} & <x>\nline 2"
            nv.set[.keywords] = "n1, n\u{00E8}2"
            nv.set[.contactCity] = "Lyon"
            nv.set[.lcCity] = "Paris"
            nv.set[.lsCity] = "Rome"
            nv.set[.lsCountryCode] = "ITA"
            nv.set[.dateCreated] = "2026-11-26"
            nv.set[.copyrightMarked] = "True"
            nv.set[.category] = "category"
            nv.set[.suppCategories] = "s1, s2"
            let nr = ops.writeMetadata([nef, rate], change: nv)
            MetaPlan.inPlaceExifToolCheck = true
            MetaPlan.inPlace = false
            let nSide = Sidecars.find(for: nef) ?? ""
            let nTags = MetaPlan.readTags(for: MetaTarget(image: "", file: "", kind: .embedded(iptc: true)))
            let etv = tool.read(nTags, files: [nef, rate, nSide].filter { !$0.isEmpty })
            var agree = !nSide.isEmpty
            var why = nSide.isEmpty ? " no sidecar" : ""
            for f in [nef, rate, nSide] where !f.isEmpty {
                let e = etv[f] ?? [:]
                let kind: MetaTarget.Kind = f == rate ? .embedded(iptc: true) : (f == nSide ? .sidecarExisting : .embeddedRaw)
                if let prob = MetaPlan.verify(nv, readBack: e, target: MetaTarget(image: f, file: f, kind: kind)) {
                    agree = false
                    why += " ExifTool: \(prob) in \(Paths.lastComponent(f))"
                }
                guard let n = NativeMeta.read(f) else { agree = false; why += " PhotoLab could not read \(Paths.lastComponent(f))"; continue }
                for k in nTags.map({ String($0.dropFirst()) }) {
                    let fld = MetaField.all.first { $0.xmp == k || $0.iptc == k }
                    let canon: (Any?) -> [String] = { v in MetaPlan.values(v).map { fld?.canonical($0) ?? $0 } }
                    let same = k == "XMP-photomech:ColorClass" ? MetaPlan.currentColorClass(in: e) == MetaPlan.currentColorClass(in: n) : canon(e[k]) == canon(n[k])
                    if !same { agree = false; why += " \(k) differs in \(Paths.lastComponent(f))" }
                }
            }
            check("T-PHOTO-33", "PhotoLab's own reader and writer (sidecar, fast in-place check): ExifTool reads every value exactly, and PhotoLab reads what ExifTool reads",
                  nr.failed.isEmpty && nr.done.count >= 3 && agree, Ascii.clean(why) + " " + nr.summaryLines.joined(separator: " | "), safety: true)
            if let u = nr.undo { _ = try? ops.undo(u) }
            let leftovers = files.list(root).filter { $0.hasSuffix("_original") || $0.hasSuffix(".tmp") }
            check("T-PHOTO-15", "ExifTool made no backup or temp files", leftovers.isEmpty, "\(leftovers)", safety: true)
            // alpha.51 (user): a picture that already has the colour is not written again; one that changes
            // keeps its cached thumbnail (renamed to the new size / date, not made again from the file).
            var c3 = MetaChange()
            c3.colorClass = 3
            let first = ops.writeMetadata([rate], change: c3)
            var e0: Int32 = 0
            let st1 = Sys.lstatInfo(rate, &e0)
            let again = ops.writeMetadata([rate], change: c3)
            let st2 = Sys.lstatInfo(rate, &e0)
            let tc = PreviewCache(files: files, limitBytes: 1 << 20, folder: "TestThumbs")
            if let s1 = st1 { tc.put(Data([1, 2, 3, 4]), path: rate + "|256", size: s1.size, modified: s1.modified) }
            var moved: (String, (Int64, Double), (Int64, Double))? = nil
            let keepHook = FileOperations.metadataRewritten
            FileOperations.metadataRewritten = { p, o, n in
                moved = (p, o, n)
                tc.restamp(path: p, keys: [p + "|256"], from: o, to: n)
            }
            var c4 = MetaChange()
            c4.colorClass = 4
            let changed = ops.writeMetadata([rate], change: c4)
            FileOperations.metadataRewritten = keepHook
            let st3 = Sys.lstatInfo(rate, &e0)
            let thumbFollowed = st3.map { tc.get(path: rate + "|256", size: $0.size, modified: $0.modified) != nil } ?? false
            check("T-PHOTO-64", "the same colour again is not written (file untouched); a real change keeps the cached thumbnail",
                  first.failed.isEmpty && again.done.isEmpty && again.unchanged.count == 1 && st1?.modified == st2?.modified && st1?.size == st2?.size &&
                  changed.done.count == 1 && moved?.0 == rate && thumbFollowed,
                  "again done \(again.done.count) unchanged \(again.unchanged.count) changed \(changed.done.count) moved \(moved != nil) thumb \(thumbFollowed)",
                  safety: true)
            _ = tc.clear()
        } else {
            check("T-PHOTO-13", "bundled ExifTool available", false, "not found inside PhotoLab.app and not installed")
        }
        return finish()
    }

    /// Minimal little-endian TIFF/NEF: IFD0 (orientation, SubIFDs) -> SubIFD with the JPEG.
    // MARK: PhotoLab embedded previews (ported from PhotoLab 2's thumbnail self-test)

    private func jpegOf(_ w: Int, _ h: Int) -> Data? {
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        guard let img = ctx.makeImage() else { return nil }
        return ImageMeta.jpegData(img, quality: 0.8)
    }

    private func embeddedPreviewChecks() {
        guard let big = jpegOf(2048, 1365), let mid = jpegOf(640, 427), let small = jpegOf(160, 107) else {
            check("T-PHOTO-40", "make test previews", false, "ImageIO could not make JPEGs")
            return
        }
        func le16(_ v: Int) -> [UInt8] { return [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func le32(_ v: Int) -> [UInt8] { return [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)] }
        func be32(_ v: Int) -> [UInt8] { return [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        func entry(_ tag: Int, _ type: Int, _ value: Int) -> [UInt8] { return le16(tag) + le16(type) + le32(1) + (type == 3 ? le16(value) + [0, 0] : le32(value)) }
        // Fake NEF: IFD0 (orientation 6, SubIFDs, 2048 px preview) | SubIFD 1 (160 px) | SubIFD 2 (640 px).
        let ifd0 = 8
        let sub1 = ifd0 + 2 + 4 * 12 + 4
        let sub2 = sub1 + 2 + 2 * 12 + 4
        let arr = sub2 + 2 + 2 * 12 + 4
        let pad = 1 << 20   // the big preview lies 1 MB further on: taking it would show in the bytes read
        let smallAt = arr + 8, midAt = smallAt + small.count, bigAt = midAt + mid.count + pad
        var t: [UInt8] = [0x49, 0x49, 42, 0] + le32(ifd0)
        t += le16(4) + entry(0x0112, 3, 6) + le16(0x014A) + le16(4) + le32(2) + le32(arr) + entry(0x0201, 4, bigAt) + entry(0x0202, 4, big.count) + le32(0)
        t += le16(2) + entry(0x0201, 4, smallAt) + entry(0x0202, 4, small.count) + le32(0)
        t += le16(2) + entry(0x0201, 4, midAt) + entry(0x0202, 4, mid.count) + le32(0)
        t += le32(sub1) + le32(sub2)
        var nef = Data(t)
        nef.append(small); nef.append(mid); nef.append(Data(count: pad)); nef.append(big)
        let nefPath = p("pick.NEF")
        _ = files.writeData(nef, to: nefPath)
        FileReads.forget([nefPath])
        if let r = FileReads.reader(nefPath) {
            let img = CameraPreviews.thumbnail(r, ext: "nef", maxPixels: 256).image
            let okSize = img.map { $0.height == 256 && abs($0.width - 171) <= 1 } ?? false
            check("T-PHOTO-40", "RAW thumbnail from the smallest preview that is big enough (640 px, not the 2048 px one), upright",
                  okSize && r.bytes < 512 << 10, img.map { "\($0.width)x\($0.height), \(r.reads) reads, \(r.bytes / 1024) KB" } ?? "none")
            let before = r.reads
            _ = CameraPreviews.thumbnail(r, ext: "nef", maxPixels: 256)
            check("T-PHOTO-41", "second look at the same file reads nothing more (shared reader)", r.reads == before, "\(r.reads - before) more reads")
        } else {
            check("T-PHOTO-40", "open test NEF", false, nefPath)
        }
        // Camera JPEG with an MPF preview (APP2): the preview is found without decoding the picture.
        // Layout: SOI(0) | FF E2 + length (2) | "MPF\0" (6) | MPF TIFF header (10) ... | 640 px preview | main picture.
        var mpf: [UInt8] = Array("MPF\0".utf8)
        mpf += [0x49, 0x49, 42, 0] + le32(8)
        mpf += le16(1) + le16(0xB002) + le16(7) + le32(32) + le32(8 + 2 + 12 + 4) + le32(0)
        let appLen = 2 + mpf.count + 32
        let previewOffset = 4 + appLen - 10        // from the MPF TIFF header (file offset 10)
        mpf += le32(0x030000) + le32(0) + le32(0) + le32(0)
        mpf += le32(0x010001) + le32(mid.count) + le32(previewOffset) + le32(0)
        var cam = Data([0xFF, 0xD8, 0xFF, 0xE2, UInt8(appLen >> 8), UInt8(appLen & 0xFF)])
        cam.append(contentsOf: mpf)
        cam.append(mid)
        cam.append(big.dropFirst(2))   // the main picture (its own SOI dropped: one file, one SOI)
        let camPath = p("camera.jpg")
        _ = files.writeData(cam, to: camPath)
        if let r = FileReads.reader(camPath) {
            let c = CameraPreviews.jpegPreviews(r).candidates
            check("T-PHOTO-42", "camera JPEG: MPF preview located", c.contains { $0.length == mid.count }, "\(c.map { $0.length })")
        }
        // PSD: Photoshop's thumbnail resource, without reading the 2 MB composite.
        var psd = Data(Array("8BPS".utf8))
        psd.append(contentsOf: [0, 1, 0, 0, 0, 0, 0, 0, 0, 3] as [UInt8])
        psd.append(contentsOf: be32(107)); psd.append(contentsOf: be32(160))
        psd.append(contentsOf: [0, 8, 0, 3] as [UInt8]); psd.append(contentsOf: be32(0))
        func block(_ id: Int, _ payload: [UInt8]) -> [UInt8] {
            var b: [UInt8] = Array("8BIM".utf8)
            b += [UInt8(id >> 8), UInt8(id & 0xFF), 0, 0] + be32(payload.count) + payload
            if payload.count % 2 == 1 { b.append(0) }
            return b
        }
        var res = block(1005, [UInt8](repeating: 1, count: 15))
        res += block(1036, [UInt8](repeating: 0, count: 28) + [UInt8](small))
        psd.append(contentsOf: be32(res.count)); psd.append(contentsOf: res)
        psd.append(Data(count: 2 << 20))
        let psdPath = p("layers.psd")
        _ = files.writeData(psd, to: psdPath)
        if let r = FileReads.reader(psdPath) {
            let img = CameraPreviews.thumbnail(r, ext: "psd", maxPixels: 256).image
            check("T-PHOTO-43", "PSD thumbnail from Photoshop's resource, composite not read",
                  img?.width == 160 && r.bytes < 512 << 10, "\(img.map { "\($0.width)" } ?? "none") \(r.bytes / 1024) KB")
        }
        // alpha.83: a Photoshop file's details (size, stars, label) from its header and image resources only -
        // the 9 MB picture after them is never read (PSDStandIn).
        var bigPSD = Data(Array("8BPS".utf8))
        bigPSD.append(contentsOf: [0, 1, 0, 0, 0, 0, 0, 0, 0, 3] as [UInt8])
        bigPSD.append(contentsOf: be32(1500)); bigPSD.append(contentsOf: be32(2000))
        bigPSD.append(contentsOf: [0, 8, 0, 3] as [UInt8]); bigPSD.append(contentsOf: be32(0))
        let xmp = "<?xpacket begin=\"\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?><x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" xmp:Rating=\"3\" xmp:Label=\"Red\"/></rdf:RDF></x:xmpmeta><?xpacket end=\"w\"?>"
        let bigRes = block(1005, [0, 0x48, 0, 0, 0, 1, 0, 1, 0, 0x48, 0, 0, 0, 1, 0, 1]) + block(1060, Array(xmp.utf8))
        bigPSD.append(contentsOf: be32(bigRes.count)); bigPSD.append(contentsOf: bigRes)
        bigPSD.append(contentsOf: be32(0))                       // no layers
        bigPSD.append(contentsOf: [0, 0] as [UInt8])             // raw
        bigPSD.append(Data(count: 2000 * 1500 * 3))
        let bigPath = p("bigPSD.psd")
        _ = files.writeData(bigPSD, to: bigPath)
        FileReads.forget([bigPath])
        let nat = PhotoFactsReader.readNative(path: bigPath)
        let sec = ImageMeta.read(path: bigPath).flatMap { $0.rows }
        let bigRead = FileReads.reader(bigPath)?.bytes ?? -1
        check("T-PHOTO-97", "PSD details (size, stars, label) from its header and resources only - the picture is not read",
              nat.readable && nat.facts.width == 2000 && nat.facts.height == 1500 && nat.facts.rating == 3 && nat.facts.label == "Red"
                && sec.contains { $0.0 == "Dimensions" && $0.1 == "2000 x 1500 pixels" } && bigRead >= 0 && bigRead < 512 << 10
                && PSDStandIn.header(bigPSD) == PSDStandIn.Header(version: 1, channels: 3, height: 1500, width: 2000, depth: 8, mode: 3),
              "readable \(nat.readable) \(nat.facts.width)x\(nat.facts.height) rating \(nat.facts.rating ?? -9) label \(nat.facts.label ?? "-") read \(bigRead / 1024) KB"
                + " xmpData \(ImageMeta.photoshopXMPData(bigPath)?.count ?? -1) cgMeta \(ImageMeta.photoshopXMP(bigPath) != nil) fields \(String(describing: ImageMeta.photoshopFields(bigPath)))")
        // alpha.174: the mount table asked by many threads at once (getmntinfo's shared buffer crashed the app).
        var short = 0
        let shortLock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 2000) { _ in
            if !Volumes.quickScan().contains(where: { $0.isRoot }) { shortLock.lock(); short += 1; shortLock.unlock() }
        }
        check("T-PHOTO-174", "the mount table can be read by many threads at once", short == 0, "\(short) of 2000 without the startup disk")
        // alpha.174: before an eject nothing is left open - also a reader something still holds.
        FileReads.forget([nefPath])
        let heldReader = FileReads.reader(nefPath)
        let nefName = Paths.lastComponent(nefPath)
        func nefOpen() -> Bool { return OpenFiles.on("/").held.contains { Paths.lastComponent($0) == nefName } }
        let openBefore = nefOpen()
        FileReads.letGo(under: Paths.parent(nefPath))
        let openAfter = nefOpen()
        withExtendedLifetime(heldReader) {}
        check("T-PHOTO-175", "files are let go before an eject, held readers too", heldReader != nil && openBefore && !openAfter,
              "open before \(openBefore), after \(openAfter)")
        // The file changes: a new reader (its old bytes are never shown).
        nef.append(Data(count: 10))
        FileReads.forget([nefPath])
        _ = files.writeData(nef, to: nefPath)
        let r1 = FileReads.reader(nefPath)
        check("T-PHOTO-44", "a changed file gets a fresh reader", r1?.size == Int64(nef.count), "\(r1?.size ?? -1) vs \(nef.count)")
    }

    private func nefWrapping(_ jpeg: Data, orientation: Int) -> Data {
        var d = Data()
        func u16(_ v: Int) { d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF)) }
        func u32(_ v: Int) { u16(v & 0xFFFF); u16((v >> 16) & 0xFFFF) }
        func entry(_ tag: Int, _ type: Int, _ value: Int) { u16(tag); u16(type); u32(1); if type == 3 { u16(value); u16(0) } else { u32(value) } }
        let ifd0 = 8, ifd0Size = 2 + 2 * 12 + 4
        let sub = ifd0 + ifd0Size, subSize = 2 + 2 * 12 + 4
        let data = sub + subSize
        d.append(contentsOf: [0x49, 0x49, 0x2A, 0x00]); u32(ifd0)
        u16(2); entry(0x0112, 3, orientation); entry(0x014A, 4, sub); u32(0)
        u16(2); entry(0x0201, 4, data); entry(0x0202, 4, jpeg.count); u32(0)
        d.append(jpeg)
        return d
    }

    /// alpha.99: a TIFF-type "RAW" whose Exif directory holds DateTimeOriginal (ASCII, 20 bytes at 56-75).
    private func rawWithDate(_ date: String, tail: Data) -> Data {
        var d = Data()
        func u16(_ v: Int) { d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF)) }
        func u32(_ v: Int) { u16(v & 0xFFFF); u16((v >> 16) & 0xFFFF) }
        d.append(contentsOf: [0x49, 0x49, 0x2A, 0x00]); u32(8)
        u16(2); u16(0x0112); u16(3); u32(1); u16(1); u16(0); u16(0x8769); u16(4); u32(1); u32(38); u32(0)
        u16(1); u16(0x9003); u16(2); u32(20); u32(56); u32(0)
        d.append(Data(date.utf8)); d.append(0)
        d.append(tail)
        return d
    }

    private func fingerprint(_ path: String) -> Data? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { fh.closeFile() }
        return fh.readDataToEndOfFile()
    }

    private func makeTestJPEG() -> Data? {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(red: 0.45, green: 0.55, blue: 0.7, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
        guard let img = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        let props: [String: Any] = [
            "{TIFF}": ["Make": "FindTestCam", "Model": "Model T1"],
            "{Exif}": ["FNumber": 2.8, "ExposureTime": 0.004, "ISOSpeedRatings": [400], "FocalLength": 85.0,
                       "ExposureBiasValue": -0.7, "LensModel": "Test Lens 85mm", "DateTimeOriginal": "2026:11:21 10:30:00"],
            "{GPS}": ["Latitude": 34.0523, "LatitudeRef": "N", "Longitude": 118.2437, "LongitudeRef": "W"],
            "{IPTC}": ["Keywords": ["alpha", "beta"], "CopyrightNotice": "(c) Find Test"],
        ]
        CGImageDestinationAddImage(dest, img, NSDictionary(dictionary: props) as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return Data(referencing: data)
    }

    private func finish() -> String {
        if !root.isEmpty && Sys.exists(root) {
            let removed = files.removeOwned(root)
            check("T-PHOTO-90", "test folder removed", removed && !Sys.exists(root))
        }
        report.addSummary("RESULT \(failed == 0 ? "ALL PASSED" : "FAILURES PRESENT")")
        report.addSummary("PASSED \(passed) FAILED \(failed) SKIPPED \(skipped)")
        if safetyFailed > 0 { report.addSummary("SAFETY FAILURES \(safetyFailed)") }
        for f in failures { report.addSummary(f) }
        return report.render()
    }
}
