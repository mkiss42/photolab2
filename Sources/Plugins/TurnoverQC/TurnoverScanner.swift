// TurnoverScanner.swift
// Turnover QC (alpha.47): scanning a job folder and listing what needs attention, ported from the
// Turnover QC app (TQCScanner): folder structure, #####FILL##### placeholders, illegal characters in
// names, paths too long for the archive PC, Supp Cat problems, empty required fields, raws without a
// sidecar, camera JPGs without a raw, unreadable files and possible spelling mistakes.
// Read-only: the scan lists folders and reads metadata; it never changes a file.

import Foundation

final class TQCIssue {
    let key: String
    let kind: String
    let title: String
    let message: String
    /// Relative to the job folder's parent.
    let files: [String]
    var data: [String: Any]
    var resolved = false
    var resolution = ""

    init(_ key: String, _ kind: String, _ title: String, _ message: String, files: [String] = [], data: [String: Any] = [:]) {
        self.key = key; self.kind = kind; self.title = title; self.message = message; self.files = files; self.data = data
    }
    var blocking: Bool { return TQCScanner.isBlocking(kind) }
    func resolve(_ text: String) { resolved = true; resolution = text }
    func reopen() { resolved = false; resolution = "" }
}

final class TQCRawItem {
    let path: String
    var sidecar: String?
    var jpgs: [String] = []
    init(_ p: String) { path = p }
}

final class TQCFileMeta {
    let path: String
    let source: String
    let rec: [String: Any]
    var fieldOrder: [String] = []
    var fields: [String: String] = [:]
    init(path: String, source: String, rec: [String: Any]) { self.path = path; self.source = source; self.rec = rec }
}

final class TQCScanResult {
    let root: String
    let rawsDir: String
    let selectsDir: String
    var raws: [TQCRawItem] = []
    var orphanJpgs: [String] = []
    var selects: [String] = []
    var allEntries: [(path: String, isDir: Bool)] = []
    var meta: [String: TQCFileMeta] = [:]
    /// alpha.131: the camera JPGs' metadata (the "out of step with its raw" check).
    var jpgMeta: [String: TQCFileMeta] = [:]
    private(set) var issueOrder: [String] = []
    private(set) var issues: [String: TQCIssue] = [:]

    init(root: String) {
        self.root = root
        rawsDir = TQC.join(root, TQCConfig.rawsFolder)
        selectsDir = TQC.join(root, TQCConfig.selectsFolder)
    }
    func rel(_ p: String) -> String { return TQC.relPath(p, TQC.dir(root)) }
    func add(_ i: TQCIssue) {
        if issues[i.key] == nil { issueOrder.append(i.key) }
        issues[i.key] = i
    }
    var allIssues: [TQCIssue] { return issueOrder.compactMap { issues[$0] } }
    var openIssues: [TQCIssue] { return allIssues.filter { !$0.resolved } }
    func issues(ofKind k: String) -> [TQCIssue] { return allIssues.filter { $0.kind == k } }
    var counts: (raws: Int, sidecars: Int, jpgs: Int, selects: Int) {
        return (raws.count, raws.filter { $0.sidecar != nil }.count, raws.reduce(0) { $0 + $1.jpgs.count }, selects.count)
    }
}

enum TQCScanner {
    static let sep = " \u{203A} "
    static let kinds = ["structure", "stars", "fill", "name", "pathlen", "suppcat", "empty", "typo", "sidecar", "orphan", "sync", "read"]

    static func kindTitle(_ k: String) -> String {
        switch k {
        case "structure": return "Job folder structure"
        case "stars": return "No 3-star selects"
        case "fill": return "#####FILL##### placeholders"
        case "name": return "Illegal characters in names"
        case "pathlen": return "Paths over \(TQCConfig.maxPathLength) characters"
        case "suppcat": return "Supp Cat problems"
        case "empty": return "Empty metadata fields"
        case "typo": return "Possible spelling mistakes"
        case "sidecar": return "Raws without an XMP sidecar"
        case "orphan": return "Camera JPGs without a matching raw"
        case "read": return "Files ExifTool could not read"
        case "sync": return "Camera JPGs out of step with their raw"
        default: return k
        }
    }
    static func kindNav(_ k: String) -> String {
        switch k {
        case "structure": return "Folder structure"
        case "stars": return "3-star selects"
        case "fill": return "FILL placeholders"
        case "name": return "Illegal names"
        case "pathlen": return "Long paths"
        case "suppcat": return "Supp Cats"
        case "empty": return "Empty fields"
        case "typo": return "Spelling"
        case "sidecar": return "Missing sidecars"
        case "orphan": return "Unmatched JPGs"
        case "read": return "Unreadable files"
        case "sync": return "JPGs out of step"
        default: return k
        }
    }
    /// Must be fixed before archiving (the others need a confirmation).
    static func isBlocking(_ k: String) -> Bool { return ["fill", "name", "pathlen", "suppcat", "stars"].contains(k) }

    /// alpha.170 (user): the selects need 3-star ratings - the Basics points and the paperwork count them.
    /// `rateable`: DNG/JPG pictures in 02 Selects; `threeStars`: how many carry 3 stars. nil = nothing to say.
    static func threeStarIssue(rateable: Int, threeStars: Int) -> TQCIssue? {
        guard rateable > 0, threeStars == 0 else { return nil }
        let sel = TQCConfig.selectsFolder
        return TQCIssue("stars:none", "stars", "No 3-star pictures in \u{201C}\(sel)\u{201D}",
                        "None of the \(rateable) picture(s) in \u{201C}\(sel)\u{201D} has a 3-star rating. The next steps count on them (the Basics Dashboard's points, the paperwork). Give your selected shots 3 stars - in PhotoLab: open \u{201C}\(sel)\u{201D}, select them and press 3 - then Rescan.")
    }

    static let suppCatTags = ["XMP-photoshop:SupplementalCategories", "IPTC:SupplementalCategories"]

    static func looksLikeJobSubfolder(_ path: String) -> Bool {
        let b = TQC.base(TQC.normPath(path))
        return b == TQCConfig.rawsFolder || b == TQCConfig.selectsFolder
    }

    /// The job folder a path belongs to: itself if it holds "01 Raws" or "02 Selects", else the nearest
    /// folder above that does (picked files, a subfolder); nil when none does.
    static func jobRoot(for path: String) -> String? {
        var p = TQC.normPath(path)
        if !TQC.isDir(p) { p = TQC.dir(p) }
        while p.count > 1 {
            if looksLikeJobSubfolder(p) { return TQC.dir(p) }
            if TQC.isDir(TQC.join(p, TQCConfig.rawsFolder)) || TQC.isDir(TQC.join(p, TQCConfig.selectsFolder)) { return p }
            let up = TQC.dir(p)
            if up == p { break }
            p = up
        }
        return nil
    }

    private static func ignored(_ name: String) -> Bool { return TQCConfig.ignoreNames.contains(name) || name.hasPrefix(".") }

    /// os.walk with ignored names removed; dirs and files sorted; symlinked folders listed, not entered.
    @discardableResult
    private static func walk(_ top: String, stop: (() -> Bool)?, _ body: (String, [String], [String]) -> Void) -> Bool {
        let fm = FileManager.default
        var dirs: [String] = [], files: [String] = []
        var links = Set<String>()
        for n in TQC.sortedNames((try? fm.contentsOfDirectory(atPath: top)) ?? []) {
            let p = TQC.join(top, n)
            var isDir: ObjCBool = false
            if !fm.fileExists(atPath: p, isDirectory: &isDir) { files.append(n); continue }   // broken link: a "file"
            if isDir.boolValue {
                dirs.append(n)
                if let t = (try? fm.attributesOfItem(atPath: p))?[.type] as? FileAttributeType, t == .typeSymbolicLink { links.insert(p) }
            } else {
                files.append(n)
            }
        }
        if stop?() == true { return false }
        let d2 = dirs.filter { !ignored($0) }, f2 = files.filter { !ignored($0) }
        body(top, d2, f2)
        for d in d2 {
            let p = TQC.join(top, d)
            if links.contains(p) { continue }
            if !walk(p, stop: stop, body) { return false }
        }
        return true
    }

    private static func snippet(_ text: String, _ word: String) -> String {
        let width = 60
        let ns = text as NSString
        guard let m = TQC.match("(?<![\\w'])" + TQC.escapeRegex(word) + "(?![\\w])", text) else {
            return ns.length > width ? ns.substring(to: width) : text
        }
        let a = max(0, m.range.location - width / 2)
        let b = min(ns.length, m.range.location + m.range.length + width / 2)
        return (a > 0 ? "\u{2026}" : "") + ns.substring(with: NSRange(location: a, length: b - a)) + (b < ns.length ? "\u{2026}" : "")
    }

    private static func findFill(_ value: Any?, _ path: String, _ out: inout [(String, String)]) {
        guard let value = value, !(value is NSNull) else { return }
        if let d = value as? [String: Any] {
            for k in d.keys.sorted() { findFill(d[k], path + "/" + k, &out) }
        } else if let a = value as? [Any] {
            for v in a { findFill(v, path, &out) }
        } else if let s = value as? String, TQC.match(TQCConfig.fillPattern, s, true) != nil {
            out.append((path, s))
        }
    }

    static func illegalChars(_ name: String, isFile: Bool) -> [String] {
        let illegal = TQCConfig.illegalFilenameChars
        let part = isFile ? TQC.baseNoExt(name) : name
        var bad = Set<String>()
        for c in part where illegal.contains(c) { bad.insert(String(c)) }
        if isFile && name.contains(".") {
            for c in TQC.extLower(name) where illegal.contains(c) { bad.insert(String(c)) }
        }
        if name != TQC.strip(name) { bad.insert("leading/trailing space") }
        return TQC.sortedNames(Array(bad))
    }

    static func proposedName(_ name: String, isFile: Bool) -> String {
        let illegal = TQCConfig.illegalFilenameChars
        var base = name
        var ext: String? = nil
        if isFile && name.contains(".") {
            base = TQC.baseNoExt(name)
            ext = String(name.dropFirst(base.count + 1))
        }
        let marker: Character = "\u{E000}"
        var b = ""
        for c in TQC.strip(base) { b.append(illegal.contains(c) ? marker : c) }
        var out = b
        if let rx = TQC.regex("^[\\s\\uE000]+|[\\s\\uE000]+$") {
            out = rx.stringByReplacingMatches(in: out, options: [], range: NSRange(location: 0, length: (out as NSString).length), withTemplate: "")
        }
        if let rx = TQC.regex("\\s*\\uE000[\\s\\uE000]*") {
            out = rx.stringByReplacingMatches(in: out, options: [], range: NSRange(location: 0, length: (out as NSString).length),
                                              withTemplate: NSRegularExpression.escapedTemplate(for: TQCConfig.filenameReplacement))
        }
        if out.isEmpty { out = "untitled" }
        if let e = ext { return out + "." + String(e.filter { !illegal.contains($0) }) }
        return out
    }

    static func pathLength(_ path: String, root: String) -> Int {
        return TQCConfig.archivePathPrefixLength + TQC.relPath(path, TQC.dir(root)).precomposedStringWithCanonicalMapping.utf16.count
    }

    static func parseSource(_ src: String) -> (tag: String, member: String, index: Int)? {
        guard let m = TQC.match("^([^/\\[]+)(?:/(\\w+))?(?:\\[(\\d+)\\])?$", src) else { return nil }
        let idx = TQC.group(m, src, 3)
        return (TQC.group(m, src, 1), TQC.group(m, src, 2), idx.isEmpty ? -1 : (Int(idx) ?? -1))
    }

    static func resolveSource(_ src: String, _ rec: [String: Any]) -> Any? {
        guard let (tag, member, idx) = parseSource(src) else { return nil }
        var v: Any? = rec[tag]
        if TQC.isNull(v) { return nil }
        if !member.isEmpty {
            if let a = v as? [Any] { v = a.first }
            v = (v as? [String: Any])?[member]
            if TQC.isNull(v) { v = nil }
        }
        if idx >= 0 {
            let lst: [Any] = (v as? [Any]) ?? (v.map { [$0] } ?? [])
            v = idx < lst.count ? lst[idx] : nil
            if TQC.isNull(v) { v = nil }
        }
        return v
    }

    /// alpha.131: the labels whose values differ between a raw and its camera JPG.
    static func outOfStep(_ a: TQCFileMeta, _ b: TQCFileMeta) -> [String] {
        var labels = a.fieldOrder
        for l in b.fieldOrder where !labels.contains(l) { labels.append(l) }
        return labels.filter { (a.fields[$0] ?? "") != (b.fields[$0] ?? "") }
    }

    /// PhotoLab S6: the metadata dates when both have one, else the file dates. Ties: the raw.
    static func isNewer(_ aDate: Double?, _ aModified: Double, than bDate: Double?, _ bModified: Double) -> Bool {
        if let x = aDate, let y = bDate { return x >= y }
        return aModified >= bModified
    }

    static func modified(_ path: String) -> Double {
        let d = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        return d?.timeIntervalSince1970 ?? 0
    }

    /// An XMP / ExifTool date ("2026-11-27T10:30:00+01:00", "2026:11:27 10:30:00Z") as seconds, nil if none.
    static func metaDate(_ v: Any?) -> Double? {
        let t = TQC.str(v).trimmingCharacters(in: .whitespaces)
        let pattern = "^([0-9]{4})[-:]([0-9]{2})[-:]([0-9]{2})[T ]([0-9]{2}):([0-9]{2})(?::([0-9]{2}))?(?:\\.[0-9]+)?(Z|[+-][0-9]{2}:?[0-9]{2})?"
        guard let re = try? NSRegularExpression(pattern: pattern, options: []),
            let m = re.firstMatch(in: t, options: [], range: NSRange(location: 0, length: (t as NSString).length)) else { return nil }
        func part(_ i: Int) -> String? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : (t as NSString).substring(with: r)
        }
        var c = DateComponents()
        c.year = Int(part(1) ?? ""); c.month = Int(part(2) ?? ""); c.day = Int(part(3) ?? "")
        c.hour = Int(part(4) ?? ""); c.minute = Int(part(5) ?? ""); c.second = Int(part(6) ?? "0")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let d = cal.date(from: c) else { return nil }
        var offset = 0
        if let z = part(7), z != "Z" {
            let digits = z.dropFirst().replacingOccurrences(of: ":", with: "")
            let h = Int(digits.prefix(2)) ?? 0, mi = Int(digits.suffix(2)) ?? 0
            offset = (h * 3600 + mi * 60) * (z.hasPrefix("-") ? -1 : 1)
        }
        return d.timeIntervalSince1970 - Double(offset)
    }

    static func extractFields(_ fm: TQCFileMeta) {
        let rec = fm.rec
        func put(_ label: String, _ val: String) {
            if fm.fields[label] == nil { fm.fieldOrder.append(label) }
            fm.fields[label] = val
        }
        for f in TQCConfig.fields {
            var val = ""
            for src in f.sources {
                val = TQC.toText(resolveSource(src, rec))
                if !val.isEmpty { break }
            }
            put(f.label, val)
        }
        var lc: Any? = rec[TQCConfig.locationCreatedTag]
        if let a = lc as? [Any] { lc = a.first }
        let lcd = lc as? [String: Any] ?? [:]
        for m in TQCConfig.locationMembers { put(TQCConfig.locationCreatedLabel + sep + m.label, TQC.toText(lcd[m.member])) }
        var ls: Any? = rec[TQCConfig.locationShownTag]
        if let d = ls as? [String: Any] { ls = [d] }
        let rows = (ls as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        put(TQCConfig.locationShownLabel, rows.isEmpty ? "" : "\(rows.count) row(s)")
        for (i, r) in rows.enumerated() {
            for m in TQCConfig.locationShownMembers { put("\(TQCConfig.locationShownLabel) (row \(i + 1))" + sep + m.label, TQC.toText(r[m.member])) }
        }
    }

    static func requiredLabels(_ fm: TQCFileMeta) -> Set<String> {
        var req = Set(TQCConfig.fields.filter { $0.required }.map { $0.label })
        for m in TQCConfig.locationMembers where m.required { req.insert(TQCConfig.locationCreatedLabel + sep + m.label) }
        if TQCConfig.locationShownRequired { req.insert(TQCConfig.locationShownLabel) }
        let rowPrefix = TQCConfig.locationShownLabel + " (row"
        for label in fm.fieldOrder where label.hasPrefix(rowPrefix) {
            guard let r = label.range(of: "\u{203A}") else { continue }
            let ml = TQC.strip(String(label[r.upperBound...]))
            for m in TQCConfig.locationShownMembers where m.label == ml && m.required { req.insert(label) }
        }
        return req
    }

    private static func tagLabels() -> [String: String?] {
        var out: [String: String?] = [:]
        for f in TQCConfig.fields {
            for src in f.sources {
                if let (tag, member, idx) = parseSource(src), idx < 0, out[tag] == nil { out[tag] = member.isEmpty ? f.label : nil }
            }
        }
        out[TQCConfig.locationCreatedTag] = TQCConfig.locationCreatedLabel
        out[TQCConfig.locationShownTag] = TQCConfig.locationShownLabel
        out["XMP-photoshop:SupplementalCategories"] = "Supp Cats"
        out["IPTC:SupplementalCategories"] = "Supp Cats"
        out["XMP-iptcCore:CreatorContactInfo"] = "Contact Info"
        return out
    }

    static func suppCatList(_ rec: [String: Any]) -> [String] {
        for tag in suppCatTags {
            if let v = rec[tag], !(v is NSNull) { return ((v as? [Any]) ?? [v]).map { TQC.str($0) } }
        }
        return []
    }

    static func suppCatGaps(_ cats: [String]) -> [Int] {
        let filled = cats.enumerated().filter { !TQC.strip($0.element).isEmpty }.map { $0.offset + 1 }
        guard let last = filled.last else { return [] }
        return cats.enumerated().filter { TQC.strip($0.element).isEmpty && $0.offset + 1 < last }.map { $0.offset + 1 }
    }

    /// Reads metadata of files ExifTool must read: (paths, progress(done, total), stop) -> records by
    /// normalised SourceFile.
    typealias ExifRead = ([String], @escaping (Int, Int) -> Void, @escaping () -> Bool) -> [String: [String: Any]]

    /// nil when stopped.
    static func scan(_ rootIn: String, settings: [String: Any], readExif: ExifRead, spell: TQCSpell?,
                     ignoreWords: Set<String> = [], progress: @escaping (String, Double) -> Void = { _, _ in },
                     stop: @escaping () -> Bool = { false }) -> TQCScanResult? {
        let root = TQC.normPath(rootIn)
        let res = TQCScanResult(root: root)
        let rules = settings["supp_cat_1"] as? [String: Any] ?? [:]
        progress("Listing files\u{2026}", 0.02)

        // ---- collect files
        res.allEntries.append((root, true))
        let ok = walk(root, stop: stop) { dirpath, dirnames, filenames in
            for d in dirnames { res.allEntries.append((TQC.join(dirpath, d), true)) }
            for f in filenames { res.allEntries.append((TQC.join(dirpath, f), false)) }
        }
        if !ok { return nil }
        if TQC.isDir(res.rawsDir) {
            walk(res.rawsDir, stop: nil) { dirpath, _, files in
                var lower: [String: String] = [:]
                for f in files { lower[f.lowercased()] = f }
                var byBase: [String: TQCRawItem] = [:]
                for f in files where TQCConfig.rawExtensions.contains(TQC.extLower(f)) {
                    let item = TQCRawItem(TQC.join(dirpath, f))
                    for cand in [TQC.baseNoExt(f) + ".xmp", f + ".xmp"] {
                        if let hit = lower[cand.lowercased()] { item.sidecar = TQC.join(dirpath, hit); break }
                    }
                    res.raws.append(item)
                    let bk = TQC.baseNoExt(f).lowercased()
                    if byBase[bk] == nil { byBase[bk] = item }
                }
                for f in files where TQCConfig.cameraJpgExtensions.contains(TQC.extLower(f)) {
                    let p = TQC.join(dirpath, f)
                    if let item = byBase[TQC.baseNoExt(f).lowercased()] { item.jpgs.append(p) } else { res.orphanJpgs.append(p) }
                }
            }
        }
        if TQC.isDir(res.selectsDir) {
            walk(res.selectsDir, stop: nil) { dirpath, _, files in
                for f in files where TQCConfig.selectExtensions.contains(TQC.extLower(f)) { res.selects.append(TQC.join(dirpath, f)) }
            }
        }
        if stop() { return nil }

        // ---- structure
        let rawsF = TQCConfig.rawsFolder, selF = TQCConfig.selectsFolder
        if !TQC.isDir(res.rawsDir) {
            res.add(TQCIssue("structure:raws", "structure", "No \u{201C}\(rawsF)\u{201D} folder",
                             "This job has no \u{201C}\(rawsF)\u{201D} folder, so there are no raws to prepare. Confirm this is expected."))
        }
        if !TQC.isDir(res.selectsDir) {
            res.add(TQCIssue("structure:selects", "structure", "No \u{201C}\(selF)\u{201D} folder",
                             "This job has no \u{201C}\(selF)\u{201D} folder with deliverables. Confirm this is expected."))
        }
        if TQC.isDir(res.rawsDir) && res.raws.isEmpty {
            res.add(TQCIssue("structure:noraws", "structure", "No camera raw files found", "\u{201C}\(rawsF)\u{201D} contains no camera raw files."))
        }

        // ---- alpha.170 (user): 3-star selects
        if TQC.isDir(res.selectsDir) {
            let rateable = res.selects.filter { ["jpg", "jpeg", "dng"].contains(TQC.extLower($0)) }
            if !rateable.isEmpty {
                progress("Reading the selects\u{2019} star ratings\u{2026}", 0.03)
                let stars = TQCPaperwork.countThreeStar(rateable, progress: { _ in })
                if let i = threeStarIssue(rateable: rateable.count, threeStars: stars.count) { res.add(i) }
            }
        }

        // ---- names
        progress("Checking file and folder names\u{2026}", 0.04)
        var items: [[String: Any]] = []
        for e in res.allEntries {
            let bad = illegalChars(TQC.base(e.path), isFile: !e.isDir)
            if !bad.isEmpty {
                items.append(["path": e.path, "is_dir": e.isDir, "bad": bad, "proposed": proposedName(TQC.base(e.path), isFile: !e.isDir)])
            }
        }
        if !items.isEmpty {
            var chars = Set<String>()
            for it in items { for c in it["bad"] as? [String] ?? [] { chars.insert(c) } }
            let shown = TQC.sortedNames(Array(chars)).map { $0.count == 1 ? TQC.quote($0) : $0 }
            res.add(TQCIssue("name:all", "name", "\(items.count) name(s) with illegal characters",
                             "These file/folder names contain \(shown.joined(separator: " ")). Rename them all with the suggested names, or pick one in the list to give it a name of your own.",
                             files: items.map { res.rel($0["path"] as? String ?? "") }, data: ["items": items]))
        }

        // ---- path length
        var hasFiles = Set<String>()
        for e in res.allEntries where !e.isDir {
            var d = TQC.dir(e.path)
            while d.count >= root.count && !hasFiles.contains(d) {
                hasFiles.insert(d)
                let up = TQC.dir(d)
                if up == d { break }
                d = up
            }
        }
        let limit = TQCConfig.maxPathLength
        var long: [[String: Any]] = []
        for e in res.allEntries {
            if e.isDir && hasFiles.contains(e.path) { continue }      // its files are checked instead
            let n = pathLength(e.path, root: root)
            if n > limit { long.append(["path": e.path, "is_dir": e.isDir, "length": n, "over": n - limit]) }
        }
        if !long.isEmpty {
            let sorted = long.enumerated().sorted { a, b in
                let la = a.element["length"] as? Int ?? 0, lb = b.element["length"] as? Int ?? 0
                return la != lb ? la > lb : a.offset < b.offset
            }.map { $0.element }
            res.add(TQCIssue("pathlen:all", "pathlen", "\(sorted.count) path(s) over \(limit) characters",
                             "These paths would get cut off when archiving on the PC. The longest is \(sorted[0]["length"] ?? 0) characters (\(sorted[0]["over"] ?? 0) over). Shortening the job folder name fixes every path at once; or pick one in the list and shorten its name.",
                             files: sorted.map { res.rel($0["path"] as? String ?? "") }, data: ["items": sorted]))
        }

        // ---- sidecars / orphans
        let noSidecar = res.raws.filter { $0.sidecar == nil }.map { $0.path }
        if !noSidecar.isEmpty {
            res.add(TQCIssue("sidecar:all", "sidecar", "\(noSidecar.count) raw(s) without an XMP sidecar",
                             "No XMP sidecar next to these raws. Their metadata is checked from the raw files themselves and nothing will be embedded into them.",
                             files: noSidecar.map { res.rel($0) }, data: ["paths": noSidecar]))
        }
        if !res.orphanJpgs.isEmpty {
            res.add(TQCIssue("orphan:all", "orphan", "\(res.orphanJpgs.count) camera JPG(s) without a matching raw",
                             "These camera JPGs have no raw file with the same name, so they may be the only copy of those pictures. Choose whether to keep them or delete them during archive prep.",
                             files: res.orphanJpgs.map { res.rel($0) }, data: ["paths": res.orphanJpgs]))
        }

        // ---- metadata
        var targets: [(String, String)] = res.raws.map { ($0.path, $0.sidecar ?? $0.path) }
        targets += res.selects.map { ($0, $0) }
        let totalFiles = Double(max(1, targets.count))
        progress("Reading metadata from \(targets.count) files\u{2026}", 0.08)
        var records: [String: [String: Any]] = [:]
        var needExif: [String] = []
        for (n, t) in targets.enumerated() {
            let source = t.1
            if source.lowercased().hasSuffix(".xmp"), let rec = TQCXMP.readSidecar(source) {
                records[TQC.normPath(source)] = rec
            } else {
                needExif.append(source)
            }
            if (n + 1) % 50 == 0 && stop() { return nil }
            if (n + 1) % 200 == 0 { progress("Reading sidecars\u{2026} \(n + 1) of \(targets.count)", 0.08 + 0.3 * Double(n + 1) / totalFiles) }
        }
        if !needExif.isEmpty {
            let got = readExif(needExif, { done, total in
                progress("Reading metadata from \(total) other file(s)\u{2026} \(done) done", 0.4 + 0.35 * Double(done) / Double(max(1, total)))
            }, stop)
            for (k, v) in got { records[k] = v }
        }
        if stop() { return nil }

        var emptyOrder: [String] = [], emptyMap: [String: [String]] = [:]
        var fillOrder: [String] = [], fillMap: [String: [String]] = [:]
        var gapOrder: [String] = [], gapMap: [String: (gaps: [Int], filled: [Int], paths: [String])] = [:]
        var invalidOrder: [String] = [], invalidMap: [String: (pos: Int, value: String, problem: TQCSuppProblem, paths: [String])] = [:]
        var unreadable: [String] = []
        var metaOrder: [String] = []
        let labelsForTag = tagLabels()
        progress("Checking metadata\u{2026}", 0.78)
        for (path, source) in targets {
            guard let rec = records[TQC.normPath(source)] else { unreadable.append(path); continue }
            let meta = TQCFileMeta(path: path, source: source, rec: rec)
            extractFields(meta)
            res.meta[path] = meta
            metaOrder.append(path)
            let cats = suppCatList(rec)
            let gaps = suppCatGaps(cats)
            if let g0 = gaps.first {
                let filled = cats.enumerated().filter { !TQC.strip($0.element).isEmpty && $0.offset + 1 > g0 }.map { $0.offset + 1 }
                let k = gaps.map { String($0) }.joined(separator: ",") + "|" + filled.map { String($0) }.joined(separator: ",")
                if gapMap[k] == nil { gapOrder.append(k); gapMap[k] = (gaps, filled, []) }
                gapMap[k]?.paths.append(path)
            }
            for pos in TQCConfig.suppCatsValidated {
                let val = cats.count >= pos ? cats[pos - 1] : ""
                if TQC.strip(val).isEmpty { continue }
                guard let problem = TQCSuppCat.validate(val, rules: rules) else { continue }
                let k = "\(pos)\t\(val)"
                if invalidMap[k] == nil { invalidOrder.append(k); invalidMap[k] = (pos, val, problem, []) }
                invalidMap[k]?.paths.append(path)
            }
            let req = requiredLabels(meta)
            for label in meta.fieldOrder where req.contains(label) {
                if label.hasPrefix("Supp Cat "), let num = Int(String(label.suffix(1))), gaps.contains(num) { continue }
                if (meta.fields[label] ?? "").isEmpty {
                    if emptyMap[label] == nil { emptyOrder.append(label); emptyMap[label] = [] }
                    emptyMap[label]?.append(res.rel(path))
                }
            }
            for tag in rec.keys.sorted() where tag != "SourceFile" {
                var hits: [(String, String)] = []
                findFill(rec[tag], "", &hits)
                for h in hits {
                    var label = (labelsForTag[tag] ?? nil) ?? ""
                    if label.isEmpty { label = tag.range(of: ":").map { String(tag[$0.upperBound...]) } ?? tag }
                    if !h.0.isEmpty, let last = TQC.stripChars(h.0, "/").components(separatedBy: "/").last { label += sep + last }
                    if fillMap[label] == nil { fillOrder.append(label); fillMap[label] = [] }
                    fillMap[label]?.append(res.rel(path))
                }
            }
        }

        if !unreadable.isEmpty {
            res.add(TQCIssue("read:all", "read", "\(unreadable.count) file(s) ExifTool could not read",
                             "No metadata could be read from these files. Check that they open normally.",
                             files: unreadable.map { res.rel($0) }, data: ["paths": unreadable]))
        }
        let total = res.meta.count
        let fieldOrder = TQCConfig.fields.map { $0.label }
        let byFieldOrder: (String, String) -> Bool = { a, b in
            let ia = fieldOrder.firstIndex(of: a) ?? fieldOrder.count, ib = fieldOrder.firstIndex(of: b) ?? fieldOrder.count
            return ia != ib ? ia < ib : a.compare(b, options: .literal) == .orderedAscending
        }
        for label in emptyOrder.sorted(by: byFieldOrder) {
            let files = emptyMap[label] ?? []
            res.add(TQCIssue("empty:" + label, "empty", label,
                             "\u{201C}\(label)\u{201D} is empty in \(files.count) of \(total) files. Confirm that this is correct and intentional, or fill it in (e.g. in Photo Mechanic) and rescan.",
                             files: files, data: ["label": label]))
        }
        let validated = TQCConfig.suppCatsValidated
        for k in gapOrder {
            guard let g = gapMap[k] else { continue }
            let gt = g.gaps.map { "Supp Cat \($0)" }.joined(separator: " and "), ft = g.filled.map { "Supp Cat \($0)" }.joined(separator: " and ")
            let first = g.gaps[0]
            res.add(TQCIssue("suppgap:" + g.gaps.map { String($0) }.joined(separator: ","), "suppcat", "\(gt) empty, but \(ft) filled",
                             "In \(g.paths.count) file(s) \(gt) is empty while \(ft) has a value. The Supp Cats are used in order, so this would give a misnamed file. Fill in \(gt) (in Photo Mechanic, then Rescan, or right here).",
                             files: TQC.sortedNames(g.paths.map { res.rel($0) }),
                             data: ["mode": "gap", "position": first, "paths": g.paths,
                                    "suggestions": validated.contains(first) ? TQCSuppCat.allowedExamples(rules) : []]))
        }
        for k in invalidOrder {
            guard let e = invalidMap[k] else { continue }
            var msg = "Supp Cat \(e.pos) \u{201C}\(e.value)\u{201D} \(e.problem.text)"
            if !msg.hasSuffix(".") { msg += "." }
            msg += " Found in \(e.paths.count) file(s)."
            if e.problem.text.hasPrefix("isn\u{2019}t an allowed category") {
                msg += "\n\nIf Supp Cat \(e.pos) was left empty in Photo Mechanic, the next Supp Cat may have moved up into its place \u{2014} that would also give a misnamed file."
            }
            var sugg = e.problem.suggestions
            for a in TQCSuppCat.allowedExamples(rules) where !e.problem.suggestions.contains(a) { sugg.append(a) }
            res.add(TQCIssue("suppcat:\(e.pos):\(e.value)", "suppcat", "Supp Cat \(e.pos): \u{201C}\(e.value)\u{201D}", msg,
                             files: TQC.sortedNames(e.paths.map { res.rel($0) }),
                             data: ["mode": "invalid", "position": e.pos, "value": e.value, "paths": e.paths, "suggestions": sugg]))
        }
        for label in fillOrder {
            let files = TQC.sortedNames(Array(Set(fillMap[label] ?? [])))
            res.add(TQCIssue("fill:" + label, "fill", label,
                             "\u{201C}\(label)\u{201D} still contains the #####FILL##### placeholder in \(files.count) file(s). Replace it with real text (e.g. in Photo Mechanic), then rescan.",
                             files: files, data: ["label": label]))
        }
        if stop() { return nil }

        // ---- alpha.131 (user): a raw and its camera JPG are one picture - their metadata must match.
        let jpgPairs = res.raws.flatMap { raw in raw.jpgs.map { (raw: raw.path, jpg: $0) } }.filter { res.meta[$0.raw] != nil }
        if !jpgPairs.isEmpty {
            progress("Reading \(jpgPairs.count) camera JPG(s)\u{2026}", 0.86)
            let got = readExif(jpgPairs.map { $0.jpg }, { _, _ in }, stop)
            if stop() { return nil }
            var items: [[String: Any]] = []
            for pr in jpgPairs {
                guard let rm = res.meta[pr.raw], let jrec = got[TQC.normPath(pr.jpg)] else { continue }
                let jm = TQCFileMeta(path: pr.jpg, source: pr.jpg, rec: jrec)
                extractFields(jm)
                res.jpgMeta[pr.jpg] = jm
                let differ = outOfStep(rm, jm)
                if differ.isEmpty { continue }
                let rawNewer = isNewer(TQCScanner.metaDate(rm.rec["XMP-xmp:MetadataDate"]), modified(rm.source),
                                       than: TQCScanner.metaDate(jrec["XMP-xmp:MetadataDate"]), modified(pr.jpg))
                items.append(["raw": pr.raw, "jpg": pr.jpg, "fields": differ, "newer": rawNewer ? "raw" : "jpg"])
            }
            if !items.isEmpty {
                res.add(TQCIssue("sync:all", "sync", "\(items.count) camera JPG(s) out of step with their raw",
                                 "A raw and its camera JPG are one picture, but their metadata differs. \u{201C}Make them match\u{201D} gives each pair the values of whichever was changed last (the metadata date, else the file date) \u{2014} empty fields included.",
                                 files: items.map { res.rel($0["jpg"] as? String ?? "") }, data: ["items": items]))
            }
        }

        // ---- spelling
        progress("Checking spelling\u{2026}", 0.9)
        if let spell = spell {
            let spellLabels = TQCConfig.fields.filter { $0.spell }.map { $0.label }
            var trusted = Set<String>()
            for p in metaOrder {
                guard let meta = res.meta[p] else { continue }
                for label in TQCConfig.trustedNameFields { for w in TQCSpell.tokenize(meta.fields[label] ?? "") { trusted.insert(w.lowercased()) } }
            }
            for w in TQCSpell.tokenize(TQC.base(root)) { trusted.insert(w.lowercased()) }
            for w in ignoreWords { trusted.insert(w.lowercased()) }
            var occOrder: [String] = []
            var occ: [String: (files: Set<String>, fields: Set<String>, context: String)] = [:]
            for p in metaOrder {
                guard let meta = res.meta[p] else { continue }
                for label in spellLabels {
                    let text = meta.fields[label] ?? ""
                    for w in TQCSpell.tokenize(text) {
                        if occ[w] == nil { occ[w] = ([], [], ""); occOrder.append(w) }
                        occ[w]?.files.insert(p)
                        occ[w]?.fields.insert(label)
                        if occ[w]?.context.isEmpty == true { occ[w]?.context = snippet(text, w) }
                    }
                }
            }
            let flagged = spell.check(occOrder, trusted: trusted)
            for w in flagged.keys.sorted(by: { $0.lowercased().compare($1.lowercased(), options: .literal) == .orderedAscending }) {
                guard let o = occ[w] else { continue }
                let fields = o.fields.sorted(by: byFieldOrder)
                let paths = TQC.sortedNames(Array(o.files))
                var data: [String: Any] = ["word": w, "fields": TQC.sortedNames(Array(o.fields)), "paths": paths]
                if let s = flagged[w] ?? nil { data["suggestions"] = s }
                res.add(TQCIssue("typo:" + w, "typo", w, "Possible spelling mistake in \(fields.joined(separator: ", ")): \u{201C}\(o.context)\u{201D}",
                                 files: TQC.sortedNames(paths.map { res.rel($0) }), data: data))
            }
        }
        progress("Scan complete.", 1.0)
        return res
    }
}

// MARK: - Prepare for Archive (alpha.50; TQCArchive.prepare)

/// What Prepare for Archive does with a scanned job, worked out before and after embedding. Pure:
/// the embedding and removing are done by PhotoLab's file layer (FileOperations.embedSidecars, trash).
enum TQCArchivePlan {
    /// The raws whose sidecar is embedded, and the raws without one (nothing to embed).
    static func embedList(_ r: TQCScanResult, exists: (String) -> Bool) -> (pairs: [(image: String, sidecar: String)], noSidecar: [String]) {
        var pairs: [(image: String, sidecar: String)] = []
        var none: [String] = []
        for raw in r.raws {
            if let sc = raw.sidecar, exists(sc) { pairs.append((raw.path, sc)) } else { none.append(raw.path) }
        }
        return (pairs, none)
    }

    /// After embedding: a sidecar goes only when every raw using it was embedded and verified; camera
    /// JPGs only when their raw was handled safely (verified, or had no sidecar); unmatched JPGs only
    /// when the user chose "delete during archive prep".
    static func removals(_ r: TQCScanResult, verified: Set<String>, noSidecar: Set<String>, deleteOrphans: [String],
                         exists: (String) -> Bool) -> (sidecars: [String], keptSidecars: [String], jpgs: [String], orphans: [String]) {
        var order: [String] = []
        var users: [String: [String]] = [:]
        for raw in r.raws {
            guard let sc = raw.sidecar, exists(sc) else { continue }
            if users[sc] == nil { order.append(sc); users[sc] = [] }
            users[sc]?.append(raw.path)
        }
        var sidecars: [String] = [], kept: [String] = []
        for sc in order {
            if !(users[sc] ?? []).contains(where: { !verified.contains($0) }) { sidecars.append(sc) } else { kept.append(sc) }
        }
        var jpgs: [String] = []
        for raw in r.raws where verified.contains(raw.path) || noSidecar.contains(raw.path) {
            for j in raw.jpgs where exists(j) { jpgs.append(j) }
        }
        let orphans = deleteOrphans.filter { exists($0) }
        return (sidecars, kept, jpgs, orphans)
    }
}
