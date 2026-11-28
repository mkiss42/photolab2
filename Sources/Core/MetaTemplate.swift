// MetaTemplate.swift  (PhotoLab P19, after PhotoLab 1's TemplateSubstitutor + FieldResolver)
// Values with {tokens}, worked out per picture, and how a template field joins the picture's own value.
//
// Tokens (unknown ones are left as they are):
//   {filename} {filenamebase} {extension} {folder} {folder-1} {folder-2}... {path}
//   {pathfrom:/Volumes/Share} (the path below that folder)  {pathto:Job} (the path up to and with "Job")
//   {date} YYYY-MM-DD, {datesort} YYYYMMDD, {time} HH:MM:SS - when the picture was taken
//   {datenow} {timenow}  {seq} (1, 2, 3... in the order of the selection), {seq:4} = 0001
//   {=seq+100} (+ - * / and brackets, whole numbers)  {uuid} {uuidshort} {random} {prefix}
//   {Group:Tag} any ExifTool tag the reader returned, e.g. {IPTC:City} ({EXIF:Make}: any EXIF group)
//   {name[0:5]} a part of any value (characters 0 to 4; negative counts from the end)
//   Fields: {tags} {persons} {category} {location} {city} {suppcat1} {suppcat2} {suppcat3} and every
//   field by its name ({headline} {caption} {creator} {copyright} {event} {jobid}...): the TEMPLATE's
//   value when one is typed there (worked out in turn), else the picture's own. A loop
//   ({caption} in Headline and {headline} in Caption) stops at the picture's own value.
// Tokens may hold tokens: {pathto:{folder}}.

import Foundation

struct MetaTemplate {
    enum Mode: String { case replace, prepend, append }

    /// The template's typed values (what {field} tokens refer to first), ticked or not.
    var typed: [MetaField: String] = [:]
    var now = Date()

    static let aliases: [String: (field: MetaField, slot: Int?)] = {
        var a: [String: (field: MetaField, slot: Int?)] = [:]
        for f in MetaField.all { a[f.rawValue.lowercased()] = (f, nil) }
        a["tags"] = (.keywords, nil)
        a["persons"] = (.personsShown, nil)
        a["description"] = (.caption, nil)
        a["suppcat1"] = (.suppCategories, 0)
        a["suppcat2"] = (.suppCategories, 1)
        a["suppcat3"] = (.suppCategories, 2)
        return a
    }()

    static func hasToken(_ s: String) -> Bool { return s.contains("{") && s.contains("}") }

    /// `text` with its tokens worked out for one picture.
    func render(_ text: String, rec: [String: Any], path: String, seq: Int, visiting: Set<MetaField> = []) -> String {
        guard MetaTemplate.hasToken(text) else { return text }
        let chars = Array(text)
        var out = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "{" {
                // The matching close (tokens may hold tokens).
                var depth = 0, j = i
                while j < chars.count {
                    if chars[j] == "{" { depth += 1 } else if chars[j] == "}" { depth -= 1; if depth == 0 { break } }
                    j += 1
                }
                if j >= chars.count { out += String(chars[i...]); break }
                let inner = render(String(chars[(i + 1)..<j]), rec: rec, path: path, seq: seq, visiting: visiting)
                out += token(inner, rec: rec, path: path, seq: seq, visiting: visiting) ?? "{" + inner + "}"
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
        // A slice: name[a:b]
        if t.hasSuffix("]"), let open = t.lastIndex(of: "[") {
            let spec = String(t[t.index(after: open)..<t.index(before: t.endIndex)])
            let name = String(t[..<open])
            guard let v = token(name, rec: rec, path: path, seq: seq, visiting: visiting) else { return nil }
            return MetaTemplate.slice(v, spec)
        }
        if t.hasPrefix("=") {
            return MetaTemplate.evaluate(String(t.dropFirst()), seq: seq).map { String($0) }
        }
        let low = t.lowercased()
        let name = Paths.lastComponent(path)
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        switch low {
        case "filename": return name
        case "filenamebase": return base
        case "extension": return ext
        case "folder": return Paths.lastComponent(Paths.parent(path))
        case "path": return path
        case "seq": return String(seq)
        case "date", "datesort", "time":
            guard let d = MetaTemplate.taken(rec) else { return "" }
            if low == "time" { return d.time }
            return low == "date" ? d.date : d.date.replacingOccurrences(of: "-", with: "")
        case "datenow", "timenow":
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = low == "datenow" ? "yyyy-MM-dd" : "HH:mm:ss"
            return f.string(from: now)
        case "uuid": return UUID().uuidString
        case "uuidshort": return String(UUID().uuidString.prefix(8))
        case "random": return String(format: "%04d", Int.random(in: 0..<10000))
        case "prefix":
            let s = base.hasPrefix("_") ? String(base.dropFirst()) : base
            return String(s.prefix(3))
        default: break
        }
        if low.hasPrefix("seq:"), let w = Int(low.dropFirst(4)), w > 0, w < 12 {
            let s = String(seq)
            return s.count >= w ? s : String(repeating: "0", count: w - s.count) + s
        }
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
        if t.contains(":") { return MetaTemplate.tag(t, in: rec) }
        return nil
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
