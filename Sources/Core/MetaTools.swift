// MetaTools.swift (alpha.97, user)
// Metadata > Adjust Camera Dates and Times and Metadata > Delete Metadata, after Photo Mechanic's tools.
// The plain logic: which tags, the new values, what a file must read like afterwards. The writing is
// FileOperations.rewriteTags (a new version beside the original, read back, its picture proven unchanged,
// then swapped in). Pure Foundation, checked by --selfcheck (T-SAFE-100, T-SAFE-101).

import Foundation

// MARK: - Camera dates and times

/// A date and/or time as ExifTool shows it: "2026:11:21 10:30:00" (EXIF), "2026:11:21 10:30:00.12+02:00"
/// (XMP), "2026:11:21" (IPTC Date Created, a date-only XMP value), "10:30:00+02:00" (IPTC Time Created).
/// What follows the seconds (fraction, time zone) is kept as it was: only the clock is moved.
struct CaptureStamp: Equatable {
    var year = 0, month = 0, day = 0
    var hour = 0, minute = 0, second = 0
    var hasDate = true, hasTime = true, hasSeconds = true
    /// ".12", "+02:00", "Z", ".12-05:00" or "".
    var tail = ""

    static func parse(_ raw: String) -> CaptureStamp? {
        let c = Array(raw.trimmingCharacters(in: .whitespaces))
        var i = 0
        func num(_ n: Int) -> Int? {
            guard i + n <= c.count else { return nil }
            let part = String(c[i..<(i + n)])
            guard part.rangeOfCharacter(from: CharacterSet(charactersIn: "0123456789").inverted) == nil, let v = Int(part) else { return nil }
            i += n
            return v
        }
        func sep(_ allowed: String) -> Bool {
            guard i < c.count, allowed.contains(c[i]) else { return false }
            i += 1
            return true
        }
        var st = CaptureStamp()
        if let y = num(4), sep(":-"), let mo = num(2), sep(":-"), let d = num(2) {
            st.year = y; st.month = mo; st.day = d
            if i == c.count {
                st.hasTime = false
                st.hasSeconds = false
                return st.isValid ? st : nil
            }
            guard sep(" T") else { return nil }
        } else {
            i = 0
            st.hasDate = false
        }
        guard let h = num(2), sep(":"), let mi = num(2) else { return nil }
        st.hour = h; st.minute = mi
        let beforeSeconds = i
        if sep(":"), let se = num(2) {
            st.second = se
        } else {
            i = beforeSeconds
            st.hasSeconds = false
        }
        st.tail = i < c.count ? String(c[i...]) : ""
        if let f = st.tail.first, !".+-Z".contains(f) { return nil }
        return st.isValid ? st : nil
    }

    var isValid: Bool {
        if hasDate {
            guard year >= 1, year <= 9999, month >= 1, month <= 12, day >= 1,
                  day <= CaptureStamp.daysInMonth(year, month) else { return false }
        }
        if hasTime {
            guard hour >= 0, hour < 24, minute >= 0, minute < 60, second >= 0, second < 60 else { return false }
        }
        return hasDate || hasTime
    }

    /// As ExifTool writes it (colons in the date; the tail kept).
    var text: String {
        var parts: [String] = []
        if hasDate { parts.append(String(format: "%04d:%02d:%02d", year, month, day)) }
        if hasTime { parts.append(String(format: "%02d:%02d", hour, minute) + (hasSeconds ? String(format: ":%02d", second) : "") + tail) }
        return parts.joined(separator: " ")
    }

    /// Seconds from 1970-01-01 00:00 on the camera's own clock (no time zone); nil unless date AND time.
    var clockSeconds: Int? {
        guard hasDate && hasTime else { return nil }
        return CaptureStamp.daysFromCivil(year, month, day) * 86400 + hour * 3600 + minute * 60 + second
    }

    /// A full stamp (date and time, no tail) from clock seconds.
    static func fromClock(_ t: Int) -> CaptureStamp {
        var s = CaptureStamp()
        let days = floorDiv(t, 86400)
        let rest = t - days * 86400
        (s.year, s.month, s.day) = civilFromDays(days)
        s.hour = rest / 3600
        s.minute = (rest % 3600) / 60
        s.second = rest % 60
        return s
    }

    /// Moved by `secs` (negative = earlier). A date without a time moves as noon of that day would (so a
    /// few hours' correction leaves it, a day's moves it); a time without a date wraps round the clock.
    func shifted(by secs: Int) -> CaptureStamp {
        var s = self
        if let t = clockSeconds {
            let n = CaptureStamp.fromClock(t + secs)
            s.year = n.year; s.month = n.month; s.day = n.day
            s.hour = n.hour; s.minute = n.minute; s.second = n.second
        } else if hasDate {
            let n = CaptureStamp.fromClock(CaptureStamp.daysFromCivil(year, month, day) * 86400 + 12 * 3600 + secs)
            s.year = n.year; s.month = n.month; s.day = n.day
        } else {
            let t = ((hour * 3600 + minute * 60 + second + secs) % 86400 + 86400) % 86400
            s.hour = t / 3600; s.minute = (t % 3600) / 60; s.second = t % 60
        }
        if hasTime && secs % 60 != 0 { s.hasSeconds = true }
        return s
    }

    /// The same parts set to `t`'s ("use the adjusted time for all selected photos"). A fraction of a
    /// second is dropped (it belonged to the old time); a time zone is kept.
    func set(to t: CaptureStamp) -> CaptureStamp {
        var s = self
        if hasDate { s.year = t.year; s.month = t.month; s.day = t.day }
        if hasTime {
            s.hour = t.hour; s.minute = t.minute; s.second = t.second
            s.hasSeconds = true
            s.tail = CaptureStamp.zoneOnly(tail)
        }
        return s
    }

    static func zoneOnly(_ tail: String) -> String {
        var t = Substring(tail)
        if t.first == "." {
            t = t.dropFirst()
            while let f = t.first, "0123456789".contains(f) { t = t.dropFirst() }
        }
        return String(t)
    }

    /// The same moment on the clock (date, time and the time zone if `self` has one).
    func sameAs(_ o: CaptureStamp) -> Bool {
        if hasDate != o.hasDate || hasTime != o.hasTime { return false }
        if hasDate && (year != o.year || month != o.month || day != o.day) { return false }
        if hasTime && (hour != o.hour || minute != o.minute || second != o.second) { return false }
        if hasTime && !tail.isEmpty && tail != o.tail { return false }
        return true
    }

    // Days from 1970-01-01 in the proleptic Gregorian calendar (H. Hinnant's algorithm): no Calendar, no
    // time zone, so a capture time moves exactly as typed on every Mac.
    static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = floorDiv(y, 400)
        let yoe = y - era * 400
        let mp = (m + 9) % 12
        let doy = (153 * mp + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    static func civilFromDays(_ z0: Int) -> (Int, Int, Int) {
        let z = z0 + 719468
        let era = floorDiv(z, 146097)
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }

    static func daysInMonth(_ y: Int, _ m: Int) -> Int {
        let next = m == 12 ? daysFromCivil(y + 1, 1, 1) : daysFromCivil(y, m + 1, 1)
        return next - daysFromCivil(y, m, 1)
    }

    static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }
}

/// What Adjust Camera Dates and Times does to every selected picture.
enum CaptureAdjust: Equatable {
    /// Moved by this many seconds (Adjust Relative, or Adjust Absolute worked out from one picture).
    case shift(Int)
    /// Every picture gets this date and time ("Use the adjusted time for all selected photos").
    case setAll(CaptureStamp)
}

/// One file's capture-time values (written, or as they were - Undo).
struct CaptureValues {
    var image: String
    var file: String
    /// ExifTool tag (family-1 group:name) -> value as ExifTool writes it.
    var values: [String: String]
    /// The file's creation date (seconds since 1970) to give it, or nil to keep it.
    var created: Double?
    /// alpha.99: no file there yet - a new XMP sidecar is made (a RAW not written inside).
    var isNew = false
}

enum CaptureTimes {
    /// The capture time fields, as Photo Mechanic changes them: EXIF Date/Time Original and Digitized
    /// (in the picture, RAWs included), their XMP twins and Photoshop's Date Created, IPTC Date/Time Created
    /// and Digital Creation Date/Time. Only fields a file already has are changed; none is added.
    static let tags = ["ExifIFD:DateTimeOriginal", "ExifIFD:CreateDate",
                       "XMP-exif:DateTimeOriginal", "XMP-exif:DateTimeDigitized", "XMP-xmp:CreateDate", "XMP-photoshop:DateCreated",
                       "IPTC:DateCreated", "IPTC:TimeCreated", "IPTC:DigitalCreationDate", "IPTC:DigitalCreationTime"]
    /// IPTC keeps the date and the time apart: they move together.
    static let pairs: [(date: String, time: String)] = [("IPTC:DateCreated", "IPTC:TimeCreated"),
                                                        ("IPTC:DigitalCreationDate", "IPTC:DigitalCreationTime")]
    static var readArgs: [String] { return tags.map { "-" + $0 } }

    static func stamp(_ v: Any?) -> CaptureStamp? {
        guard let s = v as? String else { return nil }
        return CaptureStamp.parse(s)
    }

    /// The picture's capture time as the window shows it: EXIF Date/Time Original first.
    static func original(_ rec: [String: Any]) -> CaptureStamp? {
        for t in ["ExifIFD:DateTimeOriginal", "XMP-exif:DateTimeOriginal", "ExifIFD:CreateDate", "XMP-xmp:CreateDate", "XMP-photoshop:DateCreated"] {
            if let s = stamp(rec[t]), s.hasDate && s.hasTime { return s }
        }
        for p in pairs {
            if let d = stamp(rec[p.date]), d.hasDate, !d.hasTime, let t = stamp(rec[p.time]), t.hasTime, !t.hasDate {
                return joined(d, t)
            }
        }
        return nil
    }

    static func joined(_ d: CaptureStamp, _ t: CaptureStamp) -> CaptureStamp {
        var full = d
        full.hasTime = true
        full.hour = t.hour; full.minute = t.minute; full.second = t.second
        full.hasSeconds = t.hasSeconds
        full.tail = t.tail
        return full
    }

    /// The new values for the capture fields this record has (unchanged ones left out).
    static func plan(_ rec: [String: Any], _ a: CaptureAdjust) -> [String: String] {
        func apply(_ s: CaptureStamp) -> CaptureStamp {
            switch a {
            case .shift(let n): return s.shifted(by: n)
            case .setAll(let t): return s.set(to: t)
            }
        }
        var out: [String: String] = [:]
        let paired = Set(pairs.flatMap { [$0.date, $0.time] })
        for tag in tags where !paired.contains(tag) {
            guard let s = stamp(rec[tag]) else { continue }
            out[tag] = apply(s).text
        }
        for p in pairs {
            let d = stamp(rec[p.date]).flatMap { $0.hasDate && !$0.hasTime ? $0 : nil }
            let t = stamp(rec[p.time]).flatMap { $0.hasTime && !$0.hasDate ? $0 : nil }
            if let d = d, let t = t {
                let n = apply(joined(d, t))
                var nd = n
                nd.hasTime = false; nd.hasSeconds = false; nd.tail = ""
                var nt = n
                nt.hasDate = false
                out[p.date] = nd.text
                out[p.time] = nt.text
            } else if let d = d {
                out[p.date] = apply(d).text
            } else if let t = t {
                out[p.time] = apply(t).text
            }
        }
        return out.filter { stamp(rec[$0.key])?.text != $0.value }
    }

    /// ExifTool arguments that write these values.
    static func writeArgs(_ values: [String: String]) -> [String] {
        return values.keys.sorted().map { "-\($0)=\(values[$0] ?? "")" }
    }

    /// nil = every value reads back as written; else what differs.
    static func check(_ want: [String: String], readBack: [String: Any]) -> String? {
        for (tag, v) in want.sorted(by: { $0.key < $1.key }) {
            guard let a = CaptureStamp.parse(v) else { return "\(tag): \(v) is not a date" }
            guard let b = stamp(readBack[tag]) else { return "\(tag) reads \(readBack[tag].map { "\($0)" } ?? "nothing") instead of \(v)" }
            if !a.sameAs(b) { return "\(tag) reads \(b.text) instead of \(v)" }
        }
        return nil
    }

    // alpha.99: the same values in the forms PhotoLab's own writers take (in place: Exif entries, XMP,
    // IPTC; sidecars written by PhotoLab itself).

    static func exifTag(_ tag: String) -> UInt16? {
        switch tag {
        case "ExifIFD:DateTimeOriginal": return 0x9003
        case "ExifIFD:CreateDate": return 0x9004
        default: return nil
        }
    }

    static func xmpProp(_ tag: String) -> XMPEditor.Prop? {
        let nsExif = "http://ns.adobe.com/exif/1.0/", nsXMP = "http://ns.adobe.com/xap/1.0/"
        switch tag {
        case "XMP-exif:DateTimeOriginal": return XMPEditor.Prop(ns: nsExif, prefix: "exif", local: "DateTimeOriginal", kind: .simple)
        case "XMP-exif:DateTimeDigitized": return XMPEditor.Prop(ns: nsExif, prefix: "exif", local: "DateTimeDigitized", kind: .simple)
        case "XMP-xmp:CreateDate": return XMPEditor.Prop(ns: nsXMP, prefix: "xmp", local: "CreateDate", kind: .simple)
        case "XMP-photoshop:DateCreated": return XMPEditor.Prop(ns: XMPEditor.nsPS, prefix: "photoshop", local: "DateCreated", kind: .simple)
        default: return nil
        }
    }

    static func iimDataset(_ tag: String) -> UInt8? {
        switch tag {
        case "IPTC:DateCreated": return 55
        case "IPTC:TimeCreated": return 60
        case "IPTC:DigitalCreationDate": return 62
        case "IPTC:DigitalCreationTime": return 63
        default: return nil
        }
    }

    /// XMP's form: "2026-11-21T10:30:00.12+02:00", "2026-11-21".
    static func iso(_ v: String) -> String? {
        guard let s = CaptureStamp.parse(v), s.hasDate else { return nil }
        var t = String(format: "%04d-%02d-%02d", s.year, s.month, s.day)
        if s.hasTime {
            t += "T" + String(format: "%02d:%02d", s.hour, s.minute) + (s.hasSeconds ? String(format: ":%02d", s.second) : "") + s.tail
        }
        return t
    }

    /// IPTC's form: a date "20261121", a time "103000+0200" (no fraction of a second).
    static func iim(_ v: String) -> String? {
        guard let s = CaptureStamp.parse(v) else { return nil }
        if s.hasDate && !s.hasTime { return String(format: "%04d%02d%02d", s.year, s.month, s.day) }
        guard s.hasTime && !s.hasDate else { return nil }
        var z = CaptureStamp.zoneOnly(s.tail)
        if z == "Z" { z = "+00:00" }
        let zone = z.replacingOccurrences(of: ":", with: "")
        guard zone.isEmpty || (zone.count == 5 && (zone.hasPrefix("+") || zone.hasPrefix("-"))) else { return nil }
        return String(format: "%02d%02d%02d", s.hour, s.minute, s.second) + zone
    }

    /// These values (an empty one = remove the field) for PhotoLab's own writers; nil = one of them they
    /// can't write (then ExifTool writes the file).
    static func ownForm(_ values: [String: String]) -> InPlaceDates? {
        var d = InPlaceDates()
        for (k, v) in values.sorted(by: { $0.key < $1.key }) {
            if let t = exifTag(k) {
                guard v.utf8.count == 19, CaptureStamp.parse(v)?.clockSeconds != nil else { return nil }
                d.exif[t] = v
            } else if let p = xmpProp(k) {
                if v.isEmpty { d.xmp.append((p, [])) } else { guard let i = iso(v) else { return nil }; d.xmp.append((p, [i])) }
            } else if let n = iimDataset(k) {
                if v.isEmpty { d.iptc.append((n, [])) } else { guard let i = iim(v) else { return nil }; d.iptc.append((n, [i])) }
            } else {
                return nil
            }
        }
        return d
    }

    /// Days, hours, minutes and seconds as one offset.
    static func seconds(days: Int, hours: Int, minutes: Int, seconds: Int) -> Int {
        return ((days * 24 + hours) * 60 + minutes) * 60 + seconds
    }

    /// "+1 day 2 h 3 min 4 s", "-3 h", "no change".
    static func describe(_ secs: Int) -> String {
        if secs == 0 { return "no change" }
        var n = abs(secs)
        let d = n / 86400; n %= 86400
        let h = n / 3600; n %= 3600
        let m = n / 60
        let s = n % 60
        var parts: [String] = []
        if d > 0 { parts.append("\(d) day\(d == 1 ? "" : "s")") }
        if h > 0 { parts.append("\(h) h") }
        if m > 0 { parts.append("\(m) min") }
        if s > 0 { parts.append("\(s) s") }
        return (secs < 0 ? "-" : "+") + parts.joined(separator: " ")
    }
}

// MARK: - Delete Metadata

/// The kinds of metadata Delete Metadata can take out of pictures (Photo Mechanic's list).
struct StripChoice: Equatable {
    var exif = true
    var iptc = true
    /// Embedded XMP, and a RAW's XMP sidecar (it goes to the Trash).
    var xmp = true
    /// TIFF Image Description and Artist.
    var tiff = true
    var icc = false
    var isEmpty: Bool { return !(exif || iptc || xmp || tiff || icc) }
}

enum MetaStrip {
    static let tiffTags = ["IFD0:ImageDescription", "IFD0:Artist"]

    /// What is done to one picture: ExifTool arguments, what is read back to check, and why parts are not
    /// done. `skip` = nothing is done to it at all.
    struct Plan: Equatable {
        var args: [String] = []
        var readTags: [String] = []
        /// What the check looks at (the choice as it applies to this file).
        var applied = StripChoice(exif: false, iptc: false, xmp: false, tiff: false, icc: false)
        var exifKeptRaw = false
        var iccKept = false
        var skip: String? = nil
    }

    /// `rawInside` (Settings: metadata written inside RAW files): off - a RAW file itself is left as it is
    /// (only its sidecar goes, with XMP chosen). A DNG is always written inside.
    static func plan(_ file: String, _ c: StripChoice, rawInside: Bool = true) -> Plan {
        var p = Plan()
        let name = Paths.lastComponent(file)
        let ext = Paths.fileExtension(name).lowercased()
        if PhotoFormats.isSidecar(name) {
            p.skip = "an XMP sidecar itself - select its picture instead"
            return p
        }
        let raw = PhotoFormats.isRaw(name)
        let known = raw || ["jpg", "jpeg", "jpe", "tif", "tiff", "png", "heic", "heif", "psd"].contains(ext)
        guard known else {
            p.skip = "\(ext.isEmpty ? "files without an extension" : ext.uppercased() + " files") are not changed"
            return p
        }
        if raw && !rawInside && !Sidecars.isDNG(name) {
            p.skip = "RAW files are not changed (Settings: RAW metadata goes to the sidecar only)"
            return p
        }
        var a = p.applied
        // Exif can't be deleted from RAW files (their picture needs it); a Photoshop file's colour profile
        // is part of its picture (its check would refuse the change), so it is kept.
        if c.exif { if raw { p.exifKeptRaw = true } else { a.exif = true } }
        if c.icc { if raw || ext == "psd" { p.iccKept = true } else { a.icc = true } }
        a.iptc = c.iptc
        a.xmp = c.xmp
        a.tiff = c.tiff
        p.applied = a
        if a.exif { p.args.append("-EXIF:all="); p.readTags.append("-EXIF:all") }
        if a.iptc { p.args.append("-IPTC:all="); p.readTags.append("-IPTC:all") }
        if a.xmp { p.args.append("-XMP:all="); p.readTags.append("-XMP:all") }
        if a.tiff {
            for t in tiffTags { p.args.append("-\(t)="); p.readTags.append("-" + t) }
        }
        if a.icc { p.args.append("-ICC_Profile="); p.readTags.append("-ICC_Profile:all") }
        if p.args.isEmpty {
            p.skip = p.exifKeptRaw ? "Exif metadata cannot be deleted from RAW files" : "nothing chosen applies to it"
        }
        return p
    }

    /// nil = what was to go is gone (read back with -G1); else what is still there.
    static func check(_ p: Plan, file: String, readBack: [String: Any]) -> String? {
        let keys = readBack.keys.filter { $0 != "SourceFile" }.sorted()
        let tiffFile = ["tif", "tiff"].contains(Paths.fileExtension(file).lowercased())
        func left(_ prefixes: [String]) -> String? { return keys.first { k in prefixes.contains { k.hasPrefix($0) } } }
        if p.applied.exif {
            // A TIFF keeps the IFD0 entries that make up its picture.
            var prefixes = ["ExifIFD:", "GPS:", "IFD1:", "InteropIFD:"]
            if !tiffFile { prefixes += ["IFD0:", "SubIFD"] }
            if let k = left(prefixes) { return "Exif is still there (\(k))" }
        }
        if p.applied.iptc, let k = left(["IPTC:"]) { return "IPTC is still there (\(k))" }
        if p.applied.xmp, let k = left(["XMP"]) { return "XMP is still there (\(k))" }
        if p.applied.tiff, let k = keys.first(where: { tiffTags.contains($0) }) { return "\(k) is still there" }
        if p.applied.icc, let k = left(["ICC"]) { return "the ICC profile is still there (\(k))" }
        return nil
    }
}
