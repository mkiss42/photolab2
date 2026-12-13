// MetaTemplate.swift  (PhotoLab P19, after PhotoLab 1's TemplateSubstitutor + FieldResolver)
// Values with {tokens}, worked out per picture, and how a template field joins the picture's own value.
//
// Variables, as Photo Mechanic names them (its 4-letter short forms work too), plus PhotoLab 1's:
//   File:     {filename} {filenamebase} {extension} {folder} {folder-1} {folderpath} {path} {frame} {prefix}
//             {pathfrom:/Volumes/Share} {pathto:Job}
//   Counters: {seqn} (= {sequence}, {seq}; its digits come from the start number: 0001 = 4), {seq:4},
//             {index} {total} {=seqn+100} {rand4} {uuid}
//   Capture:  {date} {datesort} {datesortdash} {time} {timesort} {year4} {year2} {month0} {monthname} {day0}
//             {dow} {hour24} {minute} {second} {ampm};  today: {today} {now} {todaysort} {yesterday} {tomorrow}
//   Camera:   {make} {model} {lenstype} {lens} (focal length) {aperture} {shutter} {iso} {serialnum}
//             {actuations} {width} {height} {owner} {rating} {colorclass} {latitude} {longitude}
//             alpha.95 (the preview's File Info, as Photo Mechanic): {uniqueid} {comp} {fcmp} (flash
//             compensation) {prgm} (exposure program) {fmod} (focus mode) {baln} (white balance) {icc}
//             (colour profile) {shut} (= {shutter})
//   Fields:   {caption} {headline} {title} {keywords} {persons} {event} {category} {suppcat1..3} {byline}
//             {credit} {source} {copyright} {city} {state} {country} {countrycode} {location}
//             {citytaken} {locationtaken}... {cityshown}... {jobid} {instructions} ... - the TEMPLATE's
//             value when one is typed there (worked out in turn), else the picture's own; a loop stops at
//             the picture's own value.
//   Any tag:  {IPTC:City} {EXIF:Make} ...
//   Changes:  {filenamebase:0,3} (from character 0, 3 characters) {filenamebase:-4} (the last 4)
//             {filename:0,-4} (all but the last 4) {caption:0:lc} / UC / PC  {caption:0:tr: /_}
//             and PhotoLab 1's {filename[0:5]}.  {nl} new line, {tab}.
// Unknown variables are left as they are. Variables may hold variables: {pathto:{folder}}.

import Foundation

struct MetaTemplate {
    enum Mode: String { case replace, prepend, append }

    /// The template's typed values (what {field} tokens refer to first), ticked or not.
    var typed: [MetaField: String] = [:]
    var now = Date()
    /// {seqn}: the first picture's number and how many digits ("0001" = 4); {total}: pictures in the run.
    var seqStart = 1
    var seqWidth = 0
    var total = 0
    /// Names of the colour classes 1-8 ({colorclass}); empty: the number.
    var colorNames: [String] = []

    /// Field variables: Photo Mechanic's names and 4-letter short forms, PhotoLab 1's, and every field
    /// by its own name. slot: one of the three Supplemental Categories.
    static let aliases: [String: (field: MetaField, slot: Int?)] = {
        var a: [String: (field: MetaField, slot: Int?)] = [:]
        for f in MetaField.all { a[f.rawValue.lowercased()] = (f, nil) }
        func add(_ f: MetaField, _ names: String...) { for n in names { a[n] = (f, nil) } }
        add(.keywords, "tags", "keywords", "keyw")
        add(.personsShown, "persons", "prsn")
        add(.caption, "caption", "capt", "description")
        add(.captionWriter, "captionwriter", "cwrt")
        add(.category, "category", "cat")
        add(.city, "city")
        add(.state, "state", "stat", "province", "prov")
        add(.country, "country", "cnty")
        add(.countryCode, "countrycode", "ccod")
        add(.location, "location", "loc", "sublocation")
        add(.lcSublocation, "locationtaken", "lctk")
        add(.lcCity, "citytaken", "cttk")
        add(.lcState, "statetaken", "sttk")
        add(.lcCountry, "countrytaken", "cntk")
        add(.lcCountryCode, "countrycodetaken", "cctk")
        add(.lsSublocation, "locationshown", "lcsh")
        add(.lsCity, "cityshown", "ctsh")
        add(.lsState, "stateshown", "stsh")
        add(.lsCountry, "countryshown", "cnsh")
        add(.lsCountryCode, "countrycodeshown", "ccsh")
        add(.creator, "byline", "name", "photog", "phtg", "creator")
        add(.credit, "credit", "cred")
        add(.copyright, "copyright", "copy")
        add(.copyrightURL, "copyrighturl", "curl")
        add(.event, "event", "evnt")
        add(.headline, "headline", "head")
        add(.instructions, "instructions", "inst")
        add(.source, "source", "srce")
        add(.title, "title", "titl", "object", "objt", "slug")
        add(.jobID, "jobid", "transref", "tref")
        add(.usageTerms, "usage", "usag")
        add(.featuredOrg, "featuredorg", "featuredorgname", "featuredorganization", "org", "forg")
        add(.contactAddress, "contactaddress", "ciad")
        add(.contactCity, "contactcity", "cicy")
        add(.contactState, "contactstate", "cist")
        add(.contactZip, "contactzip", "cizp")
        add(.contactCountry, "contactcountry", "cicn")
        add(.contactEmail, "contactemail", "ciem")
        add(.contactPhone, "contactphone", "ciph")
        for i in 1...3 { a["suppcat\(i)"] = (.suppCategories, i - 1); a["sup\(i)"] = (.suppCategories, i - 1) }
        return a
    }()

    /// Short forms of the other variables (Photo Mechanic's).
    static let short: [String: String] = [
        "file": "filename", "fbas": "filenamebase", "fldr": "folder", "fpth": "folderpath", "pfpt": "parentfolderpath",
        "prfx": "prefix", "fnum": "frame", "fnm4": "frame4", "size": "filesize",
        "modl": "model", "f": "aperture", "ss": "shutter", "serial": "serialnum", "snum": "serialnum", "act": "actuations",
        "lt": "lenstype", "w": "width", "x": "width", "h": "height", "y": "height", "maxd": "maxdim",
        "stars": "rating", "rate": "rating", "numstars": "rating", "color": "colorclass", "colr": "colorclass",
        "colorval": "colorclassval", "clrv": "colorclassval", "ownr": "owner", "soft": "software",
        "glat": "latitude", "glon": "longitude", "galt": "altitude",
        "shot": "date", "dats": "datesort", "dtsd": "datesortdash", "tims": "timesort", "tmsd": "timesortdash",
        "yr4": "year4", "yr2": "year2", "mn": "month", "mn0": "month0", "mnn": "monthname", "mnn3": "monthname3",
        "hr0": "hour0", "h24": "hour24", "min": "minute", "sec": "second",
        "tday": "today", "tdys": "todaysort", "tyr4": "todayyear4", "tyr2": "todayyear2", "tmn0": "todaymonth0",
        "tdy0": "todayday0", "nows": "nowsort", "ystd": "yesterday", "tmrw": "tomorrow",
        "idat": "iptcdate", "iyr4": "iptcyear4", "imn0": "iptcmonth0", "idy0": "iptcday0",
        "seqn": "sequence", "auto": "sequence", "seq": "sequence", "iseq": "sequence", "ingestseq": "sequence",
        "indx": "index", "totl": "total",
        // alpha.95: the File Info panel's variables (Photo Mechanic's short forms)
        "shut": "shutter", "fcmp": "flashcomp", "prgm": "program", "fmod": "focusmode", "baln": "whitebalance",
        "uniq": "uniqueid", "colorprofile": "icc", "expcomp": "comp",
    ]

    /// Every variable offered in the Variables menus (title, token).
    static let menu: [(group: String, items: [(String, String)])] = [
        ("File", [("File name", "{filename}"), ("File name without extension", "{filenamebase}"), ("Extension", "{extension}"),
                  ("Folder", "{folder}"), ("Folder above", "{folder-1}"), ("Folder path", "{folderpath}"),
                  ("Frame number (digits at the end of the name)", "{frame}"), ("First 3 letters of the name", "{prefix}")]),
        ("Sequence and counters", [("Sequence number", "{seqn}"), ("Sequence, 4 digits", "{seq:4}"), ("Picture number in this run", "{index}"),
                                   ("Pictures in this run", "{total}"), ("Sequence + 100", "{=seqn+100}"), ("Random 4 digits", "{rand4}")]),
        ("Capture date and time", [("Date (YYYY-MM-DD)", "{datesortdash}"), ("Date for sorting (YYYYMMDD)", "{datesort}"), ("Year", "{year4}"),
                                   ("Month (01-12)", "{month0}"), ("Month name", "{monthname}"), ("Day (01-31)", "{day0}"),
                                   ("Day of the week", "{dow}"), ("Time (HH:MM:SS)", "{time}"), ("Time for sorting (HHMMSS)", "{timesort}")]),
        ("Today", [("Today (YYYY-MM-DD)", "{today}"), ("Today for sorting", "{todaysort}"), ("Now (HH:MM:SS)", "{now}"),
                   ("Yesterday", "{yesterday}"), ("Tomorrow", "{tomorrow}")]),
        ("Camera", [("Make", "{make}"), ("Model", "{model}"), ("Lens", "{lenstype}"), ("Focal length", "{lens}"),
                    ("Aperture", "{aperture}"), ("Shutter speed", "{shutter}"), ("ISO", "{iso}"), ("Serial number", "{serialnum}"),
                    ("Shutter count", "{actuations}"), ("Width", "{width}"), ("Height", "{height}"), ("Owner", "{owner}"),
                    ("Rating", "{rating}"), ("Colour class", "{colorclass}"), ("Latitude", "{latitude}"), ("Longitude", "{longitude}"),
                    ("Unique ID", "{uniqueid}"), ("Exposure compensation", "{comp}"), ("Flash compensation", "{fcmp}"),
                    ("Exposure program", "{prgm}"), ("Focus mode", "{fmod}"), ("White balance", "{baln}"), ("Colour profile", "{icc}")]),
        ("Description", [("Caption", "{caption}"), ("Headline", "{headline}"), ("Title (Object Name)", "{title}"),
                         ("Keywords", "{keywords}"), ("Persons Shown", "{persons}"), ("Event", "{event}"), ("Category", "{category}"),
                         ("Supplemental Category 1", "{suppcat1}"), ("Supplemental Category 2", "{suppcat2}"),
                         ("Supplemental Category 3", "{suppcat3}"), ("Job ID", "{jobid}"), ("Special Instructions", "{instructions}"),
                         ("Featured Organization", "{featuredorg}")]),
        ("Photographer", [("Creator / Photographer", "{byline}"), ("Credit", "{credit}"), ("Source", "{source}"), ("Copyright", "{copyright}")]),
        ("Location", [("Sublocation", "{location}"), ("City", "{city}"), ("State / Province", "{state}"), ("Country", "{country}"),
                      ("Country code", "{countrycode}"), ("Sublocation taken", "{locationtaken}"), ("City taken", "{citytaken}"),
                      ("State taken", "{statetaken}"), ("Country taken", "{countrytaken}"), ("Sublocation shown", "{locationshown}"),
                      ("City shown", "{cityshown}"), ("Country shown", "{countryshown}")]),
        ("Change a value", [("Characters 1-3 of the name", "{filenamebase:0,3}"), ("Last 4 characters", "{filenamebase:-4}"),
                            ("Lowercase", "{caption:0:lc}"), ("UPPERCASE", "{city:0:UC}"), ("Proper Case", "{persons:0:PC}"),
                            ("Spaces to _", "{caption:0:tr: /_}"), ("Any ExifTool tag", "{IPTC:City}"), ("New line", "{nl}")]),
    ]

    static func hasToken(_ s: String) -> Bool { return s.contains("{") && s.contains("}") }

    /// ExifTool tags the camera, capture-date and {Group:Tag} variables need (read once per run, only
    /// when a value has a variable).
    static func extraTags(_ texts: [String]) -> [String] {
        guard texts.contains(where: { hasToken($0) }) else { return [] }
        var tags = ["-Make", "-Model", "-LensModel", "-LensID", "-Lens", "-FocalLength", "-FNumber", "-ExposureTime", "-ISO",
                    "-SerialNumber", "-InternalSerialNumber", "-ShutterCount", "-ImageWidth", "-ImageHeight",
                    "-DateTimeOriginal", "-CreateDate", "-OwnerName", "-Artist", "-Software", "-ExposureCompensation",
                    "-GPSLatitude", "-GPSLongitude", "-GPSAltitude", "-FileSize",
                    // alpha.95: the File Info panel's (Photo Mechanic's) camera variables
                    "-ImageUniqueID", "-FlashExposureComp", "-ExposureProgram", "-FocusMode", "-WhiteBalance",
                    "-ProfileDescription", "-ColorSpace"]
        for t in texts {
            var rest = Substring(t)
            while let o = rest.firstIndex(of: "{") {
                let after = rest[rest.index(after: o)...]
                guard let c = after.firstIndex(where: { $0 == "}" || $0 == "{" }) else { break }
                let inner = String(after[..<c])
                let p = inner.split(separator: ":", maxSplits: 1).map(String.init)
                if p.count == 2, let first = p[1].first, first.isLetter, !["pathfrom", "pathto", "seq"].contains(p[0].lowercased()),
                    p[0].count > 1, !p[1].contains("/"), p[1].range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil,
                    !["lc", "uc", "pc", "tr"].contains(p[1].lowercased()) {
                    let tag = "-" + inner
                    if !tags.contains(tag) { tags.append(tag) }
                }
                rest = after[c...]
            }
        }
        return tags
    }

    /// `text` with its variables worked out for one picture. `seq`: this picture's {seqn}.
    /// alpha.165: `wrap` changes each variable's value as it goes in (Find and Replace: a value in a regular
    /// expression is taken literally) - not the text around it, and not variables inside variables.
    func render(_ text: String, rec: [String: Any], path: String, seq: Int, visiting: Set<MetaField> = [],
                wrap: ((String) -> String)? = nil) -> String {
        guard MetaTemplate.hasToken(text) else { return text }
        let chars = Array(text)
        var out = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "{" {
                // The matching close (variables may hold variables: {pathto:{folder}}).
                var depth = 0, j = i
                while j < chars.count {
                    if chars[j] == "{" { depth += 1 } else if chars[j] == "}" { depth -= 1; if depth == 0 { break } }
                    j += 1
                }
                if j >= chars.count { out += String(chars[i...]); break }
                let inner = render(String(chars[(i + 1)..<j]), rec: rec, path: path, seq: seq, visiting: visiting)
                if let v = token(inner, rec: rec, path: path, seq: seq, visiting: visiting) {
                    out += wrap.map { $0(v) } ?? v
                } else {
                    out += "{" + inner + "}"
                }
                i = j + 1
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return out
    }

    private func token(_ raw: String, rec: [String: Any], path: String, seq: Int, visiting: Set<MetaField>) -> String? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        // PhotoLab 1's slice: name[a:b]
        if t.hasSuffix("]"), let open = t.lastIndex(of: "[") {
            let spec = String(t[t.index(after: open)..<t.index(before: t.endIndex)])
            guard let v = token(String(t[..<open]), rec: rec, path: path, seq: seq, visiting: visiting) else { return nil }
            return MetaTemplate.slice(v, spec)
        }
        if t.hasPrefix("=") {
            let e = String(t.dropFirst()).replacingOccurrences(of: "seqn", with: "seq")
            return MetaTemplate.evaluate(e, seq: seq).map { String($0) }
        }
        // Photo Mechanic's changes: {name:index[,count][:lc|UC|PC][:tr:find/repl]}
        let parts = t.components(separatedBy: ":")
        if parts.count == 2, ["seq", "seqn", "sequence"].contains(parts[0].lowercased()), let w = Int(parts[1]), w > 0, w < 12 {
            let s = String(seq)
            return s.count >= w ? s : String(repeating: "0", count: w - s.count) + s
        }
        if parts.count >= 2, parts[1].range(of: "^-?[0-9]+(,-?[0-9]+)?$", options: .regularExpression) != nil {
            guard let v = base(parts[0], rec: rec, path: path, seq: seq, visiting: visiting) else { return nil }
            return MetaTemplate.modify(v, Array(parts.dropFirst()))
        }
        if parts.count >= 2, ["lc", "uc", "pc", "tr"].contains(parts[1].lowercased()) {
            guard let v = base(parts[0], rec: rec, path: path, seq: seq, visiting: visiting) else { return nil }
            return MetaTemplate.modify(v, ["0"] + Array(parts.dropFirst()))
        }
        return base(t, rec: rec, path: path, seq: seq, visiting: visiting)
    }

    private func base(_ t: String, rec: [String: Any], path: String, seq: Int, visiting: Set<MetaField>) -> String? {
        var low = t.lowercased()
        if let a = MetaTemplate.aliases[low] {
            var v: String
            if let typedValue = typed[a.field], !typedValue.trimmingCharacters(in: .whitespaces).isEmpty, !visiting.contains(a.field) {
                v = render(typedValue, rec: rec, path: path, seq: seq, visiting: visiting.union([a.field]))
            } else {
                v = MetaPlan.current(a.field, in: rec)
            }
            if let slot = a.slot {
                let l = MetaPlan.listValues(v)
                v = slot < l.count ? l[slot] : ""
            }
            return v
        }
        if let s = MetaTemplate.short[low] { low = s }
        let name = Paths.lastComponent(path)
        let ext = (name as NSString).pathExtension
        let fbase = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        func pad(_ n: Int, _ w: Int) -> String { let s = String(n); return s.count >= w ? s : String(repeating: "0", count: w - s.count) + s }
        let taken = MetaTemplate.takenParts(rec)
        let today = MetaTemplate.parts(now)
        func datePart(_ d: DateParts?, _ which: String) -> String? {
            guard let d = d else { return MetaTemplate.dateNames.contains(which) ? "" : nil }
            switch which {
            case "date", "datesortdash": return "\(pad(d.y, 4))-\(pad(d.m, 2))-\(pad(d.d, 2))"
            case "datesort": return "\(pad(d.y, 4))\(pad(d.m, 2))\(pad(d.d, 2))"
            case "time": return "\(pad(d.h, 2)):\(pad(d.mi, 2)):\(pad(d.s, 2))"
            case "timesort": return "\(pad(d.h, 2))\(pad(d.mi, 2))\(pad(d.s, 2))"
            case "timesortdash": return "\(pad(d.h, 2))-\(pad(d.mi, 2))-\(pad(d.s, 2))"
            case "year4": return pad(d.y, 4)
            case "year2": return pad(d.y % 100, 2)
            case "month": return String(d.m)
            case "month0": return pad(d.m, 2)
            case "monthname": return MetaTemplate.months[max(0, min(11, d.m - 1))]
            case "monthname3": return String(MetaTemplate.months[max(0, min(11, d.m - 1))].prefix(3))
            case "day": return String(d.d)
            case "day0": return pad(d.d, 2)
            case "dow": return MetaTemplate.weekday(d)
            case "dow3": return String(MetaTemplate.weekday(d).prefix(3))
            case "hour24": return pad(d.h, 2)
            case "hour": return String(d.h % 12 == 0 ? 12 : d.h % 12)
            case "hour0": return pad(d.h % 12 == 0 ? 12 : d.h % 12, 2)
            case "minute": return pad(d.mi, 2)
            case "second": return pad(d.s, 2)
            case "ampm": return d.h < 12 ? "AM" : "PM"
            default: return nil
            }
        }
        if let v = datePart(taken, low) { return v }
        switch low {
        case "filename": return name
        case "filenamebase": return fbase
        case "extension": return ext
        case "folder": return Paths.lastComponent(Paths.parent(path))
        case "folderpath": return Paths.parent(path)
        case "parentfolderpath": return Paths.parent(Paths.parent(path))
        case "path": return path
        case "frame", "frame4":
            let digits = String(fbase.reversed().prefix(while: { $0.isNumber }).reversed())
            return low == "frame4" ? String(digits.suffix(4)) : digits
        case "prefix":
            let s = fbase.hasPrefix("_") ? String(fbase.dropFirst()) : fbase
            return String(s.prefix(3))
        case "sequence": return pad(seq, seqWidth)
        case "index": return String(seq - seqStart + 1)
        case "total": return String(total)
        case "datenow", "today": return datePart(today, "date")
        case "timenow", "now": return datePart(today, "time")
        case "todaysort": return datePart(today, "datesort")
        case "nowsort": return datePart(today, "timesort")
        case "todayyear4": return datePart(today, "year4")
        case "todayyear2": return datePart(today, "year2")
        case "todaymonth0": return datePart(today, "month0")
        case "todayday0": return datePart(today, "day0")
        case "yesterday": return datePart(MetaTemplate.parts(now.addingTimeInterval(-86400)), "date")
        case "tomorrow": return datePart(MetaTemplate.parts(now.addingTimeInterval(86400)), "date")
        case "iptcdate", "iptcyear4", "iptcmonth0", "iptcday0":
            let d = MetaPlan.current(.dateCreated, in: rec).replacingOccurrences(of: "-", with: ":")
            let p = d.split(separator: ":").map(String.init)
            guard p.count >= 3 else { return "" }
            switch low {
            case "iptcdate": return p[0] + p[1] + String(p[2].prefix(2))
            case "iptcyear4": return p[0]
            case "iptcmonth0": return p[1]
            default: return String(p[2].prefix(2))
            }
        case "uuid": return UUID().uuidString
        case "uuidshort": return String(UUID().uuidString.prefix(8))
        case "random", "rand4": return String(format: "%04d", Int.random(in: 0..<10000))
        case "rand3": return String(format: "%03d", Int.random(in: 0..<1000))
        case "rand10": return String(Int.random(in: 1...10))
        case "rand100": return String(Int.random(in: 1...100))
        case "rand1000": return String(Int.random(in: 1...1000))
        case "nl": return "\n"
        case "tab": return "\t"
        case "make": return MetaTemplate.anyTag(rec, ["Make"])
        case "model": return MetaTemplate.anyTag(rec, ["Model"])
        case "lenstype": return MetaTemplate.anyTag(rec, ["LensModel", "LensID", "Lens"])
        case "lens", "focallength": return MetaTemplate.number(MetaTemplate.anyTag(rec, ["FocalLength"]))
        case "aperture": return MetaTemplate.number(MetaTemplate.anyTag(rec, ["FNumber"]))
        case "shutter": return MetaTemplate.anyTag(rec, ["ExposureTime"])
        case "iso": return MetaTemplate.anyTag(rec, ["ISO"])
        case "serialnum": return MetaTemplate.anyTag(rec, ["SerialNumber", "InternalSerialNumber"])
        case "actuations": return MetaTemplate.anyTag(rec, ["ShutterCount"])
        case "width": return MetaTemplate.anyTag(rec, ["ImageWidth"])
        case "height": return MetaTemplate.anyTag(rec, ["ImageHeight"])
        case "maxdim":
            let w = Int(MetaTemplate.anyTag(rec, ["ImageWidth"])) ?? 0, h = Int(MetaTemplate.anyTag(rec, ["ImageHeight"])) ?? 0
            return max(w, h) > 0 ? String(max(w, h)) : ""
        case "owner": return MetaTemplate.anyTag(rec, ["OwnerName"])
        case "artist": return MetaTemplate.anyTag(rec, ["Artist"])
        case "software": return MetaTemplate.anyTag(rec, ["Software"])
        case "comp": return MetaTemplate.anyTag(rec, ["ExposureCompensation"])
        // alpha.95: a tag several groups carry is taken from the group Photo Mechanic shows (the maker
        // notes for focus and white balance), never whichever came first.
        case "uniqueid": return MetaTemplate.pick(rec, "ImageUniqueID", prefer: ["exififd"])
        case "flashcomp": return MetaTemplate.pick(rec, "FlashExposureComp", prefer: MetaTemplate.makerGroups)
        case "program": return MetaTemplate.pick(rec, "ExposureProgram", prefer: ["exififd"])
        case "focusmode": return MetaTemplate.pick(rec, "FocusMode", prefer: MetaTemplate.makerGroups)
        case "whitebalance": return MetaTemplate.pick(rec, "WhiteBalance", prefer: MetaTemplate.makerGroups + ["exififd"])
        case "icc":
            let p = MetaTemplate.pick(rec, "ProfileDescription", prefer: ["icc_profile"])
            return p.isEmpty ? MetaTemplate.pick(rec, "ColorSpace", prefer: MetaTemplate.makerGroups + ["exififd"]) : p
        case "latitude": return MetaTemplate.anyTag(rec, ["GPSLatitude"])
        case "longitude": return MetaTemplate.anyTag(rec, ["GPSLongitude"])
        case "altitude": return MetaTemplate.anyTag(rec, ["GPSAltitude"])
        case "filesize": return MetaTemplate.anyTag(rec, ["FileSize"])
        case "rating": return String(MetaPlan.currentRating(in: rec))
        case "colorclass", "colorclassval":
            let c = Int(MetaTemplate.anyTag(rec, ["ColorClass"]).prefix(1)) ?? 0
            if low == "colorclassval" { return String(c) }
            return c >= 1 && c <= colorNames.count ? colorNames[c - 1] : (c == 0 ? "" : String(c))
        default: break
        }
        if low.hasPrefix("seq:"), let w = Int(low.dropFirst(4)), w > 0, w < 12 { return pad(seq, w) }
        if low.hasPrefix("folder-"), let n = Int(low.dropFirst(7)), n >= 0 {
            var p = Paths.parent(path)
            for _ in 0..<n { p = Paths.parent(p) }
            return Paths.lastComponent(p)
        }
        if low.hasPrefix("pathfrom:") {
            let root = String(t.dropFirst(9))
            let r = root.hasSuffix("/") ? root : root + "/"
            return path.hasPrefix(r) ? String(path.dropFirst(r.count)) : path
        }
        if low.hasPrefix("pathto:") {
            let part = String(t.dropFirst(7))
            guard !part.isEmpty else { return "" }
            if let rg = path.range(of: "/" + part + "/") { return String(path[..<rg.upperBound].dropLast()) }
            return path.hasSuffix("/" + part) ? path : ""
        }
        if t.contains(":") { return MetaTemplate.tag(t, in: rec) ?? "" }
        return nil
    }

    // MARK: Photo Mechanic's changes

    /// mods[0] = "index[,count]", then optional lc / UC / PC, then optional tr, find/repl.
    static func modify(_ v: String, _ mods: [String]) -> String {
        var c = Array(v)
        let ic = mods[0].split(separator: ",").map { Int($0) ?? 0 }
        let index = ic.first ?? 0
        var start = index >= 0 ? min(index, c.count) : max(0, c.count + index)
        var end = c.count
        if ic.count > 1 {
            let n = ic[1]
            end = n >= 0 ? min(c.count, start + n) : max(start, c.count + n)
        }
        if start > end { start = end }
        c = Array(c[start..<end])
        var s = String(c)
        var i = 1
        while i < mods.count {
            let m = mods[i]
            switch m {
            case "lc": s = s.lowercased()
            case "UC", "uc": s = s.uppercased()
            case "PC", "pc": s = s.lowercased().capitalized
            case "tr", "TR":
                let spec = mods[(i + 1)...].joined(separator: ":")
                s = translate(s, spec)
                i = mods.count
                continue
            default: break
            }
            i += 1
        }
        return s
    }

    /// tr:find/repl - "\/" is a slash, "\\" a backslash.
    static func translate(_ s: String, _ spec: String) -> String {
        var find = "", repl = "", inRepl = false, esc = false
        for ch in spec {
            if esc { if inRepl { repl.append(ch) } else { find.append(ch) }; esc = false; continue }
            if ch == "\\" { esc = true; continue }
            if ch == "/" && !inRepl { inRepl = true; continue }
            if inRepl { repl.append(ch) } else { find.append(ch) }
        }
        guard !find.isEmpty else { return s }
        return s.replacingOccurrences(of: find, with: repl)
    }

    struct DateParts { var y, m, d, h, mi, s: Int }
    static let dateNames: Set<String> = ["date", "datesortdash", "datesort", "time", "timesort", "timesortdash", "year4", "year2",
                                         "month", "month0", "monthname", "monthname3", "day", "day0", "dow", "dow3",
                                         "hour24", "hour", "hour0", "minute", "second", "ampm"]
    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    static func takenParts(_ rec: [String: Any]) -> DateParts? {
        guard let t = taken(rec) else { return nil }
        let d = t.date.split(separator: "-").compactMap { Int($0) }
        let h = t.time.split(separator: ":").compactMap { Int($0) }
        guard d.count == 3 else { return nil }
        return DateParts(y: d[0], m: d[1], d: d[2], h: h.count > 0 ? h[0] : 0, mi: h.count > 1 ? h[1] : 0, s: h.count > 2 ? h[2] : 0)
    }

    static func parts(_ date: Date) -> DateParts {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return DateParts(y: c.year ?? 0, m: c.month ?? 0, d: c.day ?? 0, h: c.hour ?? 0, mi: c.minute ?? 0, s: c.second ?? 0)
    }

    static func weekday(_ d: DateParts) -> String {
        var c = DateComponents()
        c.year = d.y; c.month = d.m; c.day = d.d; c.hour = 12
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? cal.timeZone
        guard let date = cal.date(from: c) else { return "" }
        let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        return names[(cal.component(.weekday, from: date) + 6) % 7]
    }

    /// alpha.95: camera makers' groups in ExifTool's -G1 names (the maker notes).
    static let makerGroups = ["nikon", "canon", "sony", "fujifilm", "olympus", "panasonic", "pentax", "leica", "samsung", "ricoh", "sigma", "apple"]

    /// alpha.95: a tag's value by its name, from the first `prefer` group (by prefix) that has it, else
    /// from the group first in alphabetical order - the same answer every time.
    static func pick(_ rec: [String: Any], _ name: String, prefer: [String]) -> String {
        let l = name.lowercased()
        var found: [(group: String, value: String)] = []
        for (k, v) in rec {
            let parts = k.split(separator: ":", maxSplits: 1).map(String.init)
            let tag = (parts.count == 2 ? parts[1] : parts[0]).lowercased()
            guard tag == l else { continue }
            let s = text(v).trimmingCharacters(in: .whitespaces)
            if s.isEmpty { continue }
            found.append((parts.count == 2 ? parts[0].lowercased() : "", s))
        }
        for p in prefer { if let f = found.first(where: { $0.group.hasPrefix(p) }) { return f.value } }
        return found.sorted { $0.group < $1.group }.first?.value ?? ""
    }

    /// A tag's value by its name in any group (the first name found).
    static func anyTag(_ rec: [String: Any], _ names: [String]) -> String {
        for n in names {
            let l = n.lowercased()
            for (k, v) in rec where (k.split(separator: ":").last.map { $0.lowercased() } ?? k.lowercased()) == l {
                let s = text(v).trimmingCharacters(in: .whitespaces)
                if !s.isEmpty { return s }
            }
        }
        return ""
    }

    /// "50.0 mm" -> "50", "2.8" -> "2.8".
    static func number(_ s: String) -> String {
        let n = s.replacingOccurrences(of: " mm", with: "").trimmingCharacters(in: .whitespaces)
        guard let d = Double(n) else { return n }
        return d == d.rounded() ? String(Int(d)) : String(d)
    }

    // MARK: Pieces

    /// The date and time the picture was taken (YYYY-MM-DD, HH:MM:SS).
    static func taken(_ rec: [String: Any]) -> (date: String, time: String)? {
        let order = ["datetimeoriginal", "createdate", "datecreated", "datetimecreated"]
        for want in order {
            for (k, v) in rec where (k.split(separator: ":").last.map { $0.lowercased() } ?? "") == want {
                let s = text(v).trimmingCharacters(in: .whitespaces)
                let u = Array(s)
                guard u.count >= 10, u[4] == ":" || u[4] == "-", u[7] == ":" || u[7] == "-" else { continue }
                let date = String(u[0..<4]) + "-" + String(u[5..<7]) + "-" + String(u[8..<10])
                let time = u.count >= 19 ? String(u[11..<19]) : ""
                return (date, time)
            }
        }
        return nil
    }

    /// Any ExifTool tag by "Group:Tag" - exact key first, then the tag name in a group whose name
    /// holds the asked one (EXIF: any IFD / ExifIFD group).
    static func tag(_ t: String, in rec: [String: Any]) -> String? {
        let low = t.lowercased()
        if let v = rec.first(where: { $0.key.lowercased() == low }) { return text(v.value) }
        let parts = low.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let (g, name) = (parts[0], parts[1])
        let exifGroups = ["ifd0", "exififd", "ifd1", "gps", "interopifd", "exif"]
        for (k, v) in rec {
            let kp = k.lowercased().split(separator: ":", maxSplits: 1).map(String.init)
            guard kp.count == 2, kp[1] == name else { continue }
            if kp[0].contains(g) || (g == "exif" && exifGroups.contains(kp[0])) { return text(v) }
        }
        return nil
    }

    static func text(_ v: Any) -> String {
        if let a = v as? [Any] { return a.map { text($0) }.joined(separator: ", ") }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return "\(v)"
    }

    /// Characters a..<b of `v` ("0:5", ":3", "-4:"); a bad spec leaves the value whole.
    static func slice(_ v: String, _ spec: String) -> String {
        let c = Array(v)
        let p = spec.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard p.count == 2 else {
            if p.count == 1, let i = Int(p[0]) { let k = i < 0 ? c.count + i : i; return k >= 0 && k < c.count ? String(c[k]) : "" }
            return v
        }
        func idx(_ s: String, _ d: Int) -> Int? {
            if s.isEmpty { return d }
            guard let i = Int(s) else { return nil }
            return max(0, min(c.count, i < 0 ? c.count + i : i))
        }
        guard let a = idx(p[0], 0), let b = idx(p[1], c.count) else { return v }
        return a < b ? String(c[a..<b]) : ""
    }

    /// Whole-number arithmetic with seq: + - * / and brackets. nil: not an expression.
    static func evaluate(_ s: String, seq: Int) -> Int? {
        let src = Array(s.replacingOccurrences(of: "seq", with: String(seq)).filter { !$0.isWhitespace })
        var i = 0
        func number() -> Int? {
            if i < src.count && src[i] == "(" {
                i += 1
                let v = sum()
                guard i < src.count && src[i] == ")" else { return nil }
                i += 1
                return v
            }
            var neg = false
            if i < src.count && src[i] == "-" { neg = true; i += 1 }
            var d = ""
            while i < src.count, src[i].isNumber { d.append(src[i]); i += 1 }
            guard let n = Int(d) else { return nil }
            return neg ? -n : n
        }
        func product() -> Int? {
            guard var v = number() else { return nil }
            while i < src.count && (src[i] == "*" || src[i] == "/") {
                let op = src[i]; i += 1
                guard let r = number() else { return nil }
                if op == "*" { v *= r } else { guard r != 0 else { return nil }; v /= r }
            }
            return v
        }
        func sum() -> Int? {
            guard var v = product() else { return nil }
            while i < src.count && (src[i] == "+" || src[i] == "-") {
                let op = src[i]; i += 1
                guard let r = product() else { return nil }
                v = op == "+" ? v + r : v - r
            }
            return v
        }
        guard let v = sum(), i == src.count else { return nil }
        return v
    }

    // MARK: Joining

    /// The value to write for one field of one picture, or nil (nothing to change).
    /// Replace: the template's value (empty = cleared). Append / prepend: added after / before the
    /// picture's own text with a space (an empty template value changes nothing); for list fields,
    /// append adds the values not there yet.
    func value(_ f: MetaField, template: String, mode: Mode, rec: [String: Any], path: String, seq: Int) -> String? {
        let new = render(template, rec: rec, path: path, seq: seq, visiting: [f])
        let cur = MetaPlan.current(f, in: rec)
        let out: String
        if f.isList {
            if mode == .replace {
                out = new
            } else {
                if MetaPlan.listValues(new).isEmpty { return nil }
                out = mode == .append ? MetaPlan.smartMerge(cur, new, list: true, set: false)
                    : MetaPlan.smartMerge(new, cur, list: true, set: false)
            }
        } else {
            switch mode {
            case .replace: out = new
            case .append, .prepend:
                let n = new.trimmingCharacters(in: .whitespaces)
                if n.isEmpty { return nil }
                let c = cur.trimmingCharacters(in: .whitespaces)
                out = c.isEmpty ? n : (mode == .append ? c + " " + n : n + " " + c)
            }
        }
        return out == cur ? nil : out
    }

    /// Field references that loop (for a note): e.g. [[headline, caption]].
    func loops() -> [[MetaField]] {
        var found: [[MetaField]] = []
        func refs(_ f: MetaField) -> [MetaField] {
            guard let v = typed[f] else { return [] }
            var out: [MetaField] = []
            for (k, a) in MetaTemplate.aliases where v.lowercased().contains("{" + k + "}") || v.lowercased().contains("{" + k + "[") {
                if !out.contains(a.field) { out.append(a.field) }
            }
            return out
        }
        func walk(_ f: MetaField, _ stack: [MetaField]) {
            if let i = stack.firstIndex(of: f) {
                let cyc = Array(stack[i...])
                if !found.contains(where: { Set($0) == Set(cyc) }) { found.append(cyc) }
                return
            }
            for r in refs(f) { walk(r, stack + [f]) }
        }
        for f in MetaField.all where typed[f] != nil { walk(f, []) }
        return found
    }
}
