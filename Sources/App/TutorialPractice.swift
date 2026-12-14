// TutorialPractice.swift
// alpha.168 (user): the tutorial's practice folder - a small, made-up photo department in the home folder
// ("PhotoLab Practice": a share with job folders, a memory card, a backup drive). Every picture is drawn here
// (shapes and a big label - no real photos, no real people). Everything is written through FileOperations
// (writeNewFile, ensureFolders), as any other change; Reset puts the old folder in the Trash and makes it again.

import AppKit
import CoreText
import ImageIO

enum TutorialPractice {
    static var root: String { return Paths.join(NSHomeDirectory(), "PhotoLab Practice") }
    static var share: String { return Paths.join(root, "Practice Share") }
    static var gala: String { return Paths.join(share, "2026-01-15 Gala") }
    static var raw: String { return Paths.join(gala, "01 Raws") }
    static var selects: String { return Paths.join(gala, "02 Selects") }
    static var paperwork: String { return Paths.join(gala, "03 Paperwork") }
    static var portraits: String { return Paths.join(share, "2026-02-03 Portraits") }
    static var card: String { return Paths.join(root, "Practice Card") }
    static var cardFolder: String { return Paths.join(card, "DCIM/100NIKON") }
    static var backup: String { return Paths.join(root, "Backup Drive") }

    /// The practice folder is there and looks like one PhotoLab made (its marker file).
    static var exists: Bool { return Sys.exists(Paths.join(root, marker)) }
    static let marker = "About this folder.txt"
    /// alpha.169: the practice folder's make-up changed (01 Raws with sidecars, full metadata ...).
    static let version = "practice folder 3"
    /// Made by this version of the tutorial (an older one is made again, the old one going to the Trash).
    static var isCurrent: Bool {
        guard let d = FileManager.default.contents(atPath: Paths.join(root, marker)), let t = String(data: d, encoding: .utf8) else { return false }
        return t.contains(version)
    }
    /// alpha.169 (user): the picture whose Headline is left empty on purpose, for Turnover to find (plugins lesson).
    static let emptyHeadlinePicture = "Gala_0008.JPG"

    /// The gala's scenes, by frame (what is drawn, and the caption written into the picture).
    static let galaScenes: [(scene: String, caption: String)] = [
        ("group", "Guests arriving at the gala"), ("group", "Guests on the red carpet"), ("cake", "The gala cake"),
        ("stage", "The empty stage before the show"), ("podium", "The speaker at the podium"), ("podium", "The speaker, close up"),
        ("band", "The band playing"), ("balloon", "A red balloon over the dance floor"), ("table", "A dinner table"),
        ("dance", "Guests dancing"), ("toast", "Raising a toast"), ("toast", "The last toast of the night"),
    ]

    // MARK: Building

    /// Make the practice folder (nothing is made if it is already there). `done` on the main thread: nil, or what went wrong.
    static func build(done: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let err = buildNow()
            DispatchQueue.main.async { done(err) }
        }
    }

    /// Put the practice folder in the Trash and make it again, as new.
    static func reset(done: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            if Sys.exists(root) {
                let r = App.ops.trash([root])
                if !r.failed.isEmpty {
                    DispatchQueue.main.async { done("The old practice folder could not be put in the Trash: " + (r.failed.first?.error.description ?? "")) }
                    return
                }
            }
            let err = buildNow()
            DispatchQueue.main.async { done(err) }
        }
    }

    private static func buildNow() -> String? {
        if exists { return nil }
        do {
            for d in [raw, selects, paperwork, portraits, cardFolder, backup, Paths.join(share, "Old Jobs")] { try App.ops.ensureFolders(d) }
            func put(_ data: Data?, _ dir: String, _ name: String) throws {
                guard let d = data else { throw FileOpError.refused("A practice picture could not be drawn.") }
                if Sys.exists(Paths.join(dir, name)) { return }
                _ = try App.ops.writeNewFile(d, in: dir, name: name)
            }
            // the gala: 12 shots, each a RAW + its camera JPEG + an XMP sidecar, every standard field filled in
            // (alpha.169, user: so Turnover's check passes)
            for (i, s) in galaScenes.enumerated() {
                let n = i + 1
                let name = String(format: "Gala_%04d", n)
                let date = "2026-01-15T19:\(String(format: "%02d", 5 + n * 3)):00"
                let packet = xmp(caption: s.caption + ".", date: date)
                let jpg = picture(s.scene, label: name, date: date, xmp: packet, seed: n)
                try put(jpg, raw, name + ".JPG")
                try put(jpg, raw, name + ".NEF")
                try put(Data(packet.utf8), raw, name + ".xmp")
            }
            // the selects: three of them, one with its Headline left empty on purpose (alpha.169, user)
            for n in [3, 5, 8] {
                let name = String(format: "Gala_%04d", n) + ".JPG"
                let s = galaScenes[n - 1]
                let date = "2026-01-15T19:\(String(format: "%02d", 5 + n * 3)):00"
                let packet = xmp(caption: s.caption + ".", date: date, headline: name == emptyHeadlinePicture ? "" : "Practice Gala", rating: 3)
                try put(picture(s.scene, label: String(name.dropLast(4)), date: date, xmp: packet, seed: n), selects, name)
            }
            let d42 = "2026-01-15T21:40:00"
            try put(picture("cake", label: "IMG_0042", date: d42, xmp: xmp(caption: "The gala cake, close up.", date: d42), seed: 42), gala, "IMG_0042.JPG")
            try put(pdf(), paperwork, "Call Sheet.pdf")
            try put(Data("Practice notes\n\nGala, 15 January 2026. Call time 6 pm.\nThis is a made-up job for the tutorial.\n".utf8), gala, "Notes.txt")
            // portraits
            for n in 1...6 {
                let name = String(format: "Portrait_%03d", n)
                let date = "2026-02-03T10:\(String(format: "%02d", 10 + n * 2)):00"
                try put(picture("portrait", label: name, date: date, xmp: xmp(caption: "Practice portrait number \(n).", date: date, headline: "Practice Portraits", event: "Practice Portraits"), seed: 100 + n),
                        portraits, name + ".JPG")
            }
            // the memory card: straight from the camera (no captions yet - the ingest's template adds them)
            let cardScenes = ["group", "podium", "cake", "band", "dance", "toast", "table", "balloon"]
            for (i, sc) in cardScenes.enumerated() {
                let name = "DSC_" + String(101 + i)
                try put(picture(sc, label: name, date: "2026-03-01T18:\(String(format: "%02d", 10 + i * 4)):00", xmp: nil, seed: 200 + i),
                        cardFolder, name + ".JPG")
            }
            try put(Data(("This folder was made by the PhotoLab tutorial (Help > PhotoLab Tutorial). Everything in it is made up.\n"
                + "You can practise here freely. Reset Practice Folder in the tutorial's lesson list makes it new again.\n"
                + "(\(version))\n").utf8), root, marker)
            Log.shared?.info("TUTORIAL practice folder made")
            return nil
        } catch {
            Log.shared?.warn("W-TUTORIAL-1 the practice folder could not be made: \((error as? FileOpError)?.code ?? "error")")
            return (error as? FileOpError)?.description ?? "\(error)"
        }
    }

    // MARK: Metadata

    private static func esc(_ s: String) -> String {
        return s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// An XMP packet with every field the department's turnover check asks for, as Photo Mechanic writes them.
    /// Made-up, plainly spelled values. An empty `headline` leaves the Headline out (for Turnover to find).
    static func xmp(caption: String, date: String, headline: String = "Practice Gala", event: String = "Practice Gala", rating: Int = 0) -> String {
        func alt(_ tag: String, _ v: String) -> String {
            return "   <\(tag)><rdf:Alt><rdf:li xml:lang=\"x-default\">\(esc(v))</rdf:li></rdf:Alt></\(tag)>\n"
        }
        func list(_ tag: String, _ kind: String, _ vs: [String]) -> String {
            return "   <\(tag)><rdf:\(kind)>" + vs.map { "<rdf:li>\(esc($0))</rdf:li>" }.joined() + "</rdf:\(kind)></\(tag)>\n"
        }
        func el(_ tag: String, _ v: String) -> String { return "   <\(tag)>\(esc(v))</\(tag)>\n" }
        let place = "<Iptc4xmpExt:Sublocation>Main Hall</Iptc4xmpExt:Sublocation><Iptc4xmpExt:City>Springfield</Iptc4xmpExt:City>"
            + "<Iptc4xmpExt:ProvinceState>Oregon</Iptc4xmpExt:ProvinceState><Iptc4xmpExt:CountryName>United States</Iptc4xmpExt:CountryName>"
            + "<Iptc4xmpExt:CountryCode>US</Iptc4xmpExt:CountryCode>"
        var b = "<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n"
        b += "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">\n <rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">\n"
        b += "  <rdf:Description rdf:about=\"\"\n    xmlns:dc=\"http://purl.org/dc/elements/1.1/\"\n    xmlns:photoshop=\"http://ns.adobe.com/photoshop/1.0/\"\n"
        b += "    xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\"\n    xmlns:xmpRights=\"http://ns.adobe.com/xap/1.0/rights/\"\n"
        b += "    xmlns:Iptc4xmpCore=\"http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/\"\n    xmlns:Iptc4xmpExt=\"http://iptc.org/std/Iptc4xmpExt/2008-02-29/\">\n"
        b += alt("dc:description", caption)
        b += alt("dc:title", "Practice Gala")
        b += alt("dc:rights", "Practice Studio")
        b += list("dc:subject", "Bag", ["gala", "practice", "event"])
        b += list("dc:creator", "Seq", ["Practice Photographer"])
        if !headline.isEmpty { b += el("photoshop:Headline", headline) }
        b += el("photoshop:CaptionWriter", "Practice Editor")
        b += list("photoshop:SupplementalCategories", "Bag", ["Event", "Practice Gala"])
        b += el("photoshop:City", "Springfield")
        b += el("photoshop:State", "Oregon")
        b += el("photoshop:Country", "United States")
        b += el("photoshop:DateCreated", date)
        b += el("xmp:CreateDate", date)
        if rating > 0 { b += el("xmp:Rating", String(rating)) }      // alpha.170: the selects carry 3 stars, as Turnover asks
        b += alt("xmpRights:UsageTerms", "For practice use only")
        b += el("Iptc4xmpCore:Location", "Main Hall")
        b += el("Iptc4xmpCore:CountryCode", "US")
        b += "   <Iptc4xmpCore:CreatorContactInfo rdf:parseType=\"Resource\">"
            + "<Iptc4xmpCore:CiAdrExtadr>1 Main Street</Iptc4xmpCore:CiAdrExtadr><Iptc4xmpCore:CiAdrCity>Springfield</Iptc4xmpCore:CiAdrCity>"
            + "<Iptc4xmpCore:CiAdrRegion>Oregon</Iptc4xmpCore:CiAdrRegion><Iptc4xmpCore:CiAdrPcode>97477</Iptc4xmpCore:CiAdrPcode>"
            + "<Iptc4xmpCore:CiAdrCtry>United States</Iptc4xmpCore:CiAdrCtry><Iptc4xmpCore:CiEmailWork>studio@example.com</Iptc4xmpCore:CiEmailWork>"
            + "<Iptc4xmpCore:CiTelWork>555 0100</Iptc4xmpCore:CiTelWork><Iptc4xmpCore:CiUrlWork>https://www.example.com</Iptc4xmpCore:CiUrlWork>"
            + "</Iptc4xmpCore:CreatorContactInfo>\n"
        b += alt("Iptc4xmpExt:Event", event)
        b += "   <Iptc4xmpExt:LocationCreated><rdf:Bag><rdf:li rdf:parseType=\"Resource\">" + place
            + "<Iptc4xmpExt:WorldRegion>North America</Iptc4xmpExt:WorldRegion></rdf:li></rdf:Bag></Iptc4xmpExt:LocationCreated>\n"
        b += "   <Iptc4xmpExt:LocationShown><rdf:Bag><rdf:li rdf:parseType=\"Resource\">" + place
            + "</rdf:li></rdf:Bag></Iptc4xmpExt:LocationShown>\n"
        b += "  </rdf:Description>\n </rdf:RDF>\n</x:xmpmeta>\n<?xpacket end=\"w\"?>\n"
        return b
    }

    // MARK: Drawing

    /// A made-up picture: a coloured scene with simple shapes and its name in big letters. JPEG with camera,
    /// date, photographer and caption in it, as a real picture has.
    static func picture(_ scene: String, label: String, date isoDate: String, xmp packet: String?, seed: Int) -> Data? {
        let date = isoDate.replacingOccurrences(of: "-", with: ":").replacingOccurrences(of: "T", with: " ")
        let w = 1600, h = 1067
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let W = CGFloat(w), H = CGFloat(h)
        let hue = CGFloat((seed * 37) % 100) / 100
        func color(_ hh: CGFloat, _ s: CGFloat, _ b: CGFloat) -> CGColor {
            return NSColor(calibratedHue: hh - floor(hh), saturation: s, brightness: b, alpha: 1).cgColor
        }
        // sky and floor
        let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [color(hue, 0.55, 0.35), color(hue + 0.08, 0.45, 0.75)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: H * 0.3), options: [.drawsAfterEndLocation])
        ctx.setFillColor(color(hue + 0.5, 0.3, 0.25))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H * 0.3))
        func person(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat, _ c: CGColor) {
            ctx.setFillColor(c)
            ctx.fillEllipse(in: CGRect(x: x - 32 * s, y: y + 150 * s, width: 64 * s, height: 64 * s))       // head
            ctx.fill(CGRect(x: x - 45 * s, y: y, width: 90 * s, height: 150 * s))                          // body
        }
        switch scene {
        case "cake":
            ctx.setFillColor(color(0.08, 0.2, 0.95))
            for (i, wd) in [520, 400, 280].enumerated() {
                let cw = CGFloat(wd)
                ctx.fill(CGRect(x: W / 2 - cw / 2, y: H * 0.3 + CGFloat(i) * 120, width: cw, height: 120))
            }
            ctx.setFillColor(color(0.95, 0.7, 0.9))
            for i in 0..<5 { ctx.fill(CGRect(x: W / 2 - 100 + CGFloat(i) * 50, y: H * 0.3 + 360, width: 14, height: 70)) }
        case "podium":
            person(W / 2, H * 0.3 + 200, 1.6, color(0.6, 0.3, 0.2))
            ctx.setFillColor(color(0.07, 0.6, 0.45))
            ctx.fill(CGRect(x: W / 2 - 170, y: H * 0.3, width: 340, height: 330))
        case "balloon":
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(3)
            ctx.move(to: CGPoint(x: W / 2, y: H * 0.55)); ctx.addLine(to: CGPoint(x: W / 2 + 40, y: H * 0.3)); ctx.strokePath()
            ctx.setFillColor(color(0.0, 0.9, 0.9))
            ctx.fillEllipse(in: CGRect(x: W / 2 - 130, y: H * 0.55, width: 260, height: 320))
        case "stage":
            ctx.setFillColor(color(0.0, 0.7, 0.5))
            ctx.fill(CGRect(x: 0, y: H * 0.3, width: W * 0.18, height: H * 0.7))
            ctx.fill(CGRect(x: W * 0.82, y: H * 0.3, width: W * 0.18, height: H * 0.7))
            ctx.setFillColor(color(0.13, 0.3, 0.95))
            ctx.fillEllipse(in: CGRect(x: W / 2 - 250, y: H * 0.25, width: 500, height: 160))
        case "band":
            for i in 0..<4 { person(W * (0.2 + CGFloat(i) * 0.2), H * 0.3, 1.2, color(hue + CGFloat(i) * 0.2, 0.6, 0.7)) }
            ctx.setFillColor(color(0.1, 0.8, 0.6))
            ctx.fillEllipse(in: CGRect(x: W * 0.35, y: H * 0.3 - 20, width: 160, height: 160))
        case "table":
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: CGRect(x: W / 2 - 400, y: H * 0.18, width: 800, height: 260))
            for i in 0..<6 { ctx.setFillColor(color(0.6, 0.2, 0.9)); ctx.fillEllipse(in: CGRect(x: W / 2 - 330 + CGFloat(i) * 120, y: H * 0.3, width: 70, height: 70)) }
        case "dance":
            for i in 0..<5 { person(W * (0.15 + CGFloat(i) * 0.17), H * 0.3 + CGFloat((i % 2) * 40), 1.3, color(hue + CGFloat(i) * 0.15, 0.7, 0.85)) }
        case "toast":
            person(W * 0.35, H * 0.3, 1.5, color(0.55, 0.5, 0.6))
            person(W * 0.65, H * 0.3, 1.5, color(0.9, 0.5, 0.6))
            ctx.setFillColor(color(0.14, 0.6, 1))
            ctx.fill(CGRect(x: W / 2 - 60, y: H * 0.3 + 330, width: 40, height: 80))
            ctx.fill(CGRect(x: W / 2 + 20, y: H * 0.3 + 330, width: 40, height: 80))
        case "portrait":
            ctx.setFillColor(color(hue + 0.3, 0.25, 0.85))
            ctx.fillEllipse(in: CGRect(x: W / 2 - 150, y: H * 0.45, width: 300, height: 360))
            ctx.fill(CGRect(x: W / 2 - 280, y: 0, width: 560, height: H * 0.45))
        default:    // group
            for i in 0..<6 { person(W * (0.12 + CGFloat(i) * 0.15), H * 0.3, 1.1 + CGFloat(i % 3) * 0.15, color(hue + CGFloat(i) * 0.12, 0.6, 0.75)) }
        }
        // the name, big, and a line saying it is a practice picture
        drawText(ctx, label, size: 120, at: CGPoint(x: 60, y: H - 170), color: NSColor.white.cgColor)
        drawText(ctx, "Practice picture (made up)", size: 34, at: CGPoint(x: 64, y: H - 230), color: NSColor(white: 1, alpha: 0.85).cgColor)
        guard let img = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.8,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "NIKON CORPORATION", kCGImagePropertyTIFFModel: "NIKON D850",
                                             kCGImagePropertyTIFFArtist: "Practice Photographer"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: date, kCGImagePropertyExifDateTimeDigitized: date],
        ]
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        guard let p = packet else { return out as Data }
        // the metadata, merged into the JPEG without encoding the picture again
        guard let meta = CGImageMetadataCreateFromXMPData(Data(p.utf8) as CFData),
            let src = CGImageSourceCreateWithData(out as CFData, nil) else { return nil }
        let withMeta = NSMutableData()
        guard let dest2 = CGImageDestinationCreateWithData(withMeta as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageDestinationMetadata: meta, kCGImageDestinationMergeMetadata: true]
        guard CGImageDestinationCopyImageSource(dest2, src, opts as CFDictionary, nil) else { return nil }
        return withMeta as Data
    }

    private static func drawText(_ ctx: CGContext, _ text: String, size: CGFloat, at p: CGPoint, color: CGColor) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 8, color: NSColor(white: 0, alpha: 0.6).cgColor)
        ctx.textPosition = p
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// A one-page made-up call sheet.
    private static func pdf() -> Data? {
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: out as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(box)
        let lines = ["CALL SHEET (practice)", "", "Job: 2026-01-15 Gala", "Call time: 6 pm", "Photographers: 2", "Deliver: 40 selects by 9 am",
                     "", "Everything on this page is made up for the PhotoLab tutorial."]
        for (i, l) in lines.enumerated() {
            drawText(ctx, l, size: i == 0 ? 28 : 16, at: CGPoint(x: 60, y: 700 - CGFloat(i) * 34), color: NSColor.black.cgColor)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        return out as Data
    }
}
