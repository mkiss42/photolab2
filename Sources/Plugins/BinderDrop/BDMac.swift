// BDMac.swift - BinderDrop plugin: the engine's surroundings on a Mac. InDesign through AppleScript (the
// job goes into the script itself and the result comes back as its value: no job files); file changes
// through PhotoLab; thumbnails made in memory (nothing written).

import AppKit
import ImageIO

final class BDMacEnv: BDEnv {
    weak var window: BDWindow?
    private let kit = PluginKit.shared
    let resources = Bundle.main.resourcePath ?? ""
    var settings: () -> J = { [:] }
    private lazy var engineJSX: String = (try? String(contentsOfFile: BD.join(resources, "engine.jsx"), encoding: .utf8)) ?? ""

    // MARK: InDesign

    /// JSON with every non-ASCII character as \uXXXX (the script travels as ASCII).
    static func asciiJSON(_ v: Any) -> String {
        var out = ""
        for u in BD.json(v).utf16 {
            if u < 128 { out.unicodeScalars.append(UnicodeScalar(u)!) } else { out += String(format: "\\u%04x", Int(u)) }
        }
        return out
    }

    static func asStr(_ s: String) -> String {
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    var target: String {
        let app = BD.str(settings()["indesign_app"])
        if app.hasSuffix(".app") { return "application " + BDMacEnv.asStr(String(BD.base(app).dropLast(4))) }
        return "application id \"com.adobe.InDesign\""
    }

    func indesign(_ job: J, timeout: Double) throws -> J {
        if engineJSX.isEmpty { throw BDError("The InDesign script is missing from the plugin") }
        let jsx = "var JOB = \(BDMacEnv.asciiJSON(job));\n\(engineJSX)\nser(R);\n"
        let script = "with timeout of \(Int(timeout)) seconds\ntell \(target)\ndo script \(BDMacEnv.asStr(jsx)) language javascript\nend tell\nend timeout\n"
        let p = Process()
        p.launchPath = "/usr/bin/osascript"
        p.arguments = ["-"]
        let inP = Pipe(), outP = Pipe(), errP = Pipe()
        p.standardInput = inP; p.standardOutput = outP; p.standardError = errP
        var out = Data(), err = Data()
        let group = DispatchGroup()
        group.enter(); DispatchQueue.global().async { out = outP.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter(); DispatchQueue.global().async { err = errP.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        p.launch()
        inP.fileHandleForWriting.write(script.data(using: .utf8) ?? Data())
        inP.fileHandleForWriting.closeFile()
        if group.wait(timeout: .now() + timeout + 60) == .timedOut {
            p.terminate()
            throw BDError("InDesign did not answer within \(Int(timeout / 60) + 1) minutes")
        }
        p.waitUntilExit()
        let text = BD.strip(String(data: out, encoding: .utf8) ?? "")
        guard let res = BD.parse(text) as? J else {
            let e = BD.strip(String(data: err, encoding: .utf8) ?? "")
            kit.log("W-BDROP-3 InDesign returned no result (osascript status \(p.terminationStatus))", warn: true)
            throw BDError(e.isEmpty ? "InDesign returned no result" : e)
        }
        return res
    }

    func combinePDFs(_ files: [String], folder: String, name: String) -> (String?, String?) {
        let r = kit.callAndWait("host.pdf.combine", ["sources": files, "folder": folder, "name": name], timeout: 3600)
        if let p = r.result?["path"] as? String { return (p, nil) }
        return (nil, r.message ?? "PhotoLab did not answer")
    }

    func indesignRunning() -> Bool {
        return NSWorkspace.shared.runningApplications.contains { ($0.bundleIdentifier ?? "").hasPrefix("com.adobe.InDesign") }
    }

    func listNames(_ dir: String) -> [String] { return (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] }

    func indesignForward() {
        let p = Process()
        p.launchPath = "/usr/bin/osascript"
        p.arguments = ["-e", "tell \(target) to activate"]
        p.launch()
    }

    // MARK: Files (PhotoLab does every change)

    func exists(_ path: String) -> Bool { return !path.isEmpty && FileManager.default.fileExists(atPath: path) }

    func moveTo(_ path: String, folder: String, name: String) -> String? {
        let r = kit.callAndWait("host.files.moveTo", ["path": path, "folder": folder, "name": name], timeout: 600)
        if r.result == nil { kit.log("W-BDROP-4 an earlier version could not be moved aside", warn: true) }
        return (r.result?["path"] as? String)
    }

    func copyInto(_ path: String, folder: String) -> String? {
        let r = kit.callAndWait("host.files.copy", ["sources": [path], "into": folder, "conflict": "keepBoth"], timeout: 1800)
        return ((r.result?["done"] as? [J])?.first?["to"] as? String)
    }

    func makeFolders(_ paths: [String]) {
        let missing = paths.filter { !BD.isDir($0) }
        if missing.isEmpty { return }
        if kit.callAndWait("host.files.makeFolders", ["paths": missing], timeout: 120).result == nil {
            kit.log("W-BDROP-5 a folder could not be made", warn: true)
        }
    }

    func writeShared(_ path: String, _ text: String) -> Bool {
        return kit.callAndWait("host.sharedText.write", ["path": path, "text": text], timeout: 60).result != nil
    }

    // MARK: The Mac

    func notify(_ title: String, _ text: String) {
        let p = Process()
        p.launchPath = "/usr/bin/osascript"
        p.arguments = ["-e", "display notification \(BDMacEnv.asStr(text)) with title \(BDMacEnv.asStr(title))"]
        p.launch()
    }

    func log(_ text: String, warn: Bool) { kit.log(BD.ascii(text), warn: warn) }
    func open(_ path: String) {
        // alpha.60: a folder opens in PhotoLab, not the Finder; a file opens in its app.
        if BD.isDir(path) { PluginKit.shared.reveal(path, open: true); return }
        DispatchQueue.main.async { _ = NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
    }
    func reveal(_ path: String) { PluginKit.shared.reveal(path) }       // alpha.60: in PhotoLab, not the Finder
    func quit() { DispatchQueue.main.async { NSApp.terminate(nil) } }
    func thumbsChanged(_ ids: [String]) { BDThumbs.shared.forget(ids) }
}

/// Thumbnails for Pages and Sequencing, made in memory from the page's PDF or the photo (the app wrote
/// them as files; the plugin writes nothing).
final class BDThumbs {
    static let shared = BDThumbs()
    private let cache = NSCache<NSString, NSData>()
    private let gate = DispatchSemaphore(value: 2)
    init() { cache.countLimit = 600 }

    func forget(_ ids: [String]) {
        if ids.isEmpty { cache.removeAllObjects() }        // keyed with a version, so stale ones are never asked for again anyway
    }

    func cached(_ key: String, _ make: () -> Data?) -> Data? {
        if let d = cache.object(forKey: key as NSString) { return d as Data }
        gate.wait(); defer { gate.signal() }
        guard let d = make() else { return nil }
        cache.setObject(d as NSData, forKey: key as NSString)
        return d
    }

    static func png(_ cg: CGImage) -> Data? {
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    static func jpeg(_ cg: CGImage) -> Data? {
        return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.7])
    }

    static func image(_ path: String, max: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: max,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// 1.5.0 Instant Binder: a page drawn as InDesign will lay it out - the photo (or the 4-up / 3-up photos
    /// in their boxes) on a landscape letter page with the caption under it. A preview, 600 pixels wide.
    static func pagePreview(_ core: BDCore, _ o: D) -> Data? {
        let W: CGFloat = 792, H: CGFloat = 612, scale: CGFloat = 600 / 792
        guard let ctx = CGContext(data: nil, width: Int(W * scale), height: Int(H * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.interpolationQuality = .high
        // boxes in page points from the top-left (as the Editing tab's drawings)
        func flip(_ r: CGRect) -> CGRect { return CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height) }
        func draw(_ path: String, in box: CGRect, fill: Bool) {
            guard let img = image(path, max: 900) else {
                ctx.setFillColor(CGColor(red: 0.79, green: 0.84, blue: 0.88, alpha: 1)); ctx.fill(flip(box)); return
            }
            let iw = CGFloat(img.width), ih = CGFloat(img.height)
            let k = fill ? max(box.width / iw, box.height / ih) : min(box.width / iw, box.height / ih)
            let r = CGRect(x: box.midX - iw * k / 2, y: box.midY - ih * k / 2, width: iw * k, height: ih * k)
            ctx.saveGState()
            ctx.clip(to: flip(box))
            ctx.draw(img, in: flip(r))
            ctx.restoreGState()
        }
        let (x0, y0, w, h, g): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) = (9, 48, 774, 516, 9)
        var caption = o.s("caption")
        if core.findGroup(o.s("id")) != nil {
            let cw = (w - g) / 2, ch = (h - g) / 2
            let boxes: [CGRect]
            if o.s("layout") == "4up" {
                boxes = [CGRect(x: x0, y: y0, width: cw, height: ch), CGRect(x: x0 + cw + g, y: y0, width: cw, height: ch),
                         CGRect(x: x0, y: y0 + ch + g, width: cw, height: ch), CGRect(x: x0 + cw + g, y: y0 + ch + g, width: cw, height: ch)]
            } else {
                let tall: CGFloat = o.s("side") == "right" ? x0 + cw + g : x0, other: CGFloat = o.s("side") == "right" ? x0 : x0 + cw + g
                boxes = [CGRect(x: tall, y: y0, width: cw, height: h), CGRect(x: other, y: y0, width: cw, height: ch),
                         CGRect(x: other, y: y0 + ch + g, width: cw, height: ch)]
            }
            let slots = o.strings("slots")
            for (i, b) in boxes.enumerated() {
                if i < slots.count, !slots[i].isEmpty, let r = core.find(slots[i]) { draw(r.s("source"), in: b, fill: true) }
                else { ctx.setFillColor(CGColor(red: 0.88, green: 0.91, blue: 0.94, alpha: 1)); ctx.fill(flip(b)) }
            }
        } else {
            draw(o.s("source"), in: CGRect(x: x0, y: y0, width: w, height: h), fill: false)
            if caption.isEmpty { caption = BDNames.captionFor(o.s("name"), core.st.settingsCopy()) }
        }
        // the caption, centred under the photos
        let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        (caption as NSString).draw(in: CGRect(x: 20, y: 6, width: W - 40, height: 22),
                                   withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(white: 0.2, alpha: 1), .paragraphStyle: para])
        NSGraphicsContext.restoreGraphicsState()
        guard let out = ctx.makeImage() else { return nil }
        return png(out)
    }

    /// The first page of a PDF, `max` pixels on its long side.
    static func pdfPage(_ path: String, max: CGFloat) -> CGImage? {
        guard let doc = CGPDFDocument(URL(fileURLWithPath: path) as CFURL), let page = doc.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let scale = max / Swift.max(box.width, box.height)
        let w = Int(box.width * scale), h = Int(box.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }
}
