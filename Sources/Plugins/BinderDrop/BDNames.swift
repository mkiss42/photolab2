// BDNames.swift - BinderDrop plugin: captions and names, as BinderDrop 1.4.3's server.py (same rules, same
// results, so pages made by the plugin and by the BinderDrop app are named alike).

import Foundation

enum BDNames {
    static let seps = "_- ."
    static let captionKeys = ["caption_mode", "caption_before", "caption_keep_after", "caption_after", "caption_keep_ext",
                              "exclude_on", "exclude_terms", "replace_on", "replace_terms"]

    private static func words(_ raw: String) -> [String] {
        return raw.components(separatedBy: CharacterSet(charactersIn: ",\n")).map { BD.strip($0) }.filter { !$0.isEmpty }
    }

    private static func isAlnum(_ c: Character?) -> Bool { return c.map { $0.isLetter || $0.isNumber } ?? false }

    /// Whole-word pattern of a term, as the app makes it.
    private static func termPattern(_ term: String) -> String {
        var pat = NSRegularExpression.escapedPattern(for: term)
        if isAlnum(term.first) { pat = "(?<![A-Za-z0-9])" + pat }
        if isAlnum(term.last) { pat += "(?![A-Za-z0-9])" }
        return pat
    }

    static func applyExclusions(_ text: String, on: Bool, terms: String) -> String {
        guard on else { return text }
        var t = text
        for term in words(terms) { t = BD.sub(termPattern(term), "", t, caseInsensitive: true) }
        return t
    }

    /// [(find, replace with)] from lines like "Anniv = Anniversary" (also "->" and "→"), longest first.
    static func replacementPairs(on: Bool, terms: String) -> [(String, String)] {
        guard on else { return [] }
        var out: [(String, String)] = []
        let rx = try! NSRegularExpression(pattern: "^\\s*(.+?)\\s*(?:=|->|\u{2192})\\s*(.*?)\\s*$", options: [])
        for line in terms.components(separatedBy: "\n") {
            let ns = line as NSString
            if let m = rx.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)), m.range(at: 1).length > 0 {
                out.append((ns.substring(with: m.range(at: 1)), m.range(at: 2).location == NSNotFound ? "" : ns.substring(with: m.range(at: 2))))
            }
        }
        return out.enumerated().sorted { a, b in a.element.0.count != b.element.0.count ? a.element.0.count > b.element.0.count : a.offset < b.offset }.map { $0.element }
    }

    /// Whole words only, any capitals, one pass (a replacement is never replaced again).
    static func applyReplacements(_ text: String, on: Bool, terms: String) -> String {
        let pairs = replacementPairs(on: on, terms: terms)
        if pairs.isEmpty || text.isEmpty { return text }
        let pattern = pairs.map { "(" + termPattern($0.0) + ")" }.joined(separator: "|")
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in rx.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            var which = 0
            for g in 1...pairs.count where m.range(at: g).location != NSNotFound { which = g; break }
            out += which > 0 ? pairs[which - 1].1 : ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    static func replaceAroundShot(_ filename: String, on: Bool, terms: String) -> String {
        if replacementPairs(on: on, terms: terms).isEmpty { return filename }
        let (stem, ext) = BD.splitext(filename)
        guard let span = findShot(stem) else { return applyReplacements(stem, on: on, terms: terms) + ext }
        let ns = stem as NSString
        return applyReplacements(ns.substring(to: span.0), on: on, terms: terms) + ns.substring(with: NSRange(location: span.0, length: span.1 - span.0))
            + applyReplacements(ns.substring(from: span.1), on: on, terms: terms) + ext
    }

    static func tidy(_ text: String) -> String {
        let t = BD.sub("([_\\- ])[_\\- ]+", "$1", text)
        return BD.sub("[_\\- ]+\\.", ".", t)
    }

    /// Shot names: the underscore in front (if any) + a 3- or 4-character camera ID with a letter +
    /// optional underscore + 4 digits; DJI names too. The last one wins.
    static let shotPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: "(?<![A-Za-z0-9])DJI_\\d{8,14}_\\d{3,5}(?:_[A-Za-z])?(?![A-Za-z0-9])", options: []),
        try! NSRegularExpression(pattern: "(?<![A-Za-z0-9])(?=[A-Za-z0-9]{0,3}[A-Za-z])[A-Za-z0-9]{3,4}_?\\d{4}(?![A-Za-z0-9])", options: []),
    ]

    /// (start, end) in UTF-16 units of the shot name in a filename without extension, or nil.
    static func findShot(_ stem: String) -> (Int, Int)? {
        let ns = stem as NSString
        var best: (Int, Int)? = nil
        for rx in shotPatterns {
            for m in rx.matches(in: stem, options: [], range: NSRange(location: 0, length: ns.length)) {
                let s = m.range.location, e = m.range.location + m.range.length
                if best == nil || s > best!.0 || (s == best!.0 && e > best!.1) { best = (s, e) }
            }
        }
        if let b = best, b.0 > 0, ns.substring(with: NSRange(location: b.0 - 1, length: 1)) == "_" { best = (b.0 - 1, b.1) }
        return best
    }

    static func shot(_ stem: String) -> String {
        guard let s = findShot(stem) else { return "" }
        return (stem as NSString).substring(with: NSRange(location: s.0, length: s.1 - s.0))
    }

    /// The caption settings: the saved ones, with `cfg`'s values on top.
    static func captionConfig(_ settings: J, _ cfg: J?) -> J {
        var c: J = [:]
        for k in captionKeys { c[k] = settings[k] ?? BDState.defaultSettings[k] }
        for (k, v) in cfg ?? [:] where captionKeys.contains(k) && !(v is NSNull) { c[k] = v }
        return c
    }

    /// {"caption", "shot", "custom", "found"}
    static func captionInfo(_ filename: String, _ settings: J, _ cfg: J? = nil) -> J {
        let c = captionConfig(settings, cfg)
        let ron = BD.truthy(c["replace_on"]), rterms = BD.str(c["replace_terms"])
        let eon = BD.truthy(c["exclude_on"]), eterms = BD.str(c["exclude_terms"])
        let (stem, ext) = BD.splitext(filename)
        let span = findShot(stem)
        let ns = stem as NSString
        let shot = span.map { ns.substring(with: NSRange(location: $0.0, length: $0.1 - $0.0)) } ?? ""
        if BD.str(c["caption_mode"]) == "custom", let sp = span {
            var kept = BD.truthy(c["caption_keep_after"]) ? ns.substring(from: sp.1) : ""
            kept = applyReplacements(kept, on: ron, terms: rterms)
            kept = BD.rstrip(tidy(applyExclusions(kept, on: eon, terms: eterms)), "_- ")
            let tail = BD.truthy(c["caption_keep_ext"]) ? ext : ""
            let text = BD.str(c["caption_before"]) + shot + kept + BD.str(c["caption_after"]) + tail
            let t = BD.strip(text)
            return ["caption": t.isEmpty ? filename : t, "shot": shot, "custom": true, "found": true]
        }
        var text = replaceAroundShot(filename, on: ron, terms: rterms)
        text = BD.strip(tidy(applyExclusions(text, on: eon, terms: eterms)), seps)
        return ["caption": text.isEmpty ? filename : text, "shot": shot, "custom": false, "found": span != nil]
    }

    static func captionFor(_ filename: String, _ settings: J) -> String { return BD.str(captionInfo(filename, settings)["caption"]) }

    private static func shotLike(_ seg: String) -> Bool { return BD.matches("\\d{3,}", seg) && seg.count <= 16 }

    /// The photo's name without its shot number (binders and combined files).
    static func jobName(_ stemIn: String) -> String {
        let stem = BD.strip(stemIn)
        if let span = findShot(stem), span.0 > 0 {
            let before = BD.rstrip((stem as NSString).substring(to: span.0), "_- ")
            if !before.isEmpty { return before }
        }
        var s = BD.sub("[ _-]+copy(?: \\d+)?$", "", stem, caseInsensitive: true)
        let dji = BD.sub("_DJI_\\d{8,14}_\\d{3,5}(?:_[A-Z])?$", "", s, caseInsensitive: true)
        if dji != s { let r = BD.rstrip(dji, "_- "); return r.isEmpty ? dji : r }
        s = BD.sub("^(.*_[A-Za-z0-9]{0,6}\\d{3,})[ -][A-Za-z]{1,10}$", "$1", s, caseInsensitive: true)
        if !s.contains("_") { return s }
        let parts = s.components(separatedBy: "_")
        let out: String
        if shotLike(parts[parts.count - 1]) {
            out = parts.dropLast().joined(separator: "_")
        } else if parts.count >= 3 && shotLike(parts[parts.count - 2]) && parts[parts.count - 1].count <= 10 {
            out = parts.dropLast(2).joined(separator: "_")
        } else {
            out = parts.dropLast().joined(separator: "_")
        }
        let r = BD.rstrip(out, "_- ")
        return r.isEmpty ? out : r
    }

    /// 0 -> "", 1 -> "_R", 2 -> "_RA", 3 -> "_RB" ... 27 -> "_RZ", 28 -> "_RAA"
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
}
