// TurnoverPaperwork.swift - Turnover QC plugin (alpha.59): the Paperwork part of Turnover QC and Archive
// Prep 2.2.3 (formerly the Job Paperwork Generator): read a job from its 02 Selects, work out the ten
// job-system fields, count 3-star images. Ported from TQCPaperwork.m / TQCNaming; the plugin only
// reads files (metadata through PhotoLab's ExifTool, star ratings straight from the files' XMP).

import Foundation

enum TQCPaperwork {
    /// The ten fields, in the order the job system uses: (key, label)
    static let fields: [(String, String)] = [
        ("collection_name", "Collection name"), ("org_cont", "OrgCont"), ("specific_location", "Specific location"),
        ("category", "Category"), ("sub_category", "Sub category"), ("description", "Description"), ("date_shot", "dateShot"),
        ("file_count", "Amount of files"), ("creator_name", "Creator name"), ("asset_path", "Asset path")]

    static let imageExtensions: Set<String> = ["dng", "jpg", "jpeg", "psd", "png"]
    static let sourcePriority: [[String]] = [["dng"], ["jpg", "jpeg"], ["psd"], ["png"]]
    /// What PhotoLab's ExifTool is asked for (the app's arguments; "-Location" read as the XMP Location tags).
    static let readArgs = ["-j", "-G1", "-IPTC:SupplementalCategories", "-XMP:SupplementalCategories", "-EXIF:DateTimeOriginal",
                           "-XMP-dc:Creator", "-XMP:Location", "-XMP-iptcCore:Location"]

    static func isSelects(_ name: String) -> Bool {
        return TQC.match("^(\\d+\\s*[ _.-]?\\s*)?selects$", TQC.strip(name), true) != nil
    }

    static func sortedCI(_ items: [String]) -> [String] {
        return items.sorted { a, b in
            let c = a.lowercased().compare(b.lowercased(), options: .literal)
            return c != .orderedSame ? c == .orderedAscending : a.compare(b, options: .literal) == .orderedAscending
        }
    }

    static func listSorted(_ dir: String) -> [String] {
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted { $0.compare($1, options: .literal) == .orderedAscending }
    }

    static func selectsInside(_ folder: String) -> [String] {
        if isSelects(TQC.base(TQC.normPath(folder))) { return [folder] }
        var level = [folder]
        while !level.isEmpty {
            var found: [String] = [], next: [String] = []
            for d in level {
                for n in listSorted(d) {
                    let p = TQC.join(d, n)
                    if n.hasPrefix(".") || !TQC.isDir(p) { continue }
                    if isSelects(n) { found.append(p) } else { next.append(p) }
                }
            }
            if !found.isEmpty { return found }
            level = next
        }
        return []
    }

    static func selectsScope(_ paths: [String]) -> ([String]?, String?) {
        var roots: [String] = []
        for item in paths {
            if TQC.isDir(item) {
                let parts = TQC.normPath(item).components(separatedBy: "/")
                if parts.dropLast().contains(where: { isSelects($0) }) { roots.append(item); continue }
                let found = selectsInside(item)
                if found.isEmpty {
                    return (nil, "No \u{201C}02 Selects\u{201D} folder was found in \u{201C}\(TQC.base(TQC.normPath(item)))\u{201D}. Drop the job folder or its 02 Selects folder.")
                }
                roots += found
            } else {
                roots.append(item)
            }
        }
        let dirs = Array(Set(roots.filter { TQC.isDir($0) })).sorted()
        if dirs.count > 1 {
            var common = TQC.normPath(dirs[0]).components(separatedBy: "/")
            for d in dirs {
                let p = TQC.normPath(d).components(separatedBy: "/")
                var i = 0
                while i < common.count && i < p.count && common[i] == p[i] { i += 1 }
                common = Array(common.prefix(i))
            }
            let base = TQC.dir(common.joined(separator: "/"))
            let shown = dirs.map { TQC.relPath($0, base.isEmpty ? "/" : base) }
            return (nil, "More than one 02 Selects folder was found (\(shown.joined(separator: ", "))). Drop one job at a time.")
        }
        return (roots, nil)
    }

    static func supported(_ name: String) -> Bool { return !name.hasPrefix(".") && imageExtensions.contains(TQC.extLower(name)) }

    static func findImages(_ roots: [String]) -> (images: [String], seen: Int) {
        var found = Set<String>()
        var seen = 0
        func walk(_ dir: String) {
            for n in listSorted(dir) {
                let p = TQC.join(dir, n)
                if TQC.isDir(p) { if !n.hasPrefix(".") { walk(p) } } else { seen += 1; if supported(n) { found.insert(p) } }
            }
        }
        for item in roots {
            if TQC.isDir(item) { walk(item) } else if TQC.isFile(item) { seen += 1; if supported(TQC.base(item)) { found.insert(item) } }
        }
        return (sortedCI(Array(found)), seen)
    }

    static func pickSource(_ images: [String]) -> String? {
        for exts in sourcePriority {
            let hits = images.filter { exts.contains(TQC.extLower($0)) }
            if !hits.isEmpty { return sortedCI(hits)[0] }
        }
        return nil
    }

    static func safeFilename(_ name: String) -> String {
        guard let rx = TQC.regex("[\\\\/:*?\"<>|]+") else { return name }
        return rx.stringByReplacingMatches(in: name, options: [], range: NSRange(location: 0, length: (name as NSString).length), withTemplate: "-")
    }

    // MARK: metadata

    static func asList(_ v: Any?) -> [String] {
        guard let v = v, !(v is NSNull) else { return [] }
        let items = v as? [Any] ?? [v]
        return items.map { TQC.strip(TQC.str($0)) }.filter { !$0.isEmpty }
    }

    /// A tag by name whatever group ExifTool gave it; groups in `preferred` first; the first non-empty wins.
    static func tagValues(_ meta: [String: Any], _ tag: String, _ preferred: [String]) -> [String] {
        func rank(_ key: String) -> Int {
            let group = key.components(separatedBy: ":").first ?? ""
            for (i, p) in preferred.enumerated() where group.hasPrefix(p) { return i }
            return preferred.count
        }
        let keys = meta.keys.filter { $0.components(separatedBy: ":").last == tag }.sorted()
        let ranked = keys.enumerated().sorted { a, b in rank(a.element) != rank(b.element) ? rank(a.element) < rank(b.element) : a.offset < b.offset }
        for (_, k) in ranked { let v = asList(meta[k]); if !v.isEmpty { return v } }
        return []
    }

    // MARK: the naming convention (TQCNaming)

    static func date(_ table: [(String, String)], _ key: String, _ y: String, _ m: String, _ d: String) -> String {
        let pattern = TQCSettings.pattern(key, in: table) ?? table[0].1
        let yy = y.count >= 2 ? String(y.suffix(2)) : y
        return pattern.replacingOccurrences(of: "{Y}", with: y).replacingOccurrences(of: "{y}", with: yy)
            .replacingOccurrences(of: "{M}", with: m).replacingOccurrences(of: "{D}", with: d)
    }

    static func buildNames(cat1 c1: String, cat2: String, cat3: String, year: String, month: String, day: String,
                           conf: [String: Any]) -> ([String: String]?, String?) {
        let pw = conf["paperwork"] as? [String: Any] ?? [:], el = conf["elvis"] as? [String: Any] ?? [:]
        let rules = conf["supp_cat_1"] as? [String: Any] ?? [:]
        guard let hit = TQCSuppCat.classify(c1, rules: rules) else {
            var why = ""
            if let problem = TQCSuppCat.validate(c1, rules: rules) {
                let lead = "isn\u{2019}t an allowed category"
                if problem.text.hasPrefix(lead) { why = TQC.rstripChars(String(problem.text.dropFirst(lead.count)), ".") }
                else { why = " (it \(TQC.rstripChars(problem.text, ".")))" }
            }
            return (nil, "Supplemental Category 1 is \u{201C}\(c1)\u{201D}, which is not an accepted category\(why). Fix it in the files (Turnover QC can do it), or add it in the Turnover QC app\u{2019}s Settings if it\u{2019}s a new category.")
        }
        let key = hit.0, cat1 = hit.1
        let folder = TQC.str((el["folders"] as? [String: Any])?[key])
        if folder.isEmpty {
            return (nil, "No Elvis folder is set for the category \u{201C}\(cat1)\u{201D} (\(TQCSuppCat.ruleLabel(key))), so the Asset path can\u{2019}t be made. Set it in the Turnover QC app\u{2019}s Settings \u{203A} Elvis folders.")
        }
        var parts = [date(TQCSettings.dateFormats, TQC.str(pw["date_format"]), year, month, day), cat1, cat2]
        if !cat3.isEmpty && ((pw["include_cat3"] as? NSNumber)?.boolValue ?? false) { parts.append(cat3) }
        let collection = parts.joined(separator: TQC.str(pw["separator"]))
        let yearFolder = (el["year_folder"] as? NSNumber)?.boolValue ?? false
        let directory = [TQC.str(el["root"]), folder, yearFolder ? year : ""].filter { !$0.isEmpty }.joined(separator: "/")
        let rule = TQC.str(pw["description"])
        let desc = rule == "cat2" ? cat2 : rule == "cat3" ? cat3 : (cat3.isEmpty ? cat2 : cat3)
        return (["category": cat1, "collection_name": collection, "org_cont": TQC.str(pw["org_cont"]), "description": desc,
                 "date_shot": date(TQCSettings.shotDateFormats, TQC.str(pw["shot_date_format"]), year, month, day),
                 "elvis_directory": directory, "asset_path": "\(directory)/\(collection).collection"], nil)
    }

    static func buildJob(_ meta: [String: Any], count: Int, source: String, conf: [String: Any]) -> ([String: Any]?, String?) {
        let categories = tagValues(meta, "SupplementalCategories", ["XMP", "IPTC"])
        let location = tagValues(meta, "Location", ["XMP-iptcCore"])
        let creator = tagValues(meta, "Creator", ["XMP-dc"])
        let rawDate = tagValues(meta, "DateTimeOriginal", ["ExifIFD", "IFD0"])
        let cat1 = categories.count > 0 ? categories[0] : "", cat2 = categories.count > 1 ? categories[1] : ""
        let cat3 = categories.count > 2 ? categories[2] : ""
        let loc = location.first ?? "", who = creator.joined(separator: ", ")
        let d0 = rawDate.first ?? ""
        let dm = d0.isEmpty ? nil : TQC.match("^\\s*(\\d{4})[:\\-/](\\d{2})[:\\-/](\\d{2})", d0)
        var missing: [String] = []
        if cat1.isEmpty { missing.append("Supplemental Category 1") }
        if cat2.isEmpty { missing.append("Supplemental Category 2") }
        if loc.isEmpty { missing.append("Location (Sublocation)") }
        if who.isEmpty { missing.append("Creator") }
        if dm == nil { missing.append("Date Time Original") }
        if !missing.isEmpty { return (nil, "Incomplete metadata. \(source) is missing: \(missing.joined(separator: ", ")).") }
        let (names, err) = buildNames(cat1: cat1, cat2: cat2, cat3: cat3, year: TQC.group(dm!, d0, 1), month: TQC.group(dm!, d0, 2),
                                      day: TQC.group(dm!, d0, 3), conf: conf)
        guard let n = names else { return (nil, err) }
        return (["collection_name": n["collection_name"]!, "org_cont": n["org_cont"]!, "specific_location": loc,
                 "category": n["category"]!, "sub_category": cat2, "description": n["description"]!, "date_shot": n["date_shot"]!,
                 "file_count": count, "creator_name": who, "asset_path": n["asset_path"]!], nil)
    }

    // MARK: star ratings (read straight from the files)

    private static func read(_ f: FileHandle, _ at: UInt64, _ n: Int) -> [UInt8] {
        f.seek(toFileOffset: at)
        return [UInt8](f.readData(ofLength: n))
    }
    private static func u16(_ b: [UInt8], _ o: Int, _ le: Bool) -> Int { return le ? Int(b[o]) | Int(b[o + 1]) << 8 : Int(b[o]) << 8 | Int(b[o + 1]) }
    private static func u32(_ b: [UInt8], _ o: Int, _ le: Bool) -> Int {
        return le ? Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24
                  : Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3])
    }
    private static func decode(_ d: [UInt8]) -> String? {
        return String(bytes: d, encoding: .utf8) ?? String(bytes: d, encoding: .isoLatin1)
    }

    /// DNG is a TIFF file: tag 700 in the first IFD holds the XMP packet.
    static func tiffXMP(_ path: String) -> String? {
        guard let f = FileHandle(forReadingAtPath: path) else { return nil }
        defer { f.closeFile() }
        let h = read(f, 0, 8)
        guard h.count == 8 else { return nil }
        let le = h[0] == 0x49 && h[1] == 0x49, be = h[0] == 0x4D && h[1] == 0x4D
        guard le || be, u16(h, 2, le) == 42 else { return nil }
        let ifd = u32(h, 4, le)
        let cnt = read(f, UInt64(ifd), 2)
        guard cnt.count == 2 else { return nil }
        let n = u16(cnt, 0, le)
        let e = read(f, UInt64(ifd + 2), n * 12)
        for i in 0..<n where i * 12 + 12 <= e.count {
            let tag = u16(e, i * 12, le), count = u32(e, i * 12 + 4, le), off = u32(e, i * 12 + 8, le)
            if tag == 700 && count > 4 && count < 8_000_000 { return decode(read(f, UInt64(off), count)) }
        }
        return nil
    }

    /// JPEG: the header segments up to the XMP (APP1) one.
    static func jpegXMP(_ path: String) -> String? {
        guard let f = FileHandle(forReadingAtPath: path) else { return nil }
        defer { f.closeFile() }
        let xsig = Array("http://ns.adobe.com/xap/1.0/".utf8) + [0]
        let soi = read(f, 0, 2)
        guard soi.count == 2, soi[0] == 0xFF, soi[1] == 0xD8 else { return nil }
        var pos: UInt64 = 2
        for _ in 0..<300 {
            let h = read(f, pos, 4)
            if h.count < 4 || h[0] != 0xFF { break }
            let marker = h[1]
            if marker == 0xDA || marker == 0xD9 { break }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { pos += 2; continue }
            let length = Int(h[2]) << 8 | Int(h[3])
            if marker == 0xE1 && length > xsig.count + 2 {
                let seg = read(f, pos + 4, length - 2)
                if seg.count >= xsig.count && Array(seg.prefix(xsig.count)) == xsig { return decode(Array(seg.dropFirst(xsig.count))) }
            }
            pos += 2 + UInt64(length)
        }
        return nil
    }

    static func rating(_ xml: String?) -> Int? {
        guard let x = xml, !x.isEmpty else { return nil }
        let m = TQC.match("\\b(?:xmp|xap):Rating\\s*=\\s*[\"'](-?\\d+)[\"']", x) ?? TQC.match("<(?:xmp|xap):Rating>\\s*(-?\\d+)\\s*</", x)
        return m.flatMap { Int(TQC.group($0, x, 1)) }
    }

    static func scanRatings(_ files: [String], dng: Bool, progress: (String) -> Void) -> (rated: Int, three: Int, unreadable: Int) {
        var rated = 0, three = 0, unreadable = 0
        for (i, p) in files.enumerated() {
            if !FileManager.default.isReadableFile(atPath: p) { unreadable += 1 } else if let r = rating(dng ? tiffXMP(p) : jpegXMP(p)) {
                if r > 0 { rated += 1 }
                if r == 3 { three += 1 }
            }
            if (i + 1) % 16 == 0 || i + 1 == files.count {
                progress("Reading star ratings from \(dng ? "DNG" : "JPG")s\u{2026} \(i + 1) / \(files.count)")
            }
        }
        return (rated, three, unreadable)
    }

    /// 3-star images from ONE file type, so nothing is counted twice: DNGs if any carry a rating, else JPGs.
    static func countThreeStar(_ images: [String], progress: (String) -> Void) -> (count: Int, source: String, unreadable: Int) {
        let dngs = images.filter { TQC.extLower($0) == "dng" }, jpgs = images.filter { ["jpg", "jpeg"].contains(TQC.extLower($0)) }
        var unreadable = 0
        if !dngs.isEmpty {
            let r = scanRatings(dngs, dng: true, progress: progress)
            if r.rated > 0 { return (r.three, "DNG", r.unreadable) }
            unreadable += r.unreadable
        }
        if !jpgs.isEmpty {
            let r = scanRatings(jpgs, dng: false, progress: progress)
            if r.rated > 0 { return (r.three, "JPG", r.unreadable) }
            unreadable += r.unreadable
        }
        return (0, "", unreadable)
    }

    static func describeStars(_ s: (count: Int, source: String, unreadable: Int)) -> String {
        var t = s.source.isEmpty ? "0  (no star ratings found in DNG or JPG files)" : "\(s.count)  (counted from \(s.source) ratings)"
        if s.unreadable > 0 { t += "  - \(s.unreadable) file(s) could not be read" }
        return t
    }

    // MARK: the whole job

    /// readMeta: the ExifTool record of one file (through PhotoLab), or nil.
    static func analyze(_ pathsIn: [String], conf: [String: Any], readMeta: (String) -> [String: Any]?,
                        progress: @escaping (String) -> Void) -> ([String: Any]?, String?) {
        let paths = pathsIn.filter { !$0.isEmpty }
        if paths.isEmpty { return (nil, "Nothing was received. Drop the job folder (for example 02 Selects).") }
        for p in paths where !FileManager.default.fileExists(atPath: p) {
            return (nil, "\(TQC.base(p)) can\u{2019}t be found. If it\u{2019}s on a server, check the share is still connected.")
        }
        let (r, err) = selectsScope(paths)
        guard let roots = r else { return (nil, err) }
        progress("Scanning 02 Selects\u{2026}")
        let (images, seen) = findImages(roots)
        if images.isEmpty {
            return (nil, "No supported image files (DNG, JPG, PSD, PNG) were found in 02 Selects (\(seen) file\(seen == 1 ? "" : "s") checked, including every subfolder).")
        }
        let source = pickSource(images)!
        progress("Found \(images.count) image files. Reading metadata from \(TQC.base(source))\u{2026}")
        guard let meta = readMeta(source) else {
            return (nil, "Metadata could not be read from \(TQC.base(source)) (ExifTool returned no usable data).")
        }
        let (j, e) = buildJob(meta, count: images.count, source: TQC.base(source), conf: conf)
        guard var job = j else { return (nil, e) }
        let stars = countThreeStar(images, progress: progress)
        job["three_star_count"] = stars.count
        job["three_star_source"] = stars.source
        job["three_star_text"] = describeStars(stars)
        let sel = roots.first { TQC.isDir($0) }
        job["source_file"] = sel.map { TQC.relPath(source, TQC.dir(TQC.normPath($0))) } ?? TQC.base(source)
        job["dropped"] = paths
        return (job, nil)
    }

    static func jobRoot(for folder: String?) -> String? {
        guard let f = folder, !f.isEmpty else { return nil }
        var p = f
        for _ in 0..<6 {
            if TQC.isDir(p), listSorted(p).contains(where: { isSelects($0) }) { return p }
            let parent = TQC.dir(p)
            if parent.isEmpty || parent == p { break }
            p = parent
        }
        return f
    }

    static let templateNames = ["Turnover.pdf", "Archive.pdf", "Alert.pdf"]

    static func templateValues(_ job: [String: Any]) -> [String: [String: String]] {
        let collection = TQC.str(job["collection_name"]), date = TQC.str(job["date_shot"]), asset = TQC.str(job["asset_path"])
        // The Alert form wants a line break after the last slash of the asset path.
        var dir = "", file = asset
        if let r = asset.range(of: "/", options: .backwards) { dir = String(asset[..<r.lowerBound]); file = String(asset[r.upperBound...]) }
        return ["Turnover.pdf": ["turnover_job": collection, "turnover_name": TQC.str(job["creator_name"]), "turnover_date": date],
                "Archive.pdf": ["archive_name": collection, "archive_date": date],
                "Alert.pdf": ["alert_date": date, "alert_collection": collection, "alert_directory": "\(dir)/\n\(file)"]]
    }

    // MARK: where the templates are, where the PDF goes (as the app)

    static var jpgSettingsPath: String { return TQC.join(NSHomeDirectory(), "Library/Application Support/Job Paperwork Generator/settings.json") }
    static var defaultTemplatesDir: String { return TQC.join(NSHomeDirectory(), "Desktop/Job Paperwork Templates") }

    static func jpgSettings() -> [String: Any] {
        guard let d = FileManager.default.contents(atPath: jpgSettingsPath) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any] ?? [:]
    }

    static var templatesDir: String {
        let d = TQC.str(jpgSettings()["templates_dir"])
        return d.isEmpty ? defaultTemplatesDir : d
    }

    /// The new settings.json text with this templates folder (nil = the default).
    static func jpgSettingsText(templatesDir dir: String?) -> String {
        var s = jpgSettings()
        if let d = dir, !d.isEmpty, TQC.normPath(d) != TQC.normPath(defaultTemplatesDir) { s["templates_dir"] = d } else { s.removeValue(forKey: "templates_dir") }
        let data = (try? JSONSerialization.data(withJSONObject: s, options: [.prettyPrinted])) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    static var outputDir: String {
        let d = TQC.join(NSHomeDirectory(), "Downloads")
        return TQC.isDir(d) ? d : TQC.join(NSHomeDirectory(), "Desktop")
    }
}
