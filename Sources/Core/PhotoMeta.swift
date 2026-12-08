// PhotoMeta.swift
// Photo file recognition, XMP sidecar association and parsing, and display formatting for metadata.
// Read-only: nothing here changes a file. Pure Foundation so it is tested on Linux.

import Foundation

enum PhotoFormats {
    /// Camera RAW extensions (lowercase). Find never develops or modifies these.
    static let raw: Set<String> = ["nef", "nrw", "dng", "arw", "srf", "sr2", "cr2", "cr3", "crw", "raf", "orf",
                                   "rw2", "pef", "srw", "x3f", "3fr", "fff", "iiq", "erf", "mef", "mos", "raw",
                                   "rwl", "kdc", "dcr", "gpr"]
    static let jpeg: Set<String> = ["jpg", "jpeg", "jpe"]
    static let tiff: Set<String> = ["tif", "tiff"]
    static let photoshop: Set<String> = ["psd", "psb"]
    static let otherImages: Set<String> = ["png", "heic", "heif", "gif", "bmp", "webp", "jp2", "exr", "tga"]

    static func isRaw(_ name: String) -> Bool { return raw.contains(Paths.fileExtension(name).lowercased()) }

    static func isImage(_ name: String) -> Bool {
        let e = Paths.fileExtension(name).lowercased()
        return raw.contains(e) || jpeg.contains(e) || tiff.contains(e) || photoshop.contains(e) || otherImages.contains(e)
    }

    static func isSidecar(_ name: String) -> Bool { return Paths.fileExtension(name).lowercased() == "xmp" }

    /// Short family name shown in the inspector: "RAW (NEF)", "JPEG", "TIFF", "Photoshop (PSB)".
    static func family(_ name: String) -> String? {
        let e = Paths.fileExtension(name).lowercased()
        if raw.contains(e) { return "RAW (\(e.uppercased()))" }
        if jpeg.contains(e) { return "JPEG" }
        if tiff.contains(e) { return "TIFF" }
        if photoshop.contains(e) { return "Photoshop (\(e.uppercased()))" }
        if otherImages.contains(e) { return e.uppercased() }
        if e == "xmp" { return "XMP sidecar" }
        return nil
    }
}

/// alpha.73: the orientation a sidecar gives (Photo Mechanic's Rotate writes tiff:Orientation there for RAWs).
enum XMPOrientation {
    /// 1-8, or nil when the text has none. Attribute form (tiff:Orientation="6") or element form.
    static func read(_ text: String) -> Int? {
        for pat in ["tiff:Orientation=\"", "tiff:Orientation='", "<tiff:Orientation>"] {
            guard let r = text.range(of: pat) else { continue }
            let rest = text[r.upperBound...].prefix(8)
            let digits = rest.prefix(while: { $0 >= "0" && $0 <= "9" })
            if let n = Int(digits), n >= 1 && n <= 8 { return n }
        }
        return nil
    }
    /// A RAW's sidecar orientation (a small local or network read), nil if it has none.
    static func ofSidecar(for image: String) -> Int? {
        guard PhotoFormats.isRaw(image), let sc = Sidecars.find(for: image),
            let d = FileManager.default.contents(atPath: sc), d.count < 4 << 20,
            let t = String(data: d, encoding: .utf8) else { return nil }
        return read(t)
    }
}

enum Sidecars {
    /// Sidecar names that belong to `fileName`, most common first:
    /// "DSC_0001.xmp" (Lightroom, Capture One, Photo Mechanic, Bridge) and "DSC_0001.NEF.xmp" (darktable).
    static func candidateNames(for fileName: String) -> [String] {
        let base = Paths.baseName(fileName)
        return [base + ".xmp", base + ".XMP", fileName + ".xmp", fileName + ".XMP"]
    }

    /// Existing sidecar for a file, or nil. Checks the disk with lstat only (no reading).
    /// alpha.131 (PictureGroups): only a RAW has one - a JPG / HEIC / TIFF never reads or writes a sidecar.
    /// A DNG has one only when no camera RAW of its name is in its folder (a camera that shoots DNG); a DNG
    /// beside a NEF was converted later and keeps its metadata inside. That one check (a few lstats) is made
    /// only for a DNG that has a sidecar beside it.
    static func find(for path: String) -> String? {
        let dir = Paths.parent(path)
        let name = Paths.lastComponent(path)
        if isSidecarName(name) || !PhotoFormats.isRaw(name) { return nil }
        let candidates = isDNG(name) ? [Paths.baseName(name) + ".xmp", Paths.baseName(name) + ".XMP", name + ".xmp", name + ".XMP"]
                                     : candidateNames(for: name)
        var found: String?
        for c in candidates {
            let p = Paths.join(dir, c)
            var e: Int32 = 0
            if let i = Sys.lstatInfo(p, &e), i.isRegular { found = p; break }
        }
        guard let sc = found else { return nil }
        if isDNG(name) {
            let base = Paths.baseName(name)
            for ext in PhotoFormats.raw where ext != "dng" {
                for n in [base + "." + ext.uppercased(), base + "." + ext] {
                    var e: Int32 = 0
                    if Sys.lstatInfo(Paths.join(dir, n), &e) != nil { return nil }
                }
            }
        }
        return sc
    }

    // MARK: DNGs (1.0.0-alpha.6, changed alpha.131 - user)
    // A DNG beside a camera RAW of its name was converted later: it keeps its metadata inside and never
    // reads or writes "DSC_1.xmp" (that is the NEF's), so stars or metadata can't cross over. A DNG with no
    // camera RAW beside it comes from a camera that shoots DNG: it owns its sidecar, which is written with it.

    static func isDNG(_ name: String) -> Bool {
        return Paths.fileExtension(name).lowercased() == "dng"
    }

    private static func isSidecarName(_ n: String) -> Bool { return PhotoFormats.isSidecar(n) }

    /// Given the names in one folder, pair sidecars with the RAW (or DNG) that owns them (PictureGroups).
    /// Returns (owner name -> sidecar name), RAWs with no sidecar, sidecars with no owner.
    static func associate(_ names: [String]) -> (pairs: [String: String], missing: [String], orphans: [String]) {
        let pairs = PictureGroups.sidecars(names)
        let owned = Set(pairs.values)
        var missing: [String] = []
        for n in names where PhotoFormats.isRaw(n) && pairs[n] == nil { missing.append(n) }
        let orphans = names.filter { PhotoFormats.isSidecar($0) && !owned.contains($0) }
        return (pairs, missing.sorted(), orphans.sorted())
    }
}

/// The fields Find shows from an XMP sidecar.
struct XMPFields: Equatable {
    var rating: Int?
    var label: String?
    var colorClass: Int?
    var keywords: [String] = []
    var creator: [String] = []
    var rights: String?
    var description: String?
    var title: String?
    /// PhotoLab S6: xmp:MetadataDate (seconds since 1970), when the sidecar has one.
    var metadataDate: Double?

    var isEmpty: Bool {
        return rating == nil && label == nil && colorClass == nil && keywords.isEmpty && creator.isEmpty && rights == nil && description == nil && title == nil
    }

    static func == (a: XMPFields, b: XMPFields) -> Bool {
        return a.rating == b.rating && a.label == b.label && a.colorClass == b.colorClass && a.keywords == b.keywords && a.creator == b.creator
            && a.rights == b.rights && a.description == b.description && a.title == b.title
    }
}

/// Small, tolerant XMP reader for sidecars (no XML library needed, no entity expansion beyond the basic five).
enum XMPReader {
    static let maxBytes = 4 * 1024 * 1024

    static func read(path: String) -> XMPFields? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { fh.closeFile() }
        let data = fh.readData(ofLength: maxBytes)
        IOLog.smallRead(path, bytes: Int64(data.count))
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        return parse(text)
    }

    static func parse(_ text: String) -> XMPFields {
        var f = XMPFields()
        if let r = simple(text, "xmp:Rating"), let v = Int(r.trimmingCharacters(in: .whitespaces)) { f.rating = v }
        if let l = simple(text, "xmp:Label"), !l.isEmpty { f.label = l }
        if let c = simple(text, "photomechanic:ColorClass"), let v = Int(c.trimmingCharacters(in: .whitespaces)), v > 0 { f.colorClass = v }
        f.keywords = list(text, "dc:subject")
        f.creator = list(text, "dc:creator")
        f.rights = list(text, "dc:rights").first
        f.description = list(text, "dc:description").first
        f.title = list(text, "dc:title").first
        f.metadataDate = simple(text, "xmp:MetadataDate").flatMap { MetaPlan.xmpDate($0) }
        return f
    }

    /// A simple property written as an attribute (xmp:Rating="3") or element (<xmp:Rating>3</xmp:Rating>).
    static func simple(_ text: String, _ tag: String) -> String? {
        if let r = text.range(of: tag + "=\"") {
            let rest = text[r.upperBound...]
            if let end = rest.index(of: "\"") { return decode(String(rest[..<end])) }
        }
        if let r = text.range(of: tag + "='") {
            let rest = text[r.upperBound...]
            if let end = rest.index(of: "'") { return decode(String(rest[..<end])) }
        }
        if let inner = element(text, tag) {
            let t = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.contains("<") { return decode(t) }
        }
        return nil
    }

    /// The rdf:li values inside <tag>...</tag> (Bag, Seq or Alt).
    static func list(_ text: String, _ tag: String) -> [String] {
        guard let inner = element(text, tag) else { return [] }
        var out: [String] = []
        var rest = Substring(inner)
        while let open = rest.range(of: "<rdf:li") {
            guard let gt = rest[open.upperBound...].index(of: ">") else { break }
            let selfClosing = gt > rest.startIndex && rest[rest.index(before: gt)] == "/"
            let after = rest.index(after: gt)
            if selfClosing { rest = rest[after...]; continue }
            guard let close = rest[after...].range(of: "</rdf:li>") else { break }
            let v = decode(String(rest[after..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines))
            if !v.isEmpty { out.append(v) }
            rest = rest[close.upperBound...]
        }
        return out
    }

    private static func element(_ text: String, _ tag: String) -> String? {
        var search = Substring(text)
        while let open = search.range(of: "<" + tag) {
            let after = open.upperBound
            guard after < search.endIndex else { return nil }
            let c = search[after]
            // Must be the whole tag name: "<dc:subject>" or "<dc:subject attr...", not "<dc:subjectX".
            if c == ">" || c == " " || c == "\n" || c == "\t" || c == "\r" {
                guard let gt = search[after...].index(of: ">") else { return nil }
                if search[search.index(before: gt)] == "/" { return "" }
                let bodyStart = search.index(after: gt)
                guard let close = search[bodyStart...].range(of: "</" + tag + ">") else { return nil }
                return String(search[bodyStart..<close.lowerBound])
            }
            search = search[after...]
        }
        return nil
    }

    static func decode(_ s: String) -> String {
        if !s.contains("&") { return s }
        return s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#xA;", with: "\n").replacingOccurrences(of: "&#10;", with: "\n")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// Display formatting for camera values.
enum MetaFormat {
    /// "2026-11-24 10:15" (local time) for a file date.
    static func shortDate(_ t: Double) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    static func shutter(_ seconds: Double) -> String {
        if seconds <= 0 { return "" }
        if seconds >= 0.3 {
            let r = (seconds * 10).rounded() / 10
            return (r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)) + " s"
        }
        return "1/\(Int((1 / seconds).rounded())) s"
    }

    static func aperture(_ f: Double) -> String {
        if f <= 0 { return "" }
        let r = (f * 10).rounded() / 10
        return "f/" + (r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r))
    }

    static func focal(_ mm: Double, equiv35: Double? = nil) -> String {
        if mm <= 0 { return "" }
        let r = (mm * 10).rounded() / 10
        var s = (r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)) + " mm"
        if let e = equiv35, e > 0, Int(e.rounded()) != Int(mm.rounded()) { s += " (\(Int(e.rounded())) mm in 35mm)" }
        return s
    }

    static func exposureBias(_ ev: Double) -> String {
        let r = (ev * 10).rounded() / 10
        if r == 0 { return "0 EV" }
        return (r > 0 ? "+" : "") + String(format: "%.1f", r) + " EV"
    }

    static func aspect(_ w: Int, _ h: Int) -> String {
        if w <= 0 || h <= 0 { return "" }
        func gcd(_ a: Int, _ b: Int) -> Int { return b == 0 ? a : gcd(b, a % b) }
        let g = gcd(w, h)
        let a = w / g, b = h / g
        if a <= 21 && b <= 21 { return "\(a):\(b)" }
        let big = max(w, h), small = min(w, h)
        return String(format: "%.2f:1", Double(big) / Double(small)) + (w >= h ? "" : " (portrait)")
    }

    static func megapixels(_ w: Int, _ h: Int) -> String {
        let mp = Double(w) * Double(h) / 1_000_000
        return String(format: mp >= 10 ? "%.0f MP" : "%.1f MP", mp)
    }

    /// 34.0523, "N" -> 34°03'08.3"N
    static func dms(_ value: Double, _ ref: String) -> String {
        let v = abs(value)
        let d = Int(v)
        let mTotal = (v - Double(d)) * 60
        var m = Int(mTotal)
        var s = (mTotal - Double(m)) * 60
        s = (s * 10).rounded() / 10
        var dd = d
        if s >= 60 { s -= 60; m += 1 }
        if m >= 60 { m -= 60; dd += 1 }
        return String(format: "%d\u{00B0}%02d'%04.1f\"", dd, m, s) + ref
    }

    static func gps(lat: Double, latRef: String, lon: Double, lonRef: String) -> String {
        return dms(lat, latRef) + " " + dms(lon, lonRef)
    }

    /// Signed decimal form for copying into a map: 34.052300, -118.243700
    static func gpsDecimal(lat: Double, latRef: String, lon: Double, lonRef: String) -> String {
        let la = (latRef.uppercased() == "S" ? -1 : 1) * abs(lat)
        let lo = (lonRef.uppercased() == "W" ? -1 : 1) * abs(lon)
        return String(format: "%.6f, %.6f", la, lo)
    }

    static func stars(_ rating: Int) -> String {
        if rating < 0 { return "Rejected" }
        if rating == 0 { return "No stars" }
        let n = min(rating, 5)
        return String(repeating: "\u{2605}", count: n) + String(repeating: "\u{2606}", count: 5 - n) + " (\(n))"
    }
}

/// In-memory cache of extracted metadata, keyed by path and checked against size + modified date
/// so an unchanged file is never read twice and a changed one always is.
final class MetaCache<Value> {
    private struct Slot { let size: Int64; let modified: Double; let value: Value; var used: UInt64 }
    private var slots: [String: Slot] = [:]
    private var clock: UInt64 = 0
    private let limit: Int
    private let lock = NSLock()
    private(set) var hits = 0
    private(set) var misses = 0

    init(limit: Int = 500) { self.limit = limit }

    func get(_ path: String, size: Int64, modified: Double) -> Value? {
        lock.lock(); defer { lock.unlock() }
        clock += 1
        if var s = slots[path], s.size == size, s.modified == modified {
            s.used = clock
            slots[path] = s
            hits += 1
            return s.value
        }
        misses += 1
        return nil
    }

    func put(_ path: String, size: Int64, modified: Double, _ value: Value) {
        lock.lock(); defer { lock.unlock() }
        clock += 1
        slots[path] = Slot(size: size, modified: modified, value: value, used: clock)
        if slots.count > limit {
            let drop = slots.sorted { $0.value.used < $1.value.used }.prefix(slots.count - limit)
            for (k, _) in drop { slots[k] = nil }
        }
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return slots.count }

    func removeAll() { lock.lock(); slots.removeAll(); lock.unlock() }

    /// alpha.95: forget one path (its metadata was just written).
    func remove(_ path: String) { lock.lock(); slots[path] = nil; lock.unlock() }
}

/// One titled block of the inspector: rows of (label, value).
struct MetaSection {
    let title: String
    var rows: [(String, String)]

    init(_ title: String, _ rows: [(String, String)] = []) {
        self.title = title
        self.rows = rows
    }

    mutating func add(_ label: String, _ value: String?) {
        guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return }
        rows.append((label, v))
    }

    /// Plain ASCII lines for logs and "Copy" (label: value), one fact per line.
    var asciiLines: [String] {
        return rows.map { Ascii.clean("\(title) - \($0.0): \($0.1)") }
    }
}

/// Turns ExifTool's JSON (from ExifTool.summaryArguments) into the inspector's sections.
/// Used when macOS itself can't read a file's details (e.g. newer RAW formats on High Sierra).
enum ExifSummary {
    /// Numbers (#) where Find formats the value; text where ExifTool's wording is better (lens names).
    static let tags = ["Make", "Model", "LensModel", "LensID", "Lens", "FocalLength#", "FocalLengthIn35mmFormat#",
                       "FNumber#", "ExposureTime#", "ISO#", "ExposureCompensation#", "ImageWidth#", "ImageHeight#",
                       "GPSLatitude#", "GPSLongitude#", "Rating#", "Label", "Subject", "Keywords", "Creator", "Artist",
                       "By-line", "Copyright", "Rights", "CopyrightNotice", "Description", "Caption-Abstract", "Title",
                       "ObjectName", "DateTimeOriginal", "SerialNumber", "City", "Country"]

    static func sections(fromJSON data: Data) -> [MetaSection]? {
        guard let arr = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [Any],
            let d = arr.first as? [String: Any] else { return nil }
        func str(_ k: String) -> String? {
            guard let v = d[k] else { return nil }
            if let s = v as? String { return s.trimmingCharacters(in: .whitespaces).isEmpty ? nil : s }
            if let a = v as? [Any] { let j = a.map { "\($0)" }.joined(separator: ", "); return j.isEmpty ? nil : j }
            return "\(v)"
        }
        func num(_ k: String) -> Double? {
            if let n = d[k] as? Double { return n }
            if let n = d[k] as? Int { return Double(n) }
            if let n = d[k] as? Int64 { return Double(n) }
            if let n = d[k] as? NSNumber { return n.doubleValue }
            if let s = d[k] as? String { return Double(s) }
            return nil
        }
        var image = MetaSection("Image (via ExifTool)")
        if let w = num("ImageWidth"), let h = num("ImageHeight"), w > 0, h > 0 {
            image.add("Dimensions", "\(Int(w)) x \(Int(h)) pixels")
            image.add("Megapixels", MetaFormat.megapixels(Int(w), Int(h)))
            image.add("Aspect ratio", MetaFormat.aspect(Int(w), Int(h)))
        }
        var camera = MetaSection("Camera (via ExifTool)")
        camera.add("Make", str("Make"))
        camera.add("Model", str("Model"))
        var lens = str("LensModel") ?? str("LensID")
        if lens == nil, let l = str("Lens"), Double(l) == nil { lens = l }
        camera.add("Lens", lens)
        if let f = num("FocalLength"), f > 0 { camera.add("Focal length", MetaFormat.focal(f, equiv35: num("FocalLengthIn35mmFormat"))) }
        if let a = num("FNumber"), a > 0 { camera.add("Aperture", MetaFormat.aperture(a)) }
        if let t = num("ExposureTime"), t > 0 { camera.add("Shutter speed", MetaFormat.shutter(t)) }
        if let i = num("ISO"), i > 0 { camera.add("ISO", "\(Int(i))") }
        if let b = num("ExposureCompensation") { camera.add("Exposure comp.", MetaFormat.exposureBias(b)) }
        camera.add("Taken", str("DateTimeOriginal"))
        camera.add("Serial number", str("SerialNumber"))
        var location = MetaSection("Location (via ExifTool)")
        if let la = num("GPSLatitude"), let lo = num("GPSLongitude") {
            location.add("GPS", MetaFormat.gps(lat: la, latRef: la < 0 ? "S" : "N", lon: lo, lonRef: lo < 0 ? "W" : "E"))
            location.add("Decimal", MetaFormat.gpsDecimal(lat: la, latRef: la < 0 ? "S" : "N", lon: lo, lonRef: lo < 0 ? "W" : "E"))
        }
        location.add("City", str("City"))
        location.add("Country", str("Country"))
        var desc = MetaSection("Description (via ExifTool)")
        if let r = num("Rating"), r != 0 { desc.add("Rating", MetaFormat.stars(Int(r))) }
        desc.add("Label", str("Label"))
        desc.add("Title", str("Title") ?? str("ObjectName"))
        desc.add("Description", str("Description") ?? str("Caption-Abstract"))
        desc.add("Keywords", str("Subject") ?? str("Keywords"))
        desc.add("Creator", str("Creator") ?? str("By-line") ?? str("Artist"))
        desc.add("Copyright", str("Rights") ?? str("CopyrightNotice") ?? str("Copyright"))
        return [image, camera, location, desc].filter { !$0.rows.isEmpty }
    }
}
