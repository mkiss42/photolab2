// FRMetadata.swift - File Router plugin: the required-field list (as Turnover QC and Archive Prep) and
// the checks on metadata read by PhotoLab's ExifTool. The router never changes metadata.
// Ported from the File Router app's router/metadata.py.

import Foundation

enum FRMeta {
    static let fill = "#####FILL#####"

    /// (label, required by default, ExifTool sources - the first one holding a value wins)
    static let fields: [(String, Bool, [String])] = [
        ("Supp Cat 1", true, ["XMP-photoshop:SupplementalCategories[0]", "IPTC:SupplementalCategories[0]"]),
        ("Supp Cat 2", true, ["XMP-photoshop:SupplementalCategories[1]", "IPTC:SupplementalCategories[1]"]),
        ("Supp Cat 3", false, ["XMP-photoshop:SupplementalCategories[2]", "IPTC:SupplementalCategories[2]"]),
        ("Featured Org. Name", false, ["XMP-iptcExt:OrganisationInImageName"]),
        ("Description/Caption", true, ["XMP-dc:Description", "IPTC:Caption-Abstract"]),
        ("Description Writers", true, ["XMP-photoshop:CaptionWriter", "IPTC:Writer-Editor"]),
        ("Headline", true, ["XMP-photoshop:Headline", "IPTC:Headline"]),
        ("Keywords", true, ["XMP-dc:Subject", "IPTC:Keywords"]),
        ("Persons Shown", false, ["XMP-iptcExt:PersonInImage"]),
        ("Creator/Photographer", true, ["XMP-dc:Creator", "IPTC:By-line"]),
        ("Copyright", true, ["XMP-dc:Rights", "IPTC:CopyrightNotice"]),
        ("Rights Usage Terms", true, ["XMP-xmpRights:UsageTerms"]),
        ("Title/Object Name", true, ["XMP-dc:Title", "IPTC:ObjectName"]),
        ("Contact Address", true, ["XMP-iptcCore:CreatorContactInfo/CiAdrExtadr"]),
        ("Contact City", true, ["XMP-iptcCore:CreatorContactInfo/CiAdrCity"]),
        ("Contact State", true, ["XMP-iptcCore:CreatorContactInfo/CiAdrRegion"]),
        ("Contact ZIP", true, ["XMP-iptcCore:CreatorContactInfo/CiAdrPcode"]),
        ("Contact Country", true, ["XMP-iptcCore:CreatorContactInfo/CiAdrCtry"]),
        ("Contact Emails", true, ["XMP-iptcCore:CreatorContactInfo/CiEmailWork"]),
        ("Contact Phones", true, ["XMP-iptcCore:CreatorContactInfo/CiTelWork"]),
        // PhotoLab alpha.170 (user): Contact Web URLs is not checked for any job (like World Region)
        ("Event", true, ["XMP-iptcExt:Event"]),
        ("City", true, ["XMP-photoshop:City", "IPTC:City"]),
        ("Location", true, ["XMP-iptcCore:Location", "IPTC:Sub-location"]),
        ("State/Province", true, ["XMP-photoshop:State", "IPTC:Province-State"]),
        ("Country", true, ["XMP-photoshop:Country", "IPTC:Country-PrimaryLocationName"]),
        ("ISO Country Code", true, ["XMP-iptcCore:CountryCode", "IPTC:Country-PrimaryLocationCode"]),
    ]
    static let locationParts: [(String, String)] = [("Sublocation", "Sublocation"), ("City", "City"), ("ProvinceState", "State/Province"),
                                                    ("CountryName", "Country"), ("CountryCode", "ISO Country Code")]
    /// PhotoLab alpha.96 (user): World Region is never checked, for any file (some DNGs' World Region could
    /// not be told filled or empty and blocked Elvis uploads although the zone did not require it). It is not
    /// offered in Settings and a #####FILL##### in it does not count either.
    static let ignoredKeys: Set<String> = ["WorldRegion", "LocationCreatedWorldRegion", "LocationShownWorldRegion",
                                           "CiUrlWork", "CreatorWorkURL", "CreatorContactInfoCiUrlWork"]
    static let sections: [(String, String)] = [("Location Created", "XMP-iptcExt:LocationCreated"), ("Location Shown", "XMP-iptcExt:LocationShown")]
    static let dateSources = ["EXIF:DateTimeOriginal", "ExifIFD:DateTimeOriginal", "XMP-exif:DateTimeOriginal",
                              "XMP-photoshop:DateCreated", "IPTC:DateCreated", "XMP-xmp:CreateDate"]
    /// What PhotoLab's ExifTool is asked to read (the app's arguments, minus -charset: PhotoLab sets it).
    static let readArgs = ["-j", "-struct", "-G1", "-a", "-n", "-XMP:all", "-IPTC:all", "-EXIF:DateTimeOriginal",
                           "-ExifIFD:DateTimeOriginal", "-File:FileType"]

    static func allFieldLabels() -> [String] {
        var labels = fields.map { $0.0 }
        for (sec, _) in sections { labels += locationParts.map { "\(sec): \($0.1)" } }
        return labels
    }

    static func defaultRequired() -> [String] {
        var req = fields.filter { $0.1 }.map { $0.0 }
        for (sec, _) in sections { req += locationParts.map { "\(sec): \($0.1)" } }
        return req
    }

    /// 'Group:Tag', 'Group:Tag[i]' or 'Group:Struct/Field'.
    static func lookup(_ meta: J, _ source: String) -> Any? {
        var src = source
        var idx: Int? = nil
        if src.hasSuffix("]"), let o = src.lastIndex(of: "[") {
            idx = Int(src[src.index(after: o)..<src.index(before: src.endIndex)])
            src = String(src[..<o])
        }
        var sub: String? = nil
        if let s = src.firstIndex(of: "/") {
            sub = String(src[src.index(after: s)...])
            src = String(src[..<s])
        }
        guard var v = meta[src], !(v is NSNull) else { return nil }
        if let sub = sub {
            if let a = v as? [Any] { guard let f = a.first else { return nil }; v = f }
            guard let d = v as? J, let x = d[sub] else { return nil }
            v = x
        }
        if let i = idx {
            if let a = v as? [Any] { return a.count > i ? a[i] : nil }
            if v is String && i > 0 { return nil }
        }
        return v
    }

    static func present(_ v: Any?) -> Bool {
        guard let v = v, !(v is NSNull) else { return false }
        if let a = v as? [Any] { return a.contains { present($0) } }
        if let d = v as? J { return d.values.contains { present($0) } }
        return !FR.strip(FR.str(v)).isEmpty
    }

    static func fieldValue(_ meta: J, _ label: String) -> Any? {
        guard let f = fields.first(where: { $0.0 == label }) else { return nil }
        for s in f.2 { let v = lookup(meta, s); if present(v) { return v } }
        return nil
    }

    static func hasFill(_ v: Any) -> Bool {
        if let d = v as? J { return d.values.contains { hasFill($0) } }
        if let a = v as? [Any] { return a.contains { hasFill($0) } }
        if let s = v as? String { return s.contains(fill) }
        return false
    }

    /// (missing labels, labels holding #####FILL#####)
    /// The metadata without World Region (in the location structures and as flattened tags).
    static func withoutIgnored(_ v: Any) -> Any {
        if let d = v as? J {
            var o: J = [:]
            for (k, x) in d {
                let bare = k.firstIndex(of: ":").map { String(k[k.index(after: $0)...]) } ?? k
                if ignoredKeys.contains(bare) { continue }
                o[k] = withoutIgnored(x)
            }
            return o
        }
        if let a = v as? [Any] { return a.map { withoutIgnored($0) } }
        return v
    }

    static func check(_ metaIn: J, _ required: [String]) -> ([String], [String]) {
        let meta = withoutIgnored(metaIn) as? J ?? metaIn
        let req = Set(required.filter { !$0.hasSuffix(": World Region") })
        var missing: [String] = []
        for (name, _, _) in fields where req.contains(name) && !present(fieldValue(meta, name)) { missing.append(name) }
        for (sec, tag) in sections {
            var rows: [Any] = []
            if let d = meta[tag] as? J { rows = [d] } else if let a = meta[tag] as? [Any] { rows = a }
            let dicts = rows.compactMap { $0 as? J }
            for (key, label) in locationParts {
                let full = "\(sec): \(label)"
                if !req.contains(full) { continue }
                if rows.isEmpty || dicts.isEmpty || !dicts.allSatisfy({ present($0[key]) }) { missing.append(full) }
            }
        }
        var fillSet = Set<String>()
        for (k, v) in meta where hasFill(v) {
            if let c = k.firstIndex(of: ":") { fillSet.insert(String(k[k.index(after: c)...])) } else { fillSet.insert(k) }
        }
        return (missing, fillSet.sorted())
    }

    /// YYYYMMDD from the capture date, or nil.
    static func captureDate(_ meta: J) -> String? {
        for s in dateSources {
            guard let raw = meta[s], FR.truthy(raw) else { continue }
            let v = FR.strip(FR.str(raw))
            let digits = String(v.replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "").prefix(8))
            if digits.count == 8, digits.allSatisfy({ $0 >= "0" && $0 <= "9" }), !digits.hasPrefix("0000") { return digits }
        }
        return nil
    }
}
