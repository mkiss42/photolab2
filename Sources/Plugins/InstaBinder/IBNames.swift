// IBNames.swift - InstaBinder: shot names, job names, revision suffixes (docs/INSTABINDER.md section 6).
// Foundation only (the self-test runs it in CI).

import Foundation

enum IBNames {
    /// alpha.128 (user): a drop's pictures in alphabetical order - by file name as Finder sorts (numbers by
    /// value, no case), then by folder.
    static func alphabetical(_ paths: [String]) -> [String] {
        return paths.sorted {
            let c = base($0).localizedStandardCompare(base($1))
            return c == .orderedSame ? $0 < $1 : c == .orderedAscending
        }
    }

    /// Pictures InDesign places (a binder's links). RAWs are not binder pictures.
    static let pictureExtensions: Set<String> = ["jpg", "jpeg", "tif", "tiff", "psd", "psb", "png", "gif", "bmp", "pdf"]

    static func isPicture(_ name: String) -> Bool {
        if name.hasPrefix(".") { return false }
        return pictureExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func base(_ path: String) -> String { return (path as NSString).lastPathComponent }
    static func folder(_ path: String) -> String { return (path as NSString).deletingLastPathComponent }

    private static func rx(_ p: String, _ opts: NSRegularExpression.Options = []) -> NSRegularExpression {
        return try! NSRegularExpression(pattern: p, options: opts)
    }

    private static let tailRx = rx("(?:[ _-]copy(?: \\d+)?|-edit(?:-\\d+)?)$", [.caseInsensitive])

    /// The name without its extension and without "copy" / "-Edit" tails.
    static func stem(_ filename: String) -> String {
        var s = (filename as NSString).deletingPathExtension
        if s.isEmpty { s = filename }
        while true {
            let ns = s as NSString
            guard let m = tailRx.firstMatch(in: s, options: [], range: NSRange(location: 0, length: ns.length)), m.range.location > 0 else { break }
            s = ns.substring(to: m.range.location)
        }
        return s
    }

    // Rule 1: DJI date names. Rule 2: a camera shot (a 1-4 character prefix with a letter, an optional _ or -,
    // 4-7 digits; or an iPhone's edited IMG_E1234), as a whole word. Matches are taken left to right without
    // overlapping, and the last one wins (the lab's names end with the shot).
    private static let djiRx = rx("(?<![A-Za-z0-9])DJI_(\\d{8})(\\d{6})_(\\d{3,5})((?:_[A-Za-z])?)(?![A-Za-z0-9])")
    private static let cameraRx = rx("(?<![A-Za-z0-9])(?:IMG_E\\d{4,5}|(?=[A-Za-z0-9]{0,3}[A-Za-z])[A-Za-z0-9]{1,4}[_-]?\\d{4,7})(?![A-Za-z0-9])")

    static func isDate8(_ s: String) -> Bool {
        guard s.count == 8, s.allSatisfy({ $0.isASCII && $0.isNumber }), let v = Int(s) else { return false }
        let y = v / 10000, m = (v / 100) % 100, d = v % 100
        return (1900...2099).contains(y) && (1...12).contains(m) && (1...31).contains(d)
    }

    static func isTime6(_ s: String) -> Bool {
        guard s.count == 6, s.allSatisfy({ $0.isASCII && $0.isNumber }), let v = Int(s) else { return false }
        return v / 10000 < 24 && (v / 100) % 100 < 60 && v % 100 < 60
    }

    /// The shot in a name without extension: (the shot, the range of the name it came from); nil = none found
    /// by rules 1-3.
    static func findShot(_ stem: String) -> (shot: String, range: NSRange)? {
        let ns = stem as NSString
        let all = NSRange(location: 0, length: ns.length)
        if let m = djiRx.matches(in: stem, options: [], range: all).last {
            let shot = ns.substring(with: m.range(at: 2)) + "_" + ns.substring(with: m.range(at: 3))
                + (m.range(at: 4).length > 0 ? ns.substring(with: m.range(at: 4)) : "")
            return (shot, m.range)
        }
        var best: NSRange? = nil
        for m in cameraRx.matches(in: stem, options: [], range: all) {
            let s = ns.substring(with: m.range)
            if isDate8(s) { continue }
            if best == nil || m.range.location > best!.location { best = m.range }
        }
        if let b = best { return (ns.substring(with: b), b) }
        // Rule 3: the last segment with 3 or more digits that is not a date (nor a time right after one).
        var segs: [(String, NSRange)] = []
        var start = 0
        for i in 0...ns.length {
            let end = i == ns.length
            let c = end ? 0 : ns.character(at: i)
            if end || c == 0x5F || c == 0x2D || c == 0x20 {     // _ - space
                if i > start { segs.append((ns.substring(with: NSRange(location: start, length: i - start)), NSRange(location: start, length: i - start))) }
                start = i + 1
            }
        }
        for (i, seg) in segs.enumerated().reversed() {
            let digits = seg.0.filter { $0.isASCII && $0.isNumber }.count
            if digits < 3 || isDate8(seg.0) { continue }
            if i > 0 && isDate8(segs[i - 1].0) && isTime6(seg.0) { continue }
            if i == 0 && segs.count > 1 { continue }       // the first part is the job's, not a shot
            return (seg.0, seg.1)
        }
        return nil
    }

    /// The shot of a file name (rules 1-4).
    static func shot(_ filename: String) -> String {
        let s = stem(filename)
        if let f = findShot(s) { return f.shot }
        return s.count <= 8 ? s : String(s.suffix(8))
    }

    /// The name without its shot (and without the separators before it): the job's part.
    static func jobName(_ filename: String) -> String {
        let s = stem(filename)
        if let f = findShot(s), f.range.location > 0 {
            let before = (s as NSString).substring(to: f.range.location)
            let trimmed = trimSeparators(before)
            if !trimmed.isEmpty { return trimmed }
        }
        return s
    }

    static func trimSeparators(_ s: String) -> String {
        var t = s
        while let l = t.last, l == "_" || l == "-" || l == " " || l == "." { t.removeLast() }
        while let f = t.first, f == "_" || f == "-" || f == " " { t.removeFirst() }
        return t
    }

    /// The part the names of a multi-picture page share, without their shots (the caption of a page with
    /// several pictures: docs/INSTABINDER.md section 4).
    static func commonName(_ filenames: [String]) -> String {
        let jobs = filenames.map { jobName($0) }
        guard let first = jobs.first else { return "" }
        if jobs.allSatisfy({ $0 == first }) { return first }
        var prefix = Array(first)
        for j in jobs.dropFirst() {
            let a = Array(j)
            var n = 0
            while n < prefix.count && n < a.count && prefix[n] == a[n] { n += 1 }
            prefix = Array(prefix.prefix(n))
        }
        let common = trimSeparators(String(prefix))
        return common.isEmpty ? first : common
    }

    /// 0 -> "", 1 -> "_R", 2 -> "_RA", 3 -> "_RB" ... 27 -> "_RZ", 28 -> "_RAA" (BinderDrop's revisions).
    static func revSuffix(_ n: Int) -> String {
        if n <= 0 { return "" }
        if n == 1 { return "_R" }
        var k = n - 2, s = ""
        while true {
            s = String(UnicodeScalar(UInt8(65 + k % 26))) + s
            k = k / 26 - 1
            if k < 0 { break }
        }
        return "_R" + s
    }

    /// A name safe as a file name (no "/" or ":"), never empty.
    static func safeFileName(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasPrefix(".") { t.removeFirst() }
        return t.isEmpty ? "Binder" : String(t.prefix(200))
    }
}
