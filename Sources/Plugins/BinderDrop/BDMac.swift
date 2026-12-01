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
