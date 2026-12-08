// MetadataEdit.swift
// Star ratings and IPTC/XMP metadata, written so Photo Mechanic (and Lightroom, Bridge, Capture One)
// read them:
// - RAW files (NEF, CR2, CR3, ARW, RAF, DNG ...): 0.18 - into the RAW itself (its IPTC/XMP fields only;
//   the picture data is never changed) AND into its XMP sidecar (DSC_1.xmp) if it has one; both are
//   written with the same complete set of values, so they agree afterwards. No sidecar: the RAW only
//   (a new sidecar is made only if the RAW type can't be written).
// - JPEG and TIFF: embedded, as XMP and IPTC (both, the way Photo Mechanic writes them).
// - PNG and HEIC: embedded XMP.
// - Photoshop (PSD/PSB) and other formats: not written (reported) - their picture data can't be
//   fingerprinted, so a write could not be proved harmless.
// This file only plans and checks; the writing itself is FileOperations.writeMetadata (copy, write the
// copy, verify, swap). Pure Foundation, tested on Linux.

import Foundation

/// The editable fields: each is written to XMP, and to IPTC as well where the file has IPTC.
enum MetaField: String {
    case headline, caption, keywords, creator, credit, copyright, title, city, state, country, location,
         event, instructions, source, jobID
    // 0.18.13: the rest of Photo Mechanic's IPTC fields (the user's IPTC template).
    case category, suppCategories, captionWriter, dateCreated, copyrightURL, copyrightMarked, usageTerms,
         countryCode, personsShown, featuredOrg,
         contactAddress, contactCity, contactState, contactZip, contactCountry, contactPhone, contactEmail,
         lcSublocation, lcCity, lcState, lcCountry,
         // PhotoLab: IPTC Extension Location Shown, and the ISO codes of both locations (Photo Mechanic).
         lcCountryCode, lsSublocation, lsCity, lsState, lsCountry, lsCountryCode

    static let all: [MetaField] = [.headline, .caption, .captionWriter, .keywords, .category, .suppCategories,
                                   .title, .event, .personsShown, .featuredOrg, .instructions, .jobID, .dateCreated,
                                   .creator, .credit, .source, .copyright, .copyrightMarked, .copyrightURL, .usageTerms,
                                   .location, .city, .state, .country, .countryCode,
                                   .lcSublocation, .lcCity, .lcState, .lcCountry, .lcCountryCode,
                                   .lsSublocation, .lsCity, .lsState, .lsCountry, .lsCountryCode,
                                   .contactAddress, .contactCity, .contactState, .contactZip, .contactCountry, .contactPhone, .contactEmail]

    /// Fields Find and Replace works in (not the date or the True/False field: a replaced text there
    /// would not be a date or True/False any more).
    static var textFields: [MetaField] { return all.filter { $0 != .dateCreated && $0 != .copyrightMarked } }

    /// The editor's groups (Photo Mechanic's order), in two columns.
    static let groups: [(title: String, column: Int, fields: [MetaField])] = [
        ("Description", 0, [.caption, .captionWriter, .headline, .keywords, .category, .suppCategories, .title, .event,
                            .personsShown, .featuredOrg, .instructions, .jobID, .dateCreated]),
        ("Photographer and copyright", 1, [.creator, .credit, .source, .copyright, .copyrightMarked, .copyrightURL, .usageTerms]),
        ("Location (IPTC Core)", 1, [.location, .city, .state, .country, .countryCode]),
        ("Location Created (where it was taken)", 0, [.lcSublocation, .lcCity, .lcState, .lcCountry, .lcCountryCode]),
        ("Location Shown", 0, [.lsSublocation, .lsCity, .lsState, .lsCountry, .lsCountryCode]),
        ("Photographer contact", 1, [.contactAddress, .contactCity, .contactState, .contactZip, .contactCountry, .contactPhone, .contactEmail]),
    ]

    var label: String {
        switch self {
        case .headline: return "Headline"
        case .caption: return "Description / Caption"
        case .keywords: return "Keywords"
        case .creator: return "Creator / Photographer"
        case .credit: return "Credit"
        case .copyright: return "Copyright"
        case .title: return "Title (Object Name)"
        case .city: return "City"
        case .state: return "State / Province"
        case .country: return "Country"
        case .location: return "Location (Sublocation)"
        case .event: return "Event"
        case .instructions: return "Special Instructions"
        case .source: return "Source"
        case .jobID: return "Job ID (Transmission Ref.)"
        case .category: return "Category"
        case .suppCategories: return "Supplemental Categories"
        case .captionWriter: return "Description Writers"
        case .dateCreated: return "Date Created"
        case .copyrightURL: return "Copyright URL"
        case .copyrightMarked: return "Copyright Marked"
        case .usageTerms: return "Rights Usage Terms"
        case .countryCode: return "ISO Country Code"
        case .personsShown: return "Persons Shown"
        case .featuredOrg: return "Featured Org. Name"
        case .contactAddress: return "Address"
        case .contactCity: return "City"
        case .contactState: return "State / Province"
        case .contactZip: return "Zip / Postal Code"
        case .contactCountry: return "Country"
        case .contactPhone: return "Phone"
        case .contactEmail: return "Email"
        case .lcSublocation: return "Sublocation"
        case .lcCity: return "City"
        case .lcState: return "State / Province"
        case .lcCountry: return "Country"
        case .lcCountryCode, .lsCountryCode: return "ISO Country Code"
        case .lsSublocation: return "Sublocation"
        case .lsCity: return "City"
        case .lsState: return "State / Province"
        case .lsCountry: return "Country"
        }
    }

    /// The label with its group where the label alone is ambiguous (reports, Find & Replace).
    var fullLabel: String {
        switch self {
        case .contactAddress, .contactCity, .contactState, .contactZip, .contactCountry, .contactPhone, .contactEmail: return "Contact " + label
        case .lcSublocation, .lcCity, .lcState, .lcCountry, .lcCountryCode: return "Location Created " + label
        case .lsSublocation, .lsCity, .lsState, .lsCountry, .lsCountryCode: return "Location Shown " + label
        default: return label
        }
    }

    /// ExifTool tag (group-qualified) in XMP.
    var xmp: String {
        switch self {
        case .headline: return "XMP-photoshop:Headline"
        case .caption: return "XMP-dc:Description"
        case .keywords: return "XMP-dc:Subject"
        case .creator: return "XMP-dc:Creator"
        case .credit: return "XMP-photoshop:Credit"
        case .copyright: return "XMP-dc:Rights"
        case .title: return "XMP-dc:Title"
        case .city: return "XMP-photoshop:City"
        case .state: return "XMP-photoshop:State"
        case .country: return "XMP-photoshop:Country"
        case .location: return "XMP-iptcCore:Location"
        case .event: return "XMP-iptcExt:Event"
        case .instructions: return "XMP-photoshop:Instructions"
        case .source: return "XMP-photoshop:Source"
        case .jobID: return "XMP-photoshop:TransmissionReference"
        case .category: return "XMP-photoshop:Category"
        case .suppCategories: return "XMP-photoshop:SupplementalCategories"
        case .captionWriter: return "XMP-photoshop:CaptionWriter"
        case .dateCreated: return "XMP-photoshop:DateCreated"
        case .copyrightURL: return "XMP-xmpRights:WebStatement"
        case .copyrightMarked: return "XMP-xmpRights:Marked"
        case .usageTerms: return "XMP-xmpRights:UsageTerms"
        case .countryCode: return "XMP-iptcCore:CountryCode"
        case .personsShown: return "XMP-iptcExt:PersonInImage"
        case .featuredOrg: return "XMP-iptcExt:OrganisationInImageName"
        case .contactAddress: return "XMP-iptcCore:CreatorAddress"
        case .contactCity: return "XMP-iptcCore:CreatorCity"
        case .contactState: return "XMP-iptcCore:CreatorRegion"
        case .contactZip: return "XMP-iptcCore:CreatorPostalCode"
        case .contactCountry: return "XMP-iptcCore:CreatorCountry"
        case .contactPhone: return "XMP-iptcCore:CreatorWorkTelephone"
        case .contactEmail: return "XMP-iptcCore:CreatorWorkEmail"
        case .lcSublocation: return "XMP-iptcExt:LocationCreatedSublocation"
        case .lcCity: return "XMP-iptcExt:LocationCreatedCity"
        case .lcState: return "XMP-iptcExt:LocationCreatedProvinceState"
        case .lcCountry: return "XMP-iptcExt:LocationCreatedCountryName"
        case .lcCountryCode: return "XMP-iptcExt:LocationCreatedCountryCode"
        case .lsSublocation: return "XMP-iptcExt:LocationShownSublocation"
        case .lsCity: return "XMP-iptcExt:LocationShownCity"
        case .lsState: return "XMP-iptcExt:LocationShownProvinceState"
        case .lsCountry: return "XMP-iptcExt:LocationShownCountryName"
        case .lsCountryCode: return "XMP-iptcExt:LocationShownCountryCode"
        }
    }

    /// ExifTool tag in IPTC (nil: no IPTC field).
    var iptc: String? {
        switch self {
        case .headline: return "IPTC:Headline"
        case .caption: return "IPTC:Caption-Abstract"
        case .keywords: return "IPTC:Keywords"
        case .creator: return "IPTC:By-line"
        case .credit: return "IPTC:Credit"
        case .copyright: return "IPTC:CopyrightNotice"
        case .title: return "IPTC:ObjectName"
        case .city: return "IPTC:City"
        case .state: return "IPTC:Province-State"
        case .country: return "IPTC:Country-PrimaryLocationName"
        case .location: return "IPTC:Sub-location"
        case .instructions: return "IPTC:SpecialInstructions"
        case .source: return "IPTC:Source"
        case .jobID: return "IPTC:OriginalTransmissionReference"
        case .category: return "IPTC:Category"
        case .suppCategories: return "IPTC:SupplementalCategories"
        case .captionWriter: return "IPTC:Writer-Editor"
        case .dateCreated: return "IPTC:DateCreated"
        case .countryCode: return "IPTC:Country-PrimaryLocationCode"
        default: return nil
        }
    }

    /// PhotoLab: "Synchronize location info" - the same place in the three location blocks
    /// (IPTC Core, Location Created, Location Shown): each row is one value.
    static let locationRows: [[MetaField]] = [
        [.location, .lcSublocation, .lsSublocation],
        [.city, .lcCity, .lsCity],
        [.state, .lcState, .lsState],
        [.country, .lcCountry, .lsCountry],
        [.countryCode, .lcCountryCode, .lsCountryCode],
    ]
    /// The other fields that hold the same place as `f` (empty: not a location field).
    var locationTwins: [MetaField] {
        guard let r = MetaField.locationRows.first(where: { $0.contains(self) }) else { return [] }
        return r.filter { $0 != self }
    }

    /// Lists (several values).
    var isList: Bool { return [.keywords, .creator, .suppCategories, .personsShown, .featuredOrg].contains(self) }

    /// 0.18.13: a value as Find keeps it (and as ExifTool reads it): dates "YYYY:MM:DD[ HH:MM:SS[+hh:mm]]",
    /// Copyright Marked "True" / "False"; everything else trimmed.
    func canonical(_ v: String) -> String {
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .dateCreated:
            var u = Array(t.unicodeScalars)
            for k in 0..<min(10, u.count) where u[k] == "-" { u[k] = ":" }
            if u.count > 10 && u[10] == "T" { u[10] = " " }
            var o = ""
            o.unicodeScalars.append(contentsOf: u)
            return o
        case .copyrightMarked:
            switch t.lowercased() {
            case "true", "yes", "1", "copyrighted": return "True"
            case "false", "no", "0", "public domain": return "False"
            default: return t
            }
        default:
            return t
        }
    }

    /// nil = the value can be written; else what is wrong with it (shown in the editor).
    func problem(_ v: String) -> String? {
        let c = canonical(v)
        if c.isEmpty { return nil }
        switch self {
        case .dateCreated:
            let ok = c.range(of: "^[0-9]{4}:[0-9]{2}:[0-9]{2}( [0-9]{2}:[0-9]{2}(:[0-9]{2}(\\.[0-9]+)?)?([+-][0-9]{2}:[0-9]{2}|Z)?)?$", options: .regularExpression) != nil
            return ok ? nil : "Date Created: type it as YYYY-MM-DD (e.g. 2026-11-26), optionally with a time"
        case .copyrightMarked:
            return c == "True" || c == "False" ? nil : "Copyright Marked: True (copyrighted), False (public domain) or empty"
        default:
            return nil
        }
    }

    /// The most bytes the IPTC field holds (ExifTool cuts longer values to this; so does Find).
    var iptcMaxBytes: Int {
        switch self {
        case .caption: return 2000
        case .headline, .instructions: return 256
        case .copyright: return 128
        case .title, .keywords, .country: return 64
        case .category, .countryCode, .lcCountryCode, .lsCountryCode: return 3
        case .dateCreated: return 8
        default: return 32
        }
    }
}

/// 0.18.14: how a changed file is put on the disk before Find goes on.
enum FlushMode: Int {
    /// F_FULLFSYNC: on the disk itself, past the drive's own cache (safe against a power cut a moment later).
    case full = 0
    /// fsync: handed to the drive (its cache may still hold it for a moment).
    case normal = 1
    /// None: left to macOS to write within seconds, as ExifTool and most apps do (safe if Find stops;
    /// a power cut or macOS crash in those seconds can leave that file's metadata half-written).
    case none = 2
}

/// What to change. Fields not mentioned are left exactly as they are.
struct MetaChange: Equatable {
    /// 1-5 stars; 0 removes the rating; nil leaves it.
    var rating: Int? = nil
    /// Photo Mechanic colour class 1-8; 0 removes it; nil leaves it (0.14).
    var colorClass: Int? = nil
    /// New values (an empty string clears the field). Lists: values separated by commas or semicolons.
    var set: [MetaField: String] = [:]
    /// Keywords added to those already there (not replacing them).
    var addKeywords: [String] = []
    /// alpha.73 (Rotate Left / Right, as Photo Mechanic): the orientation tag 1-8 to write (EXIF inside JPEG /
    /// TIFF, XMP tiff:Orientation in sidecars and inside RAWs); nil leaves it.
    var orientation: Int? = nil
    /// alpha.73: quarter turns clockwise (-1 = left) from each picture's own orientation; writeMetadata reads
    /// that orientation and turns this into `orientation`.
    var rotate: Int? = nil

    var isEmpty: Bool { return rating == nil && colorClass == nil && set.isEmpty && addKeywords.isEmpty && orientation == nil && (rotate ?? 0) % 4 == 0 }

    /// 0.18.10: this change followed by `later` (for changes queued in the background: one write).
    func then(_ later: MetaChange) -> MetaChange {
        var m = self
        if let r = later.rating { m.rating = r }
        if let c = later.colorClass { m.colorClass = c }
        for (k, v) in later.set { m.set[k] = v }
        if later.set[.keywords] != nil { m.addKeywords = [] }
        for k in later.addKeywords where !m.addKeywords.contains(k) { m.addKeywords.append(k) }
        if let o = later.orientation { m.orientation = o; m.rotate = nil }
        if let r = later.rotate {
            if let o = m.orientation { m.orientation = MetaPlan.rotated(o, r) } else { m.rotate = (m.rotate ?? 0) + r }
        }
        return m
    }

    /// Several (picture, change) lists, in the order they were made, as one list (one change per picture).
    static func merged(_ lists: [[(image: String, change: MetaChange)]]) -> [(image: String, change: MetaChange)] {
        var order: [String] = []
        var byImage: [String: MetaChange] = [:]
        for l in lists {
            for it in l {
                if let c = byImage[it.image] { byImage[it.image] = c.then(it.change) } else { order.append(it.image); byImage[it.image] = it.change }
            }
        }
        return order.map { (image: $0, change: byImage[$0]!) }
    }

    static func == (a: MetaChange, b: MetaChange) -> Bool {
        return a.rating == b.rating && a.colorClass == b.colorClass && a.set == b.set && a.addKeywords == b.addKeywords
            && a.orientation == b.orientation && a.rotate == b.rotate
    }

    var describe: String {
        var parts: [String] = []
        if let r = rating { parts.append(r == 0 ? "rating removed" : "rating \(r)") }
        if let c = colorClass { parts.append(c == 0 ? "colour class removed" : "colour class \(c)") }
        for f in MetaField.all where set[f] != nil { parts.append(set[f]!.isEmpty ? "\(f.label) cleared" : "\(f.label) set") }
        if !addKeywords.isEmpty { parts.append("keywords added: \(addKeywords.joined(separator: ", "))") }
        if let o = orientation { parts.append("orientation \(o)") }
        if let r = rotate, r % 4 != 0 { parts.append("rotated \(r > 0 ? "right" : "left")") }
        return parts.isEmpty ? "nothing" : parts.joined(separator: "; ")
    }
}

/// Where one picture's metadata is written.
struct MetaTarget: Equatable {
    enum Kind: Equatable {
        case embedded(iptc: Bool)        // into the picture file itself
        case embeddedRaw                 // into a RAW file itself (IPTC + XMP fields; 0.18)
        case sidecarExisting             // update the existing .xmp
        case sidecarNew                  // create a new .xmp (none exists)
        case unsupported(String)         // reason
    }
    let image: String
    /// The file actually written (the picture or its sidecar).
    let file: String
    let kind: Kind

    var isSidecar: Bool {
        if case .sidecarExisting = kind { return true }
        if case .sidecarNew = kind { return true }
        return false
    }

    static func == (a: MetaTarget, b: MetaTarget) -> Bool { return a.image == b.image && a.file == b.file && a.kind == b.kind }
}

enum MetaPlan {
    static let embeddedXMPAndIPTC: Set<String> = ["jpg", "jpeg", "jpe", "tif", "tiff"]

    // MARK: Which set is current (0.18)

    enum Source: Equatable { case embedded, sidecar }

    /// The picture's own metadata or its sidecar's: whichever FILE was changed last. A tie (written
    /// together) counts as the sidecar - after Find writes both they hold the same values anyway.
    static func current(imageModified: Double, sidecarModified: Double?) -> Source {
        guard let s = sidecarModified else { return .embedded }
        return s >= imageModified ? .sidecar : .embedded
    }

    /// PhotoLab S6 (lab rule, 2026-11-27): when BOTH sides carry xmp:MetadataDate, the newer metadata
    /// date wins (a tie counts as the sidecar) - file dates change when files are copied, metadata dates
    /// don't. Otherwise the file dates decide, as above. The winner is always taken whole.
    static func current(imageModified: Double, sidecarModified: Double?, imageMetadataDate: Double?, sidecarMetadataDate: Double?) -> Source {
        guard sidecarModified != nil else { return .embedded }
        if let i = imageMetadataDate, let s = sidecarMetadataDate { return s >= i ? .sidecar : .embedded }
        return current(imageModified: imageModified, sidecarModified: sidecarModified)
    }

    /// "2026-11-27T10:30:00+01:00", "2026-11-27T10:30:00.25Z", "2026-11-27T10:30", "2026:11:27 10:30:00"
    /// -> seconds since 1970 (no zone = UTC). Nil if it isn't a date.
    static func xmpDate(_ s0: String) -> Double? {
        var s = s0.trimmingCharacters(in: .whitespaces)
        if s.count >= 10 {
            var u = Array(s)
            if u[4] == ":" && u[7] == ":" { u[4] = "-"; u[7] = "-" }
            if u.count > 10 && u[10] == " " { u[10] = "T" }
            s = String(u)
        }
        var zone = 0
        if s.hasSuffix("Z") { s = String(s.dropLast()) }
        else if s.count > 19, let sign = s.index(s.endIndex, offsetBy: -6, limitedBy: s.startIndex),
            s[sign] == "+" || s[sign] == "-" {
            let z = String(s[s.index(after: sign)...]).split(separator: ":")
            if z.count == 2, let h = Int(z[0]), let m = Int(z[1]) { zone = (h * 3600 + m * 60) * (s[sign] == "-" ? -1 : 1) }
            s = String(s[..<sign])
        }
        if let dot = s.index(of: ".") { s = String(s[..<dot]) }
        let parts = s.split(separator: "T")
        let d = parts.first.map { $0.split(separator: "-").compactMap { Int($0) } } ?? []
        guard d.count == 3, d[1] >= 1, d[1] <= 12, d[2] >= 1, d[2] <= 31 else { return nil }
        let t = parts.count > 1 ? parts[1].split(separator: ":").compactMap { Int($0) } : []
        var c = DateComponents()
        c.year = d[0]; c.month = d[1]; c.day = d[2]
        c.hour = t.count > 0 ? t[0] : 0; c.minute = t.count > 1 ? t[1] : 0; c.second = t.count > 2 ? t[2] : 0
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let date = cal.date(from: c) else { return nil }
        return date.timeIntervalSince1970 - Double(zone)
    }

    /// The file whose metadata is current for `image` (the picture or its sidecar).
    static func currentFile(for image: String, sidecarFor: (String) -> String? = { Sidecars.find(for: $0) }) -> (file: String, source: Source) {
        guard let sc = sidecarFor(image) else { return (image, .embedded) }
        var e: Int32 = 0
        let im = Sys.statInfo(image, &e)?.modified ?? 0
        let sm = Sys.statInfo(sc, &e)?.modified
        // PhotoLab S6: the metadata dates first, when both sides have one.
        let sd = XMPReader.read(path: sc)?.metadataDate
        let id = sd == nil ? nil : imageMetadataDate?(image)
        return current(imageModified: im, sidecarModified: sm, imageMetadataDate: id, sidecarMetadataDate: sd) == .sidecar
            ? (sc, .sidecar) : (image, .embedded)
    }

    /// PhotoLab S6: a picture's own xmp:MetadataDate (set by the macOS side; nil on Linux tests).
    static var imageMetadataDate: ((String) -> Double?)?

    /// The complete set a RAW and its sidecar are both written with: everything the current set holds,
    /// with the change on top (so neither keeps a value the other lacks).
    static func complete(_ c: MetaChange, current rec: [String: Any]) -> MetaChange {
        var full = MetaChange()
        full.rating = c.rating ?? currentRating(in: rec)
        full.colorClass = c.colorClass ?? currentColorClass(in: rec)
        full.orientation = c.orientation
        for f in MetaField.all { full.set[f] = c.set[f] ?? current(f, in: rec) }
        if !c.addKeywords.isEmpty {
            var kw = listValues(full.set[.keywords] ?? "")
            for k in c.addKeywords where !kw.contains(k) { kw.append(k) }
            full.set[.keywords] = kw.joined(separator: ", ")
        }
        return full
    }
    static let embeddedXMPOnly: Set<String> = ["png", "heic", "heif"]

    /// Where each picture's data goes. `sidecarFor` finds an existing sidecar (Sidecars.find; lstat only).
    /// Several pictures sharing one sidecar (RAW+... ) are written once.
    /// 0.18.6 (Settings > Photography): the three places metadata is written, all on by default:
    /// 1 the .xmp sidecar of RAW pictures (made when missing; an existing one is ALWAYS kept up to date,
    /// or Photo Mechanic would show its old values), 2 the XMP inside RAW files (JPEG/TIFF always have
    /// their XMP inside - it is their only XMP), 3 the IPTC inside every picture that can hold it.
    /// Stars and colour classes are XMP only, so a RAW always gets the sidecar or embedded XMP.
    static var writeSidecar = true
    /// 0.18.8 (Settings): change only the metadata part of RAW/TIFF/JPEG files when possible (InPlaceMeta).
    static var inPlace = false
    /// 0.18.10: how an in-place change is checked: ExifTool reads every value back (true, safest), or
    /// Find reads back the bytes it wrote and checks the file's structure (false, fastest).
    static var inPlaceExifToolCheck = true
    static var writeEmbeddedXMP = true
    static var writeEmbeddedIPTC = true
    /// 0.18.11 Find's own fast path (Settings > Photography > "Speed: Find's own reader and writer"):
    /// read the old values with Find's own reader (ExifTool only for files it can't read itself),
    static var nativeRead = true
    /// write .xmp sidecars itself (a new version beside the old, read back, then swapped in),
    static var nativeSidecar = true
    /// and also have ExifTool read back what Find wrote itself (off = Find's own reading-back only).
    static var nativeExifToolDoubleCheck = false
    /// How each changed file is put on the disk (0.18.14: three choices).
    static var flush: FlushMode = .full
    static var fullFlush: Bool { return flush == .full }
    /// Inside the file at all (RAW included).
    static var writeInsideRaw: Bool {
        get { return writeEmbeddedXMP || writeEmbeddedIPTC }
        set { writeEmbeddedXMP = newValue; writeEmbeddedIPTC = newValue }
    }

    /// What a target gets: XMP fields, IPTC fields (IPTC only inside files of types that hold it).
    static func places(for t: MetaTarget) -> (xmp: Bool, iptc: Bool) {
        switch t.kind {
        case .sidecarNew, .sidecarExisting: return (true, false)
        case .embedded(let i): return (true, i && writeEmbeddedIPTC)
        case .embeddedRaw: return (writeEmbeddedXMP || Sidecars.isDNG(t.image), writeEmbeddedIPTC)   // alpha.6: DNG XMP always inside
        case .unsupported: return (false, false)
        }
    }

    /// Does writing `c` to `t` change anything there? (e.g. a rating has no IPTC field)
    static func hasEffect(_ c: MetaChange, for t: MetaTarget) -> Bool {
        return writeArgs(c, for: t).contains { $0.hasPrefix("-") && $0.contains("=") && !$0.hasPrefix("-IPTC:CodedCharacterSet") }
    }
    /// 0.18.5 (Settings > Photography): how files that are rewritten (JPEG, TIFF, RAW inside) are checked.
    static var writeMode: MetaWriteMode = .fingerprint

    static func targets(_ images: [String], sidecarFor: (String) -> String? = { Sidecars.find(for: $0) }) -> [MetaTarget] {
        var out: [MetaTarget] = []
        var sidecarsSeen = Set<String>()
        for img in images {
            let name = Paths.lastComponent(img)
            let ext = Paths.fileExtension(name).lowercased()
            if PhotoFormats.isSidecar(name) {
                out.append(MetaTarget(image: img, file: img, kind: .unsupported("an XMP sidecar itself - rate its picture instead")))
            } else if Sidecars.isDNG(name) {
                // 1.0.0-alpha.6: a DNG is written inside (XMP always - stars and colour classes are XMP - and
                // IPTC as set), never given a new sidecar, whatever the sidecar settings say. alpha.131 (user):
                // a DNG from a camera that shoots DNG owns the sidecar it has (Sidecars.find), which is kept
                // up to date with it.
                out.append(MetaTarget(image: img, file: img, kind: .embeddedRaw))
                if let existing = sidecarFor(img), !sidecarsSeen.contains(existing) {
                    sidecarsSeen.insert(existing)
                    out.append(MetaTarget(image: img, file: existing, kind: .sidecarExisting))
                }
            } else if PhotoFormats.raw.contains(ext) {
                // 0.18.6: the three places as set - inside the RAW (embedded XMP and/or IPTC), and its
                // sidecar (made when there is none; one shared by several pictures is written once).
                // With nothing inside and no sidecar wanted, the sidecar anyway: a RAW must be written somewhere.
                if writeInsideRaw { out.append(MetaTarget(image: img, file: img, kind: .embeddedRaw)) }
                if let existing = sidecarFor(img) {
                    if !sidecarsSeen.contains(existing) {
                        sidecarsSeen.insert(existing)
                        out.append(MetaTarget(image: img, file: existing, kind: .sidecarExisting))
                    }
                } else if writeSidecar || !writeEmbeddedXMP {
                    out.append(newSidecar(for: img))
                }
            } else if embeddedXMPAndIPTC.contains(ext) {
                out.append(MetaTarget(image: img, file: img, kind: .embedded(iptc: true)))
            } else if embeddedXMPOnly.contains(ext) {
                out.append(MetaTarget(image: img, file: img, kind: .embedded(iptc: false)))
            } else if ext == "psd" {
                // alpha.60 (user): PSDs hold XMP and IPTC inside, as TIFFs do; their picture is checked
                // natively after the write (PSDImageCheck).
                out.append(MetaTarget(image: img, file: img, kind: .embedded(iptc: true)))
            } else if ext == "pdf" {
                // alpha.132 (Approved plugin): XMP inside the PDF, written by ExifTool as an incremental update and
                // checked natively afterwards (PDFUpdateCheck: the original is an unchanged prefix of the new file).
                out.append(MetaTarget(image: img, file: img, kind: .embedded(iptc: false)))
            } else if PhotoFormats.photoshop.contains(ext) {
                out.append(MetaTarget(image: img, file: img, kind: .unsupported("PSB (large document) files are not written")))
            } else {
                out.append(MetaTarget(image: img, file: img, kind: .unsupported("\(ext.uppercased()) files are not written")))
            }
        }
        return out
    }

    /// A new sidecar for a RAW whose own file couldn't be written (0.18 fallback).
    static func newSidecar(for img: String) -> MetaTarget {
        let name = Paths.lastComponent(img)
        return MetaTarget(image: img, file: Paths.join(Paths.parent(img), Paths.baseName(name) + ".xmp"), kind: .sidecarNew)
    }

    /// Split a typed list ("a, b; c") into values.
    /// PhotoLab P18 (PhotoLab 1's Quick Edit): the smart field's value merged into a field.
    /// Set: replaced. List fields: the values not there yet are added (case-insensitive), order kept.
    /// Text fields: each value not already in the text is added after ", ".
    static func smartMerge(_ cur: String, _ raw: String, list: Bool, set: Bool) -> String {
        if set { return raw }
        let toks = listValues(raw)
        if list {
            var out = listValues(cur)
            for t in toks where !out.contains(where: { $0.lowercased() == t.lowercased() }) { out.append(t) }
            return out.joined(separator: ", ")
        }
        var out = cur
        for t in (toks.isEmpty ? [raw] : toks) where !t.isEmpty && !out.lowercased().contains(t.lowercased()) {
            out = out.trimmingCharacters(in: .whitespaces).isEmpty ? t : out + ", " + t
        }
        return out
    }

    static func listValues(_ s: String) -> [String] {
        return s.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// ExifTool arguments for a change (the file names are added by the caller).
    /// `pmPrefs`: the file has Photo Mechanic's combined field (photomechanic:Prefs), kept in step.
    static func writeArgs(_ c: MetaChange, for t: MetaTarget, pmPrefs: Bool = false) -> [String] {
        // 0.18.6: XMP and IPTC as the Settings say (a RAW's IPTC where its type has it - ExifTool skips it where not).
        let (xmp, iptc) = places(for: t)
        // A new sidecar is created from nothing (ExifTool makes a new .xmp); otherwise the copy is
        // changed in place, keeping its Finder tags, labels and creation date.
        var a: [String] = t.kind == .sidecarNew ? [] : ["-overwrite_original_in_place"]
        a += ["-charset", "iptc=UTF8"]
        if iptc { a.append("-IPTC:CodedCharacterSet=UTF8") }
        if xmp, let r = c.rating {
            a.append(r <= 0 ? "-XMP-xmp:Rating=" : "-XMP-xmp:Rating=\(min(5, r))")
        }
        if xmp, let cc = c.colorClass {
            // Photo Mechanic's own field (its XMP namespace), as Photo Mechanic writes it.
            a.append(cc <= 0 ? "-XMP-photomech:ColorClass=" : "-XMP-photomech:ColorClass=\(min(8, cc))")
            // PhotoLab: ColorClass is the master; xmp:Label follows it - the class's name, as Photo
            // Mechanic writes it with its Label sync on (alpha.90).
            a.append("-XMP-xmp:Label=" + (MetaPlan.labelName(cc) ?? ""))
        }
        if xmp && pmPrefs && t.kind != .sidecarNew, let arg = PMPrefs.exifToolArg(colorClass: c.colorClass, rating: c.rating) {
            a.append(arg)
        }
        if let o = c.orientation, o >= 1 && o <= 8 {
            if xmp { a.append("-XMP-tiff:Orientation#=\(o)") }
            if case .embedded = t.kind { a.append("-EXIF:Orientation#=\(o)") }      // JPEG / TIFF / PSD: the EXIF one too
        }
        for f in MetaField.all {
            guard let v = c.set[f] else { continue }
            var tags: [String] = xmp ? [f.xmp] : []
            if iptc, let i = f.iptc { tags.append(i) }
            for tag in tags {
                if f.isList {
                    a.append("-\(tag)=")                           // clear, then each value
                    for item in listValues(v) { a.append("-\(tag)=\(item)") }
                } else {
                    var w = f.canonical(v)
                    if f == .dateCreated && tag.hasPrefix("IPTC:") { w = String(w.prefix(10)) }   // IPTC: the date only
                    a.append("-\(tag)=\(w)")
                }
            }
        }
        if !c.addKeywords.isEmpty {
            var tags: [String] = xmp ? [MetaField.keywords.xmp] : []
            if iptc, let i = MetaField.keywords.iptc { tags.append(i) }
            for tag in tags {
                for k in c.addKeywords { a.append("-\(tag)-=\(k)"); a.append("-\(tag)+=\(k)") }   // no duplicates
            }
        }
        return a
    }

    /// Tags read back to check a write, and to remember old values for Undo.
    static func readTags(for t: MetaTarget) -> [String] {
        var iptc = false
        if case .embedded(let i) = t.kind { iptc = i }
        var tags = ["-XMP-xmp:Rating", "-XMP-photomech:ColorClass", "-XMP-xmp:Label", "-XMP-tiff:Orientation#", "-EXIF:Orientation#",
                    "-" + PMPrefs.key + "#"]
        for f in MetaField.all {
            tags.append("-" + f.xmp)
            if iptc, let i = f.iptc { tags.append("-" + i) }
        }
        return tags
    }

    static func values(_ any: Any?) -> [String] {
        if let a = any as? [Any] { return a.map { "\($0)" } }
        if let s = any as? String { return [s] }
        if let n = any as? NSNumber { return [n.stringValue] }
        if let x = any { return ["\(x)"] }
        return []
    }

    /// One field's current value from an ExifTool JSON record (-G1), as typed in the editor.
    static func current(_ f: MetaField, in rec: [String: Any]) -> String {
        let v = values(rec[f.xmp]).filter { !$0.isEmpty }
        let use = v.isEmpty && f.iptc != nil ? values(rec[f.iptc!]) : v
        return use.map { f.canonical($0) }.joined(separator: f.isList ? ", " : " ")
    }

    /// 0.18.13: `s` cut to at most `n` UTF-8 bytes, at a character boundary (IPTC field sizes).
    static func iptcCut(_ s: String, _ n: Int) -> String {
        if s.utf8.count <= n { return s }
        var o = ""
        var bytes = 0
        for c in s.unicodeScalars {
            let k = String(c).utf8.count
            if bytes + k > n { break }
            o.unicodeScalars.append(c)
            bytes += k
        }
        return o
    }

    /// An IPTC value read back: as written, or cut to the field's size (ExifTool cuts by bytes, maybe
    /// inside a character - so a few bytes short is accepted when the rest is the same).
    static func iptcMatches(_ got: String, _ want: String, _ n: Int) -> Bool {
        if got == want { return true }
        if want.utf8.count <= n { return false }
        let g = Array(got.utf8), w = Array(want.utf8)
        return g.count <= n && g.count >= n - 3 && Array(w.prefix(g.count)) == g
    }

    /// alpha.73: an orientation value read with "#" (a number 1-8); 0 = none / not a number.
    static func currentOrientation(_ any: Any?) -> Int {
        guard let s = values(any).first, let n = Int(s.trimmingCharacters(in: .whitespaces)), n >= 1 && n <= 8 else { return 0 }
        return n
    }
    /// A picture's orientation as Photo Mechanic shows it: the XMP one (a sidecar's, or inside), else the EXIF
    /// one, else 1 (upright).
    static func orientation(in rec: [String: Any]) -> Int {
        let x = currentOrientation(rec["XMP-tiff:Orientation"])
        if x != 0 { return x }
        let e = currentOrientation(rec["IFD0:Orientation"])
        return e != 0 ? e : 1
    }
    /// Orientation `o` turned `quarterTurns` x 90 degrees clockwise (negative: anticlockwise). Upright:
    /// 1 -> 6 -> 3 -> 8 -> 1; mirrored: 2 -> 7 -> 4 -> 5 -> 2.
    static func rotated(_ o: Int, _ quarterTurns: Int) -> Int {
        let plain = [1, 6, 3, 8], mirrored = [2, 7, 4, 5]
        let cycle = mirrored.contains(o) ? mirrored : plain
        let i = cycle.index(of: o) ?? 0
        let n = ((i + quarterTurns) % 4 + 4) % 4
        return cycle[n]
    }

    static func currentRating(in rec: [String: Any]) -> Int {
        return Int(values(rec["XMP-xmp:Rating"]).first ?? "") ?? 0
    }

    /// alpha.90 (user: PhotoLab and Photo Mechanic fully compatible): Photo Mechanic, with "Synchronize
    /// Color Class with IPTC/XMP Label" on, writes the class's NAME (as set in its Preferences) as
    /// xmp:Label, and gives a picture the class whose name its Label matches. PhotoLab does the same with
    /// its own eight names (Settings > Contact Sheet, which must match Photo Mechanic's). Set by the app at
    /// launch and when the names change; Photo Mechanic 6's defaults until then.
    static var classNames: [String] = ColorClassNames.pm6
    /// The xmp:Label written with colour class 1-8; nil for 0 (Label removed).
    static func labelName(_ cc: Int) -> String? {
        let n = classNames
        guard cc >= 1 && cc <= 8 && cc <= n.count else { return nil }
        let s = n[cc - 1].trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }
    /// The class whose name a Label is (case and spaces ignored), as Photo Mechanic reads it; nil: none.
    static func colorClass(forLabel label: String?) -> Int? {
        guard let l = label?.trimmingCharacters(in: .whitespaces).lowercased(), !l.isEmpty else { return nil }
        let n = classNames
        for i in 0..<min(8, n.count) where n[i].trimmingCharacters(in: .whitespaces).lowercased() == l { return i + 1 }
        return nil
    }

    /// Colour class 0-8 (ExifTool may print "1 (Winner)": the number is what counts).
    static func currentColorClass(in rec: [String: Any]) -> Int {
        let s = values(rec["XMP-photomech:ColorClass"]).first ?? ""
        return Int(String(s.prefix(while: { $0 >= "0" && $0 <= "9" }))) ?? 0
    }

    /// alpha.51: does the file already have what the change asks for (so it need not be written)? The
    /// same test as the check after a write, plus the xmp:Label kept in step with the colour class (P11).
    static func unchanged(_ c: MetaChange, current rec: [String: Any], target t: MetaTarget) -> Bool {
        guard !rec.isEmpty, verify(c, readBack: rec, target: t) == nil else { return false }
        if let cc = c.colorClass, places(for: t).xmp {
            let want = labelName(max(0, min(8, cc))) ?? ""
            if (values(rec["XMP-xmp:Label"]).first ?? "") != want { return false }
        }
        // alpha.90: Photo Mechanic's combined field, where the file has one, in step too.
        if places(for: t).xmp, let p = PMPrefs.parse(values(rec[PMPrefs.key]).first ?? "") {
            if let cc = c.colorClass, p.colorClass != max(0, min(8, cc)) { return false }
            if let r = c.rating, p.rating != max(0, min(5, r)) { return false }
        }
        return true
    }

    /// Does the record read back after writing match the change? nil = yes, else the first difference.
    static func verify(_ c: MetaChange, readBack rec: [String: Any], target t: MetaTarget) -> String? {
        let xmp = places(for: t).xmp
        if xmp, let r = c.rating {
            let got = currentRating(in: rec)
            if got != max(0, min(5, r)) { return "rating is \(got), expected \(r)" }
        }
        if xmp, let cc = c.colorClass {
            let got = currentColorClass(in: rec)
            if got != max(0, min(8, cc)) { return "colour class is \(got), expected \(cc)" }
        }
        if xmp, let p = PMPrefs.parse(values(rec[PMPrefs.key]).first ?? "") {
            if let cc = c.colorClass, p.colorClass != max(0, min(8, cc)) { return "Photo Mechanic's Prefs say class \(p.colorClass), expected \(cc)" }
            if let r = c.rating, p.rating != max(0, min(5, r)) { return "Photo Mechanic's Prefs say rating \(p.rating), expected \(r)" }
        }
        if let o = c.orientation {
            if xmp, currentOrientation(rec["XMP-tiff:Orientation"]) != o { return "orientation (XMP) is \(values(rec["XMP-tiff:Orientation"]).first ?? "none"), expected \(o)" }
            if case .embedded = t.kind, currentOrientation(rec["IFD0:Orientation"]) != o {
                return "orientation (EXIF) is \(values(rec["IFD0:Orientation"]).first ?? "none"), expected \(o)"
            }
        }
        // IPTC checked inside JPEG/TIFF; inside a RAW only XMP (not every RAW type holds IPTC).
        var iptc = false
        if case .embedded = t.kind { iptc = places(for: t).iptc }
        for f in MetaField.all {
            guard let want = c.set[f] else { continue }
            var tags: [String] = xmp ? [f.xmp] : []
            if iptc, let i = f.iptc { tags.append(i) }
            for tag in tags {
                let isIPTC = tag.hasPrefix("IPTC:")
                let got = values(rec[tag]).map { f.canonical($0) }
                if f.isList {
                    let w = listValues(want).map { f.canonical($0) }
                    let ok = isIPTC ? (got.count == w.count && Array(zip(got, w)).allSatisfyCompat { iptcMatches($0.0, $0.1, f.iptcMaxBytes) }) : got == w
                    if !ok { return "\(tag) is [\(got.joined(separator: ", "))]" }
                } else {
                    var w = f.canonical(want)
                    if isIPTC && f == .dateCreated { w = String(w.prefix(10)) }
                    let g = got.first ?? ""
                    let ok = isIPTC ? iptcMatches(g, w, f.iptcMaxBytes) : g == w
                    if !ok { return "\(tag) is \"\(g)\"" }
                }
            }
        }
        if xmp && !c.addKeywords.isEmpty {
            let got = Set(values(rec[MetaField.keywords.xmp]))
            for k in c.addKeywords where !got.contains(k) { return "keyword \"\(k)\" missing" }
        }
        return nil
    }

    /// The change that puts back what the file had before (for Undo).
    static func undoChange(for c: MetaChange, before rec: [String: Any]) -> MetaChange {
        var u = MetaChange()
        if c.rating != nil { u.rating = currentRating(in: rec) }
        if c.colorClass != nil { u.colorClass = currentColorClass(in: rec) }
        if c.orientation != nil { u.orientation = orientation(in: rec) }
        for f in MetaField.all where c.set[f] != nil { u.set[f] = current(f, in: rec) }
        if !c.addKeywords.isEmpty {
            u.set[.keywords] = current(.keywords, in: rec)
        }
        return u
    }
}

/// ExifTool, as FileOperations uses it for metadata (implemented on the Mac in ImageMeta.swift).
/// 0.18.5: how a file that is rewritten is made and checked (Settings > Photography). In every mode the
/// original stays untouched until the new version has been read back with every value as asked, and
/// the swap keeps the original under a hidden name until the new one is in place.
enum MetaWriteMode: Int {
    /// Safest, slowest: a separate working copy is made first and changed; picture data fingerprinted
    /// before and after (about 4 reads + 2 writes of each file).
    case workingCopy = 0
    /// Safe (default): ExifTool writes the new version straight beside the original; picture data
    /// fingerprinted before and after (about 3 reads + 1 write).
    case fingerprint = 1
    /// Fingerprint on this Mac's disks; the fast way on network shares.
    case fingerprintLocal = 2
    /// Fastest: new version beside the original, values checked, no picture fingerprint (1 read + 1 write).
    case fast = 3
}

protocol MetadataTool: class {
    /// 0.18.5: write a NEW file beside each given file, named `prefix` + its name, with these arguments.
    /// The given files are only read, never changed. nil = ran, or an error text.
    func writeBeside(_ args: [String], files: [String], prefix: String) -> String?
    /// MD5 of the picture data only (not the metadata), per file; missing when not supported.
    func imageHashes(_ files: [String]) -> [String: String]
    /// Write: run with these arguments on these files (absolute paths). nil = ran, or an error text.
    func write(_ args: [String], files: [String]) -> String?
    /// Read tags (-G1 JSON), keyed by file path.
    func read(_ tags: [String], files: [String]) -> [String: [String: Any]]
}

/// alpha.90: the colour class names (Settings > Contact Sheet) and the sets Settings offers - the same
/// as Photo Mechanic's snapshots, so PhotoLab can be set to what Photo Mechanic on the lab Macs uses.
/// Photo Mechanic 6's default (the lab's): 1 Red, 2 Yellow, 3 Green, 4 Blue, 5 Purple, 6 Cyan, 7 Brown,
/// 8 Trash. Adobe Bridge's default labels (Select, Second, Approved, Review, To Do) are its red, yellow,
/// green, blue and purple - classes 1-5 here; Bridge has nothing for 6-8.
enum ColorClassNames {
    static let pm6 = ["Red", "Yellow", "Green", "Blue", "Purple", "Cyan", "Brown", "Trash"]
    static let pmClassic = ["Winner", "Winner alt", "Superior", "Superior alt", "Typical", "Typical alt", "Extras", "Trash"]
    static let adobeBridge = ["Select", "Second", "Approved", "Review", "To Do", "Cyan", "Brown", "Trash"]

    /// The sets in the Settings menu, in its order (the first is the default).
    static let presets: [(title: String, names: [String])] = [
        ("Photo Mechanic 6 default", pm6), ("Photo Mechanic Classic", pmClassic), ("Adobe Bridge", adobeBridge),
    ]

    /// Two lists of eight "#RRGGBB" colours the same, give or take a little (a colour well's round trip).
    static func sameColours(_ a: [String], _ b: [String]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        for (x, y) in zip(a, b) {
            guard let p = Theme.rgb(x), let q = Theme.rgb(y) else { return false }
            if abs(p.0 - q.0) > 0.02 || abs(p.1 - q.1) > 0.02 || abs(p.2 - q.2) > 0.02 { return false }
        }
        return true
    }

    /// Which set these names are (index into presets), or nil: names of your own.
    static func preset(of names: [String]) -> Int? {
        return presets.index { $0.names == names }
    }

    /// The eight names to use. An empty name gets the default's. `chosen`: names saved by alpha.90 or
    /// later; before, Settings saved Photo Mechanic Classic's names as PhotoLab's defaults, so an
    /// untouched copy of them reads as the new default (Photo Mechanic 6's).
    static func resolved(saved: [String], chosen: Bool) -> [String] {
        let s = (0..<8).map { (i: Int) -> String in i < saved.count ? saved[i].trimmingCharacters(in: .whitespaces) : "" }
        if !chosen && s == pmClassic { return pm6 }
        return (0..<8).map { (i: Int) -> String in s[i].isEmpty ? pm6[i] : s[i] }
    }
}

/// alpha.90: Photo Mechanic's combined field photomechanic:Prefs, stored as "tagged:class:rating:frame"
/// ("0:3:2:-00001"). Photo Mechanic can show what this field says rather than ColorClass / Rating, so
/// where a file has it, PhotoLab keeps its class and rating parts in step (tag and frame untouched). It is
/// never added to a file that has none.
enum PMPrefs {
    /// The key in a read record (ExifTool -G1 with '#', and PhotoLab's own reader: the stored value).
    static let key = "XMP-photomech:Prefs"

    static func parse(_ raw: String) -> (tagged: String, colorClass: Int, rating: Int, frame: String)? {
        let p = raw.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard p.count == 4, let c = Int(p[1]), let r = Int(p[2]) else { return nil }
        return (p[0], c, r, p[3])
    }

    /// The field with this class and/or rating; nil when it can't be read (then it is left alone).
    static func updated(_ raw: String, colorClass: Int?, rating: Int?) -> String? {
        guard let p = parse(raw), colorClass != nil || rating != nil else { return nil }
        let c = colorClass.map { max(0, min(8, $0)) } ?? p.colorClass
        let r = rating.map { max(0, min(5, $0)) } ?? p.rating
        return "\(p.tagged):\(c):\(r):\(p.frame)"
    }

    /// For ExifTool: set the field from its own stored value, changed (a file without it: nothing set).
    static func exifToolArg(colorClass: Int?, rating: Int?) -> String? {
        guard colorClass != nil || rating != nil else { return nil }
        let c = colorClass.map { "\(max(0, min(8, $0)))" } ?? "$p[1]"
        let r = rating.map { "\(max(0, min(5, $0)))" } ?? "$p[2]"
        return "-" + key + "#<${" + key + "#;my @p=split(/:/,$_,4);$_=join(':',$p[0]," + c + "," + r + ",$p[3]) if @p==4}"
    }
}

extension PhotoFacts {
    /// alpha.90: the class shown - the picture's Photo Mechanic class, or else the class its Label names
    /// (Photo Mechanic does the same with its Label sync on; Lightroom and Bridge write only the Label).
    var shownColorClass: Int? {
        if let c = colorClass, c > 0 { return c }
        return MetaPlan.colorClass(forLabel: label)
    }
}
