// ArchiveQuery.swift
// 1.0.0-alpha.22 Archives: Find Anything's query language (Search.swift parseQuery, unchanged):
//   words, "quoted phrases", type:pdf,jpg  camera:z8  lens:24-70  kw:wedding  rating:4 / rating:>3 / rating:=5
//   date:2026 / 2026-09 / 2026-09-25 / 2026-09..2026-10
// Words of 3+ characters use the trigram index; shorter ones are matched against the names.

import Foundation

struct ArchiveParsedQuery {
    var q = ""
    var terms = [String]()
    var exts = Set<String>()
    var meta = ArchiveMetaFilter()
    var longs: [String] { return terms.filter { $0.count >= 3 } }
    var shorts: [String] { return terms.filter { $0.count < 3 } }
    var isEmpty: Bool { return terms.isEmpty && exts.isEmpty && meta.isEmpty }
}

enum ArchiveQuery {
    private static let fieldAliases: [String: String] = [
        "camera": "camera", "cam": "camera", "body": "camera", "lens": "lens", "kw": "keyword",
        "keyword": "keyword", "keywords": "keyword", "tag": "keyword", "rating": "rating",
        "stars": "rating", "date": "date", "shot": "date", "type": "type", "ext": "type"]

    /// '2026' | '2026-09' | '2026-09-25' | 'a..b' -> (from, to) as local-time timestamps.
    static func parseDateRange(_ v: String) -> (Double?, Double?) {
        func one(_ s0: String, end: Bool) -> Double? {
            let s = s0.trimmingCharacters(in: .whitespaces)
            let parts = s.components(separatedBy: CharacterSet(charactersIn: "-/."))
            guard parts.count >= 1 && parts.count <= 3, parts[0].count == 4, let y = Int(parts[0]) else { return nil }
            var mo = 1, d = 1
            if parts.count >= 2 { guard parts[1].count >= 1 && parts[1].count <= 2, let m = Int(parts[1]) else { return nil }; mo = m }
            if parts.count == 3 { guard parts[2].count >= 1 && parts[2].count <= 2, let dd = Int(parts[2]) else { return nil }; d = dd }
            if mo < 1 || mo > 12 || d < 1 || d > 31 { return nil }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone.current
            var dc = DateComponents()
            dc.year = y; dc.month = mo; dc.day = d
            guard let start = cal.date(from: dc), cal.component(.day, from: start) == d else { return nil }
            if !end { return start.timeIntervalSince1970 }
            var add = DateComponents()
            if parts.count == 3 { add.day = 1 } else if parts.count == 2 { add.month = 1 } else { add.year = 1 }
            return cal.date(byAdding: add, to: start)?.timeIntervalSince1970
        }
        if let r = v.range(of: "..") {
            let a = String(v[..<r.lowerBound]), b = String(v[r.upperBound...])
            return (a.isEmpty ? nil : one(a, end: false), b.isEmpty ? nil : one(b, end: true))
        }
        return (one(v, end: false), one(v, end: true))
    }

    private static let queryRx = try! NSRegularExpression(pattern: "(\\w+):\"([^\"]*)\"|(\\w+):(\\S+)|\"([^\"]*)\"|(\\S+)", options: [])
    private static let ratingRx = try! NSRegularExpression(pattern: "^(>=|=>|>|=)?(\\d)\\+?$", options: [])

    private static func group(_ m: NSTextCheckingResult, _ i: Int, _ s: NSString) -> String? {
        let r = m.range(at: i)
        return r.location == NSNotFound ? nil : s.substring(with: r)
    }

    static func parse(_ q: String) -> ArchiveParsedQuery {
        var out = ArchiveParsedQuery()
        out.q = q
        let ns = NSString(string: q)
        for m in queryRx.matches(in: q, options: [], range: NSRange(location: 0, length: ns.length)) {
            var field: String? = nil, val: String? = nil
            if let g1 = group(m, 1, ns) { field = g1.lowercased(); val = group(m, 2, ns) }
            else if let g3 = group(m, 3, ns) { field = g3.lowercased(); val = group(m, 4, ns) }
            if let f0 = field, let f = fieldAliases[f0], let v = val, !v.isEmpty {
                switch f {
                case "camera": out.meta.cameraLike = v
                case "lens": out.meta.lensLike = v
                case "keyword": out.meta.keywords.append(v)
                case "rating":
                    let vs = NSString(string: v)
                    if let mm = ratingRx.firstMatch(in: v, options: [], range: NSRange(location: 0, length: vs.length)),
                        let ds = group(mm, 2, vs), let n = Int(ds) {
                        let op = group(mm, 1, vs)
                        if op == ">" { out.meta.ratingMin = n + 1 }
                        else if op == "=" { out.meta.ratingEq = n }
                        else { out.meta.ratingMin = n }
                    }
                case "date":
                    let (a, b) = parseDateRange(v)
                    if let a = a { out.meta.dateFrom = a }
                    if let b = b { out.meta.dateTo = b }
                case "type":
                    for e0 in v.lowercased().split(separator: ",") {
                        var e = e0.trimmingCharacters(in: .whitespaces)
                        while e.hasPrefix(".") { e.removeFirst() }
                        if !e.isEmpty { out.exts.insert(["folder", "folders", "dir"].contains(e) ? ARCHIVE_FOLDER_EXT : e) }
                    }
                default: break
                }
                continue
            }
            let t0 = group(m, 5, ns) ?? group(m, 0, ns) ?? ""
            let t = Arch.cleanSpace(Arch.nfc(t0.replacingOccurrences(of: "\"", with: " "))).lowercased()
            if !t.isEmpty { out.terms.append(t) }
        }
        return out
    }
}
