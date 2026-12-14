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
    static var raw: String { return Paths.join(gala, "01 Raw") }
    static var selects: String { return Paths.join(gala, "02 Selects") }
    static var portraits: String { return Paths.join(share, "2026-02-03 Portraits") }
    static var card: String { return Paths.join(root, "Practice Card") }
    static var cardFolder: String { return Paths.join(card, "DCIM/100NIKON") }
    static var backup: String { return Paths.join(root, "Backup Drive") }

    /// The practice folder is there and looks like one PhotoLab made (its marker file).
    static var exists: Bool { return Sys.exists(Paths.join(root, marker)) }
    static let marker = "About this folder.txt"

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
            for d in [raw, selects, portraits, cardFolder, backup, Paths.join(share, "Old Jobs")] { try App.ops.ensureFolders(d) }
            func put(_ data: Data?, _ dir: String, _ name: String) throws {
                guard let d = data else { throw FileOpError.refused("A practice picture could not be drawn.") }
                if Sys.exists(Paths.join(dir, name)) { return }
                _ = try App.ops.writeNewFile(d, in: dir, name: name)
            }
            // the gala: 12 pictures, the first four as RAW + JPEG pairs; one picture with a camera name in the job folder
            for (i, s) in galaScenes.enumerated() {
                let n = i + 1
                let name = String(format: "Gala_%04d", n)
                let jpg = picture(s.scene, label: name, caption: s.caption, date: "2026:01:15 19:\(String(format: "%02d", 5 + n * 3)):00", seed: n)
                try put(jpg, raw, name + ".JPG")
                if n <= 4 { try put(jpg, raw, name + ".NEF") }
            }
            try put(picture("cake", label: "IMG_0042", caption: "A picture with the camera's name", date: "2026:01:15 21:40:00", seed: 42), gala, "IMG_0042.JPG")
            try put(pdf(), gala, "Call Sheet.pdf")
            try put(Data("Practice notes\n\nGala, 15 January 2026. Call time 6 pm.\nThis is a made-up job for the PhotoLab tutorial.\n".utf8), gala, "Notes.txt")
            // portraits
            for n in 1...6 {
                let name = String(format: "Portrait_%03d", n)
                try put(picture("portrait", label: name, caption: "Practice portrait \(n)", date: "2026:02:03 10:\(String(format: "%02d", 10 + n * 2)):00", seed: 100 + n),
                        portraits, name + ".JPG")
            }
            // the memory card
            let cardScenes = ["group", "podium", "cake", "band", "dance", "toast", "table", "balloon"]
            for (i, sc) in cardScenes.enumerated() {
                let name = "DSC_" + String(101 + i)
                try put(picture(sc, label: name, caption: "On the practice card", date: "2026:03:01 18:\(String(format: "%02d", 10 + i * 4)):00", seed: 200 + i),
                        cardFolder, name + ".JPG")
            }
            try put(Data(("This folder was made by PhotoLab's tutorial (Help > PhotoLab Tutorial). Everything in it is made up.\n"
                + "You can practise here freely. Reset Practice Folder in the tutorial's lesson list makes it new again.\n").utf8), root, marker)
            Log.shared?.info("TUTORIAL practice folder made")
            return nil
        } catch {
            Log.shared?.warn("W-TUTORIAL-1 the practice folder could not be made: \((error as? FileOpError)?.code ?? "error")")
            return (error as? FileOpError)?.description ?? "\(error)"
        }
    }

    // MARK: Drawing

    /// A made-up picture: a coloured scene with simple shapes and its name in big letters. JPEG with camera,
    /// date, photographer and caption in it, as a real picture has.
    static func picture(_ scene: String, label: String, caption: String, date: String, seed: Int) -> Data? {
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
        drawText(ctx, "PhotoLab practice picture \u{00B7} " + caption, size: 34, at: CGPoint(x: 64, y: H - 230), color: NSColor(white: 1, alpha: 0.85).cgColor)
        guard let img = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.8,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "NIKON CORPORATION", kCGImagePropertyTIFFModel: "NIKON D850",
                                             kCGImagePropertyTIFFArtist: "Practice Photographer"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: date, kCGImagePropertyExifDateTimeDigitized: date],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCByline: ["Practice Photographer"],
                                             kCGImagePropertyIPTCCaptionAbstract: caption + " (made up for the PhotoLab tutorial)",
                                             kCGImagePropertyIPTCCity: "Springfield", kCGImagePropertyIPTCCopyrightNotice: "Practice picture"],
        ]
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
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
