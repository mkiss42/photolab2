// TurnoverCore.swift
// Turnover QC (P27, alpha.47): the job-folder QC of the user's Turnover QC and Archive Prep app (2.2.3),
// ported from its Objective-C source. This file: the department's rules (TQCConfig), the helpers
// (TQCUtil), the shared settings file (TQCSettings) and the Supp Cat 1 rules (TQCSuppCat).
//
// Settings are SHARED with the Turnover QC app: the same settings.json in its Application Support
// folder, read here exactly as the app reads it (a change in either shows in both). The defaults
// below are only used when that file does not exist; they are neutral examples (the repository is
// public: the department's own categories live in the user's settings file, not here).
//
// Read-only: nothing in this file changes a file.

import Foundation

// MARK: - The rules (TQCConfig)

struct TQCFieldSpec {
    let label: String
    let required: Bool
    let spell: Bool
    let sources: [String]      // "Group:Tag", optional "/Member" or "[n]"
}

struct TQCMemberSpec {
    let member: String
    let label: String
    let required: Bool
}

enum TQCConfig {
    static let rawsFolder = "01 Raws"
    static let selectsFolder = "02 Selects"
    static let rawExtensions: Set<String> = ["nef", "nrw", "cr2", "cr3", "crw", "arw", "srf", "sr2", "raf", "orf", "rw2",
                                             "pef", "srw", "3fr", "iiq", "x3f", "erf", "mef", "mos", "kdc", "dcr", "rwl", "dng"]
    static let cameraJpgExtensions: Set<String> = ["jpg", "jpeg"]
    static let selectExtensions: Set<String> = ["dng", "psd", "psb", "jpg", "jpeg", "png", "tif", "tiff", "heic", "webp",
                                                "gif", "nef", "cr2", "cr3", "arw", "raf"]
    static let ignoreNames: Set<String> = [".DS_Store", "Thumbs.db", "desktop.ini", "Icon\r"]
    static let illegalFilenameChars = "!@#$%^&*()+=,.?/\"':;"
    static let filenameReplacement = "_"
    /// Archiving happens on a Windows PC, which cuts long paths; measured from the job folder name on.
    static let maxPathLength = 230
    static let archivePathPrefixLength = 0
    /// Neutral defaults (the user's own list comes from the shared settings file).
    static let suppCat1Allowed = ["Event", "Archi", "Feature", "Product", "Stock", "Doc"]
    static let newYearsPrefix = "New Years"
    static let newYearsMinYear = 2026
    static let newYearsMaxYear = 2099
    static let orgSuffix = "Org"
    static let suppCatsValidated = [1]
    static let fillPattern = "#+\\s*FILL\\s*#+"
    static let spellMinWordLength = 3
    static let useMacSpellChecker = true
    static let moveToTrashDefault = true

    static let fields: [TQCFieldSpec] = [
        TQCFieldSpec(label: "Supp Cat 1", required: true, spell: false, sources: ["XMP-photoshop:SupplementalCategories[0]", "IPTC:SupplementalCategories[0]"]),
        TQCFieldSpec(label: "Supp Cat 2", required: true, spell: false, sources: ["XMP-photoshop:SupplementalCategories[1]", "IPTC:SupplementalCategories[1]"]),
        TQCFieldSpec(label: "Supp Cat 3", required: false, spell: false, sources: ["XMP-photoshop:SupplementalCategories[2]", "IPTC:SupplementalCategories[2]"]),
        TQCFieldSpec(label: "Featured Org. Name", required: false, spell: false, sources: ["XMP-iptcExt:OrganisationInImageName"]),
        TQCFieldSpec(label: "Description/Caption", required: true, spell: true, sources: ["XMP-dc:Description", "IPTC:Caption-Abstract"]),
        TQCFieldSpec(label: "Description Writers", required: true, spell: false, sources: ["XMP-photoshop:CaptionWriter", "IPTC:Writer-Editor"]),
        TQCFieldSpec(label: "Headline", required: true, spell: true, sources: ["XMP-photoshop:Headline", "IPTC:Headline"]),
        TQCFieldSpec(label: "Keywords", required: true, spell: true, sources: ["XMP-dc:Subject", "IPTC:Keywords"]),
        TQCFieldSpec(label: "Persons Shown", required: false, spell: false, sources: ["XMP-iptcExt:PersonInImage"]),
        TQCFieldSpec(label: "Creator/Photographer", required: true, spell: false, sources: ["XMP-dc:Creator", "IPTC:By-line"]),
        TQCFieldSpec(label: "Copyright", required: true, spell: true, sources: ["XMP-dc:Rights", "IPTC:CopyrightNotice"]),
        TQCFieldSpec(label: "Rights Usage Terms", required: true, spell: true, sources: ["XMP-xmpRights:UsageTerms"]),
        TQCFieldSpec(label: "Title/Object Name", required: true, spell: true, sources: ["XMP-dc:Title", "IPTC:ObjectName"]),
        TQCFieldSpec(label: "Contact Address", required: true, spell: false, sources: ["XMP-iptcCore:CreatorContactInfo/CiAdrExtadr", "XMP-iptcCore:CreatorAddress"]),
        TQCFieldSpec(label: "Contact City", required: true, spell: false, sources: ["XMP-iptcCore:CreatorContactInfo/CiAdrCity", "XMP-iptcCore:CreatorCity"]),
        TQCFieldSpec(label: "Contact State", required: true, spell: false, sources: ["XMP-iptcCore:CreatorContactInfo/CiAdrRegion", "XMP-iptcCore:CreatorRegion"]),
        TQCFieldSpec(label: "Contact ZIP", required: true, spell: false, sources: ["XMP-iptcCore:CreatorContactInfo/CiAdrPcode", "XMP-iptcCore:CreatorPostalCode"]),
        TQCFieldSpec(label: "Contact Country", required: true, spell: false, sources: ["XMP-iptcCore:CreatorContactInfo/CiAdrCtry", "XMP-iptcCore:CreatorCountry"]),
        TQCFieldSpec(label: "Contact Emails", required: true, spell: false, sources: ["XMP-iptcCore:CreatorContactInfo/CiEmailWork", "XMP-iptcCore:CreatorWorkEmail"]),
        TQCFieldSpec(label: "Contact Phones", required: true, spell: false, sources: ["XMP-iptcCore:CreatorContactInfo/CiTelWork", "XMP-iptcCore:CreatorWorkTelephone"]),
        TQCFieldSpec(label: "Contact Web URLs", required: true, spell: false, sources: ["XMP-iptcCore:CreatorContactInfo/CiUrlWork", "XMP-iptcCore:CreatorWorkURL"]),
        TQCFieldSpec(label: "Event", required: true, spell: true, sources: ["XMP-iptcExt:Event"]),
        TQCFieldSpec(label: "City", required: true, spell: false, sources: ["XMP-photoshop:City", "IPTC:City"]),
        TQCFieldSpec(label: "Location", required: true, spell: false, sources: ["XMP-iptcCore:Location", "IPTC:Sub-location"]),
        TQCFieldSpec(label: "State/Province", required: true, spell: false, sources: ["XMP-photoshop:State", "IPTC:Province-State"]),
        TQCFieldSpec(label: "Country", required: true, spell: false, sources: ["XMP-photoshop:Country", "IPTC:Country-PrimaryLocationName"]),
        TQCFieldSpec(label: "ISO Country Code", required: true, spell: false, sources: ["XMP-iptcCore:CountryCode", "IPTC:Country-PrimaryLocationCode"]),
    ]
    static let locationMembers: [TQCMemberSpec] = [
        TQCMemberSpec(member: "Sublocation", label: "Sublocation", required: true), TQCMemberSpec(member: "City", label: "City", required: true),
        TQCMemberSpec(member: "ProvinceState", label: "State/Province", required: true), TQCMemberSpec(member: "CountryName", label: "Country", required: true),
        TQCMemberSpec(member: "CountryCode", label: "Country Code", required: true), TQCMemberSpec(member: "WorldRegion", label: "World Region", required: true),
    ]
    /// Photo Mechanic's Location Shown table has no World Region column.
    static let locationShownMembers: [TQCMemberSpec] = Array(locationMembers.prefix(5))
    static let locationCreatedTag = "XMP-iptcExt:LocationCreated"
    static let locationCreatedLabel = "Location Created"
    static let locationShownTag = "XMP-iptcExt:LocationShown"
    static let locationShownLabel = "Location Shown"
    static let locationShownRequired = true
    /// Names already in these fields count as correctly spelled everywhere in the job.
    static let trustedNameFields = ["Persons Shown", "Creator/Photographer", "Featured Org. Name", "City", "Location",
                                    "State/Province", "Country", "Contact City", "Contact State", "Contact Country"]
}

// MARK: - Helpers (TQCUtil)

enum TQC {
    static func strip(_ s: String?) -> String { return (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    /// " ".join(s.split())
    static func collapse(_ s: String?) -> String {
        return (s ?? "").components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }
    static func stripChars(_ s: String, _ chars: String) -> String { return s.trimmingCharacters(in: CharacterSet(charactersIn: chars)) }
    static func rstripChars(_ s: String, _ chars: String) -> String {
        var t = s
        while let l = t.unicodeScalars.last, chars.unicodeScalars.contains(l) { t.unicodeScalars.removeLast() }
        return t
    }
    static func quote(_ s: String) -> String { return "\u{201C}\(s)\u{201D}" }

    static func regex(_ p: String, _ ignoreCase: Bool = false) -> NSRegularExpression? {
        return try? NSRegularExpression(pattern: p, options: ignoreCase ? [.caseInsensitive] : [])
    }
    static func match(_ p: String, _ s: String, _ ignoreCase: Bool = false) -> NSTextCheckingResult? {
        return regex(p, ignoreCase)?.firstMatch(in: s, options: [], range: NSRange(location: 0, length: (s as NSString).length))
    }
    static func group(_ m: NSTextCheckingResult, _ s: String, _ i: Int) -> String {
        let r = m.range(at: i)
        return r.location == NSNotFound ? "" : (s as NSString).substring(with: r)
    }
    static func escapeRegex(_ s: String) -> String { return NSRegularExpression.escapedPattern(for: s) }

    static func base(_ p: String) -> String { return (p as NSString).lastPathComponent }
    static func dir(_ p: String) -> String { return (p as NSString).deletingLastPathComponent }
    static func join(_ a: String, _ b: String) -> String { return (a as NSString).appendingPathComponent(b) }
    static func normPath(_ p: String) -> String {
        var s = (p as NSString).standardizingPath
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s
    }
    /// os.path.relpath for a path inside `start` (else the path itself).
    static func relPath(_ p: String, _ start: String) -> String {
        let s = start.hasSuffix("/") ? start : start + "/"
        return p.hasPrefix(s) ? String(p.dropFirst(s.count)) : p
    }
    static func extLower(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }
    /// name.rsplit(".", 1)[0]
    static func baseNoExt(_ name: String) -> String {
        guard let dot = name.lastIndex(of: ".") else { return name }
        return String(name[..<dot])
    }
    static func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
    static func isFile(_ p: String) -> Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: p, isDirectory: &d) && !d.boolValue }

    /// JSON scalar as text (str(v)).
    static func str(_ v: Any?) -> String {
        guard let v = v, !(v is NSNull) else { return "" }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return "\(v)"
    }
    /// scanner.to_text: lists joined with "; ", structures by sorted key.
    static func toText(_ v: Any?) -> String {
        guard let v = v, !(v is NSNull) else { return "" }
        if let a = v as? [Any] { return a.map { toText($0) }.filter { !$0.isEmpty }.joined(separator: "; ") }
        if let d = v as? [String: Any] { return d.keys.sorted().map { toText(d[$0]) }.filter { !$0.isEmpty }.joined(separator: "; ") }
        return strip(str(v))
    }
    static func isNull(_ v: Any?) -> Bool { return v == nil || v is NSNull }

    // difflib (SequenceMatcher.ratio, get_close_matches) - characters as UTF-16 units, as the app did.
    private static func matchingChars(_ a: [UInt16], _ b: [UInt16]) -> Int {
        let la = a.count, lb = b.count
        if la == 0 || lb == 0 { return 0 }
        var b2j: [UInt16: [Int]] = [:]
        for (j, c) in b.enumerated() { b2j[c, default: []].append(j) }
        var total = 0
        var queue: [(Int, Int, Int, Int)] = [(0, la, 0, lb)]
        while let (alo, ahi, blo, bhi) = queue.popLast() {
            // find_longest_match without junk
            var besti = alo, bestj = blo, bestsize = 0
            var j2len: [Int: Int] = [:]
            for i in alo..<ahi {
                var newj2len: [Int: Int] = [:]
                for j in b2j[a[i]] ?? [] {
                    if j < blo { continue }
                    if j >= bhi { break }
                    let k = (j2len[j - 1] ?? 0) + 1
                    newj2len[j] = k
                    if k > bestsize { besti = i - k + 1; bestj = j - k + 1; bestsize = k }
                }
                j2len = newj2len
            }
            if bestsize > 0 {
                total += bestsize
                if alo < besti && blo < bestj { queue.append((alo, besti, blo, bestj)) }
                if besti + bestsize < ahi && bestj + bestsize < bhi { queue.append((besti + bestsize, ahi, bestj + bestsize, bhi)) }
            }
        }
        return total
    }
    static func ratio(_ a: String, _ b: String) -> Double {
        let A = Array(a.utf16), B = Array(b.utf16)
        let t = A.count + B.count
        return t == 0 ? 1.0 : 2.0 * Double(matchingChars(A, B)) / Double(t)
    }
    private static func quickRatio(_ a: String, _ b: String) -> Double {
        let A = Array(a.utf16), B = Array(b.utf16)
        if A.count + B.count == 0 { return 1 }
        var avail: [UInt16: Int] = [:]
        for c in B { avail[c, default: 0] += 1 }
        var m = 0
        for c in A { if let n = avail[c], n > 0 { m += 1; avail[c] = n - 1 } }
        return 2.0 * Double(m) / Double(A.count + B.count)
    }
    static func closeMatches(_ word: String, _ possibilities: [String], _ n: Int, _ cutoff: Double) -> [String] {
        var scored: [(Double, String)] = []
        let lb = word.utf16.count
        for x in possibilities {
            let la = x.utf16.count
            let upper = la + lb > 0 ? 2.0 * Double(min(la, lb)) / Double(la + lb) : 1.0
            if upper < cutoff { continue }
            if quickRatio(x, word) < cutoff { continue }
            let r = ratio(x, word)
            if r >= cutoff { scored.append((r, x)) }
        }
        scored.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 > $1.1 }
        return Array(scored.prefix(n).map { $0.1 })
    }
    static func unique(_ items: [String]) -> [String] {
        var seen = Set<String>(); var out: [String] = []
        for x in items where seen.insert(x).inserted { out.append(x) }
        return out
    }
    /// The Supp Cats after a fix (TQCArchive.setSuppCat): set or insert at `position` (1 = Supp Cat 1),
    /// empty ones dropped (they are written in order).
    static func suppCatsAfterFix(_ current: [String], position: Int, value: String, insert: Bool) -> [String] {
        var lst = current
        let k = max(0, position - 1)
        if insert {
            while lst.count < k { lst.append("") }
            lst.insert(value, at: k)
        } else {
            while lst.count <= k { lst.append("") }
            lst[k] = value
        }
        return lst.filter { !strip($0).isEmpty }
    }

    /// A whole word replaced (TQCArchive.replaceWordIn): not inside other words; lists element by element.
    static func replaceWord(in value: Any, old: String, new: String) -> Any {
        if let a = value as? [Any] { return a.map { replaceWord(in: $0, old: old, new: new) } }
        guard let s = value as? String, let rx = regex("(?<![\\w'])" + escapeRegex(old) + "(?![\\w])") else { return value }
        return rx.stringByReplacingMatches(in: s, options: [], range: NSRange(location: 0, length: (s as NSString).length),
                                           withTemplate: NSRegularExpression.escapedTemplate(for: new))
    }
    static var currentYear: Int { return Calendar.current.component(.year, from: Date()) }
    static func sortedNames(_ a: [String]) -> [String] { return a.sorted { $0.compare($1, options: .literal) == .orderedAscending } }
}

// MARK: - Settings (shared with the Turnover QC app)

enum TQCSettings {
    /// The Turnover QC app's folder (its settings, custom dictionary).
    static var supportDir: String {
        return Paths.join(NSHomeDirectory(), "Library/Application Support/Turnover QC and Archive Prep")
    }
    static var path: String { return Paths.join(supportDir, "settings.json") }
    static var customDictionaryPath: String { return Paths.join(supportDir, "custom_dictionary.txt") }

    static let dateFormats: [(String, String)] = [("YYYYMMDD", "{Y}{M}{D}"), ("YYYY-MM-DD", "{Y}-{M}-{D}"), ("YYMMDD", "{y}{M}{D}"), ("MMDDYYYY", "{M}{D}{Y}")]
    static let shotDateFormats: [(String, String)] = [("MM/DD/YYYY", "{M}/{D}/{Y}"), ("DD/MM/YYYY", "{D}/{M}/{Y}"), ("YYYY-MM-DD", "{Y}-{M}-{D}")]
    static let descriptionRules: [(String, String)] = [("cat3_or_cat2", "Supp Cat 3, or Supp Cat 2 when there is no Supp Cat 3"),
                                                      ("cat2", "Always Supp Cat 2"), ("cat3", "Always Supp Cat 3 (blank when there is none)")]
    static func pattern(_ key: String, in table: [(String, String)]) -> String? { return table.first { $0.0 == key }?.1 }

    static var defaultFolders: [String: String] {
        return ["name:Event": "01 Events", "name:Archi": "02 Architecture", "name:Feature": "03 Feature",
                "name:Product": "04 Product", "name:Stock": "05 Stock", "name:Doc": "06 Documentation"]
    }

    static func defaults() -> [String: Any] {
        return [
            "version": 2,
            "supp_cat_1": [
                "names": TQCConfig.suppCat1Allowed,
                "suffix_patterns": [TQCConfig.orgSuffix],
                "year_patterns": [["prefix": TQCConfig.newYearsPrefix, "min": TQCConfig.newYearsMinYear, "max": TQCConfig.newYearsMaxYear]],
            ] as [String: Any],
            "elvis": ["root": "Photo Repository", "year_folder": true, "folders": defaultFolders] as [String: Any],
            "paperwork": ["org_cont": "ORG", "separator": "_", "date_format": "YYYYMMDD", "include_cat3": true,
                          "description": "cat3_or_cat2", "shot_date_format": "MM/DD/YYYY"] as [String: Any],
        ]
    }

    static func ruleKeys(_ sc: [String: Any]) -> [String] {
        var out: [String] = []
        for n in sc["names"] as? [String] ?? [] { out.append("name:" + n) }
        for s in sc["suffix_patterns"] as? [String] ?? [] { out.append("suffix:" + s) }
        for y in sc["year_patterns"] as? [[String: Any]] ?? [] { out.append("year:" + (y["prefix"] as? String ?? "")) }
        return out
    }

    private static func intValue(_ v: Any?) -> Int? {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { let t = TQC.strip(s); if TQC.match("^-?\\d+$", t) != nil { return Int(t) } }
        return nil
    }
    private static func cleanFolder(_ v: Any?) -> String { return TQC.stripChars(TQC.collapse(TQC.str(v)), "/ ") }
    private static func bool(_ v: Any?, _ dflt: Bool) -> Bool {
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String { return !s.isEmpty }
        return dflt
    }

    /// As the app's clean(): anything unusable falls back to the defaults. nil = no Supp Cat section.
    static func clean(_ data: Any?) -> [String: Any]? {
        let d = data as? [String: Any] ?? [:]
        var base = defaults()
        guard let sc = d["supp_cat_1"] as? [String: Any] else { return nil }
        let names = TQC.unique((sc["names"] as? [Any] ?? []).map { TQC.strip(TQC.str($0)) }.filter { !$0.isEmpty })
        let suffixes = TQC.unique((sc["suffix_patterns"] as? [Any] ?? []).map { TQC.strip(TQC.str($0)) }.filter { !$0.isEmpty })
        var years: [[String: Any]] = []
        for y in sc["year_patterns"] as? [Any] ?? [] {
            guard let y = y as? [String: Any] else { continue }
            let p = TQC.strip(TQC.str(y["prefix"]))
            guard let lo = intValue(y["min"]), let hi = intValue(y["max"]) else { continue }
            if !p.isEmpty && 1900 <= lo && lo <= hi && hi <= 2999 { years.append(["prefix": p, "min": lo, "max": hi]) }
        }
        let rules: [String: Any] = ["names": names, "suffix_patterns": suffixes, "year_patterns": years]
        base["supp_cat_1"] = rules
        let el = d["elvis"] as? [String: Any] ?? [:]
        var bel = base["elvis"] as? [String: Any] ?? [:]
        bel["root"] = cleanFolder(el["root"] ?? bel["root"])
        bel["year_folder"] = bool(el["year_folder"], true)
        let folders = el["folders"] as? [String: Any] ?? defaultFolders
        let keys = Set(ruleKeys(rules))
        var outFolders: [String: String] = [:]
        for (k, v) in folders { let c = cleanFolder(v); if keys.contains(k) && !c.isEmpty { outFolders[k] = c } }
        bel["folders"] = outFolders
        base["elvis"] = bel
        let pw = d["paperwork"] as? [String: Any] ?? [:]
        var out = base["paperwork"] as? [String: Any] ?? [:]
        let org = TQC.strip(TQC.str(pw["org_cont"] ?? out["org_cont"]))
        if !org.isEmpty { out["org_cont"] = org }
        let sep = pw["separator"] != nil ? TQC.str(pw["separator"]) : (out["separator"] as? String ?? "_")
        if !sep.isEmpty && !sep.contains("/") && sep.count <= 3 { out["separator"] = sep }
        if let f = pw["date_format"] as? String, pattern(f, in: dateFormats) != nil { out["date_format"] = f }
        if let f = pw["shot_date_format"] as? String, pattern(f, in: shotDateFormats) != nil { out["shot_date_format"] = f }
        if let f = pw["description"] as? String, pattern(f, in: descriptionRules) != nil { out["description"] = f }
        out["include_cat3"] = bool(pw["include_cat3"], true)
        base["paperwork"] = out
        return base
    }

    /// The settings as the app has them (its file, cleaned), or the defaults.
    static func load(from file: String? = nil) -> [String: Any] {
        if let data = FileManager.default.contents(atPath: file ?? path),
            let obj = try? JSONSerialization.jsonObject(with: data, options: []), let c = clean(obj) {
            return c
        }
        return defaults()
    }

    /// Whether the Turnover QC app's settings file is there (else the neutral defaults are used).
    static var fileExists: Bool { return FileManager.default.fileExists(atPath: path) }
}

// MARK: - Supp Cat 1 (TQCSuppCat)

struct TQCSuppProblem {
    let text: String
    let suggestions: [String]
}

enum TQCSuppCat {
    private static func sortedByLengthDesc(_ items: [String]) -> [String] {
        return items.enumerated().sorted { a, b in
            a.element.utf16.count != b.element.utf16.count ? a.element.utf16.count > b.element.utf16.count : a.offset < b.offset
        }.map { $0.element }
    }
    private static func words(_ s: String) -> [String] {
        let c = TQC.collapse(s)
        return c.isEmpty ? [] : c.components(separatedBy: " ")
    }

    static func allowedExamples(_ rules: [String: Any]) -> [String] {
        var out = rules["names"] as? [String] ?? []
        let thisYear = TQC.currentYear
        for yp in rules["year_patterns"] as? [[String: Any]] ?? [] {
            let lo = (yp["min"] as? Int) ?? 0, hi = (yp["max"] as? Int) ?? 0, prefix = yp["prefix"] as? String ?? ""
            let y = max(thisYear, lo)
            for yy in y...(y + 1) where yy <= hi { out.append("\(prefix) \(yy)") }
        }
        return out
    }

    private static func loosePrefixPattern(_ prefix: String) -> String {
        var parts: [String] = []
        for w in words(prefix) {
            var b = (w.count > 3 && w.lowercased().hasSuffix("s")) ? String(w.dropLast()) : w
            b = TQC.rstripChars(b, "'\u{2019}")
            parts.append(TQC.escapeRegex(b) + "['\u{2019}]?s?")
        }
        return "^" + parts.joined(separator: "\\s*") + "\\b\\s*(.*)$"
    }

    private static func stripPartialSuffix(_ name: String, words ws: [String]) -> String {
        var parts = words(name)
        let low = ws.map { TQC.stripChars($0.lowercased(), ".,") }
        while let last = parts.last, low.contains(TQC.stripChars(last.lowercased(), ".,")) { parts.removeLast() }
        return parts.joined(separator: " ")
    }

    /// nil = valid.
    static func validate(_ value: String, rules r: [String: Any]) -> TQCSuppProblem? {
        let v = value
        let allowed = r["names"] as? [String] ?? []
        let suffixPatterns = r["suffix_patterns"] as? [String] ?? []
        let suffixes = sortedByLengthDesc(suffixPatterns)
        let years = r["year_patterns"] as? [[String: Any]] ?? []
        let clean = TQC.collapse(v)
        if clean != v {
            return validate(clean, rules: r) ?? TQCSuppProblem(text: "has extra spaces at the start/end or between words", suggestions: [clean])
        }
        if allowed.contains(v) { return nil }
        var lowerKeys: [String] = []
        var lowerMap: [String: String] = [:]
        for a in allowed {
            let l = a.lowercased()
            if lowerMap[l] == nil { lowerKeys.append(l) }
            lowerMap[l] = a
        }
        let vl = v.lowercased()
        if let a = lowerMap[vl] { return TQCSuppProblem(text: "has the wrong capitalisation", suggestions: [a]) }

        // <prefix> YYYY
        for yp in years {
            let prefix = yp["prefix"] as? String ?? ""
            if let m = TQC.match("^" + TQC.escapeRegex(prefix) + " (\\d{4})$", v) {
                let year = Int(TQC.group(m, v, 1)) ?? 0
                let lo = yp["min"] as? Int ?? 0, hi = yp["max"] as? Int ?? 0
                if lo <= year && year <= hi { return nil }
                return TQCSuppProblem(text: "has a year (\(year)) outside the allowed range \(lo)\u{2013}\(hi)", suggestions: [])
            }
        }
        for yp in years {
            let prefix = yp["prefix"] as? String ?? ""
            if let m = TQC.match(loosePrefixPattern(prefix), v, true) {
                let rest = TQC.group(m, v, 1)
                let lo = yp["min"] as? Int ?? 0, hi = yp["max"] as? Int ?? 0
                guard let yr = TQC.match("\\d{4}", rest) else {
                    let y = min(max(TQC.currentYear, lo), hi)
                    return TQCSuppProblem(text: "is missing the year \u{2014} it must be \u{201C}\(prefix) YYYY\u{201D}", suggestions: ["\(prefix) \(y)"])
                }
                return TQCSuppProblem(text: "must be written exactly as \u{201C}\(prefix) YYYY\u{201D}", suggestions: ["\(prefix) \(TQC.group(yr, rest, 0))"])
            }
        }

        // <name> <suffix>
        for sfx in suffixes where v.hasSuffix(" " + sfx) && !TQC.strip(String(v.dropLast(sfx.count))).isEmpty { return nil }
        for sfx in suffixes where TQC.stripChars(v, ". ").lowercased() == sfx.lowercased() {
            return TQCSuppProblem(text: "is missing the name before \u{201C}\(sfx)\u{201D}", suggestions: [])
        }
        for sfx in suffixes {                                   // multi-word suffix typed partly
            let ws = words(sfx)
            if ws.count <= 1 { continue }
            if !ws.contains(where: { TQC.match("\\b" + TQC.escapeRegex($0) + "\\b", v, true) != nil }) { continue }
            let name = stripPartialSuffix(v, words: ws)
            let missing = ws.filter { TQC.match("\\b" + TQC.escapeRegex($0) + "\\b", v) == nil }
            let what = missing.isEmpty ? "" : "is missing \u{201C}\(missing.joined(separator: " "))\u{201D} \u{2014} "
            return TQCSuppProblem(text: "\(what)it must end with \u{201C}\(sfx)\u{201D}", suggestions: name.isEmpty ? [] : ["\(name) \(sfx)"])
        }
        for sfx in suffixes {                                   // one-word suffix in the wrong form
            let vw = words(v)
            if words(sfx).count == 1 && vw.count > 1, let last = vw.last {
                if TQC.rstripChars(last.lowercased(), ".").hasPrefix(sfx.lowercased()) && last != sfx {
                    let name = vw.dropLast().joined(separator: " ")
                    return TQCSuppProblem(text: "must end with \u{201C}\(sfx)\u{201D} exactly (e.g. \u{201C}\(name) \(sfx)\u{201D})", suggestions: ["\(name) \(sfx)"])
                }
            }
        }

        // near misses of the fixed list
        var sugg: [String] = []
        for a in sortedByLengthDesc(allowed) where vl.hasPrefix(a.lowercased()) && a.count >= 3 { sugg.append(a); break }
        for a in allowed where v.count >= 3 && a.lowercased().hasPrefix(vl + " ") { sugg.append(a) }
        for x in TQC.closeMatches(vl, lowerKeys, 3, 0.8) { if let a = lowerMap[x] { sugg.append(a) } }
        let uniq = TQC.unique(sugg)
        let withSuffix = suffixPatterns.map { "\(v) \($0)" }
        if let first = uniq.first {
            return TQCSuppProblem(text: "isn\u{2019}t an allowed category (did you mean \u{201C}\(first)\u{201D}?)", suggestions: uniq + withSuffix)
        }
        if !withSuffix.isEmpty {
            var endings = suffixPatterns.map { "if it\u{2019}s one of the \u{201C}\u{2026} \($0)\u{201D} names, \u{201C}\($0)\u{201D} is missing (\u{201C}\(v) \($0)\u{201D})" }.joined(separator: "; ")
            endings = endings.prefix(1).uppercased() + endings.dropFirst()
            return TQCSuppProblem(text: "isn\u{2019}t an allowed category. \(endings).", suggestions: withSuffix)
        }
        return TQCSuppProblem(text: "isn\u{2019}t an allowed category", suggestions: [])
    }

    /// (rule key, value in its proper spelling) or nil.
    static func classify(_ value: String, rules r: [String: Any]) -> (String, String)? {
        let v = TQC.collapse(value)
        for n in r["names"] as? [String] ?? [] where n.lowercased() == v.lowercased() { return ("name:" + n, n) }
        for yp in r["year_patterns"] as? [[String: Any]] ?? [] {
            let prefix = yp["prefix"] as? String ?? ""
            if let m = TQC.match("^" + TQC.escapeRegex(prefix) + " (\\d{4})$", v), let y = Int(TQC.group(m, v, 1)),
                (yp["min"] as? Int ?? 0) <= y && y <= (yp["max"] as? Int ?? 0) {
                return ("year:" + prefix, v)
            }
        }
        for sfx in sortedByLengthDesc(r["suffix_patterns"] as? [String] ?? []) where v.hasSuffix(" " + sfx) && !TQC.strip(String(v.dropLast(sfx.count))).isEmpty {
            return ("suffix:" + sfx, v)
        }
        return nil
    }

    static func ruleLabel(_ key: String) -> String {
        guard let i = key.firstIndex(of: ":") else { return key }
        let kind = String(key[..<i]), val = String(key[key.index(after: i)...])
        switch kind {
        case "suffix": return "\u{2026} " + val
        case "year": return val + " YYYY"
        default: return val
        }
    }
}
