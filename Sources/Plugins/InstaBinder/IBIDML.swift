// IBIDML.swift - InstaBinder alpha.166 (user): the Live Binder's combined IDML, made without InDesign.
// InDesign saves a one-page IDML beside every page PDF it makes for a Live Binder (in the destination's hidden
// "z_InstaBinder IDML" folder); this joins them, in the binder's order, into one IDML:
//  - the first page's package is the base (its resources, master pages, preferences, layers, section);
//  - each later page brings its spread and its stories with new ids (every Self id defined in them, and every
//    reference to one, renamed: "u" + hex above the base's highest), its layer, master page and section
//    references pointed at the base's (by name; a master page the base doesn't have is brought along too),
//    and the colours, styles and fonts it made that the base doesn't have;
//  - the designmap lists every spread and story, the section and the preferences count every page, and the
//    document's "instabinder" label holds the binder (InstaBinder reopens it from the .indd made from it).
// Text only (attribute values are rewritten, element text is never touched); self-tested (T-IB-39).

import Foundation

enum IBIDML {
    private static func text(_ d: Data?) -> String? { return d.map { String(decoding: $0, as: UTF8.self) } }

    private static func matches(_ pattern: String, _ s: String, group: Int = 1) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length)).compactMap { m in
            m.numberOfRanges > group && m.range(at: group).location != NSNotFound ? ns.substring(with: m.range(at: group)) : nil
        }
    }

    /// The value of `attr` in the first `<tag ...>` that has it.
    private static func attr(_ tagText: String, _ attr: String) -> String? {
        return matches("\\s" + attr + "=\"([^\"]*)\"", tagText).first
    }

    /// Every attribute value's space-separated tokens mapped through `map` (ids renamed / pointed elsewhere).
    static func remap(_ s: String, _ map: [String: String]) -> String {
        if map.isEmpty { return s }
        guard let re = try? NSRegularExpression(pattern: "=\"([^\"]*)\"", options: []) else { return s }
        let ns = s as NSString
        var out = "", last = 0
        for m in re.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length)) {
            let r = m.range(at: 1)
            let v = ns.substring(with: r)
            let tokens = v.components(separatedBy: " ")
            guard tokens.contains(where: { map[$0] != nil }) else { continue }
            out += ns.substring(with: NSRange(location: last, length: r.location - last))
            out += tokens.map { map[$0] ?? $0 }.joined(separator: " ")
            last = r.location + r.length
        }
        out += ns.substring(from: last)
        return out
    }

    /// The opening tags `<Tag ...>` of every element named `tag`.
    private static func tags(_ tag: String, _ s: String) -> [String] {
        return matches("(<" + tag + "\\s[^>]*>)", s)
    }

    /// Top-level-ish elements of a resource file with their Self: `<Tag Self="..." ...>...</Tag>` or self-closing.
    private static func elements(_ tagNames: [String], _ s: String) -> [(tag: String, selfID: String, xml: String)] {
        var out: [(String, String, String)] = []
        for t in tagNames {
            // self-closing, or with a body (no nesting of the same tag in these files)
            let pattern = "<" + t + "\\s[^>]*?Self=\"([^\"]+)\"[^>]*?(?:/>|>[\\s\\S]*?</" + t + ">)"
            guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            let ns = s as NSString
            for m in re.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length)) {
                out.append((t, ns.substring(with: m.range(at: 1)), ns.substring(with: m.range)))
            }
        }
        return out
    }

    private static func xmlAttr(_ v: String) -> String {
        return v.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "\n", with: "&#xA;").replacingOccurrences(of: "\r", with: "&#xD;")
            .replacingOccurrences(of: "\t", with: "&#x9;")
    }

    private static func insert(_ s: String, before marker: String, _ add: String) -> String {
        guard !add.isEmpty, let r = s.range(of: marker, options: .backwards) else { return s }
        return s.replacingCharacters(in: r.lowerBound..<r.lowerBound, with: add)
    }

    /// The combined IDML of `pages` (each a one-page IDML's entries, IBZip.read), in that order. nil + why when it
    /// can't be made (nothing is written then).
    static func merge(_ pages: [[String: Data]], label: String) -> (data: Data?, problem: String?) {
        guard let base = pages.first, var dm = text(base["designmap.xml"]) else { return (nil, "the first page's IDML has no designmap") }
        var files = base
        // ids in use: every u<hex> in the base
        var top = 0
        for (_, d) in base {
            for h in matches("\"u([0-9a-f]+)\"", text(d) ?? "") { top = max(top, Int(h, radix: 16) ?? 0) }
        }
        var next = top + 0x1000
        func newID() -> String { next += 1; return "u" + String(next, radix: 16) }

        let baseLayers = Dictionary(tags("Layer", dm).compactMap { t -> (String, String)? in
            guard let id = attr(t, "Self"), let n = attr(t, "Name") else { return nil }; return (n, id) }, uniquingKeysWith: { a, _ in a })
        let baseFirstLayer = tags("Layer", dm).first.flatMap { attr($0, "Self") } ?? ""
        let baseSection = tags("Section", dm).first.flatMap { attr($0, "Self") } ?? ""
        var baseMasters: [String: String] = [:]          // name -> id
        for (n, d) in base where n.hasPrefix("MasterSpreads/") {
            if let t = tags("MasterSpread", text(d) ?? "").first, let id = attr(t, "Self"), let nm = attr(t, "Name") { baseMasters[nm] = id }
        }
        var graphic = text(base["Resources/Graphic.xml"]) ?? "", styles = text(base["Resources/Styles.xml"]) ?? "", fonts = text(base["Resources/Fonts.xml"]) ?? ""
        var graphicIDs = Set(matches("Self=\"([^\"]+)\"", graphic)), styleIDs = Set(matches("Self=\"([^\"]+)\"", styles))
        var fontNames = Set(tags("FontFamily", fonts).compactMap { attr($0, "Name") })
        var addSpreads = "", addStories = "", addMasters = ""
        var newStoryIDs: [String] = []
        var pageCount = base.filter { $0.key.hasPrefix("Spreads/") }.reduce(0) { $0 + tags("Page", text($1.value) ?? "").count }

        for (k, pk) in pages.enumerated() where k > 0 {
            guard let pdm = text(pk["designmap.xml"]) else { return (nil, "page \(k + 1)'s IDML has no designmap") }
            let spreadSrcs = matches("<idPkg:Spread src=\"([^\"]+)\"", pdm)
            if spreadSrcs.isEmpty { return (nil, "page \(k + 1)'s IDML has no page") }
            var spreadTexts: [String] = []
            for src in spreadSrcs {
                guard let t = text(pk[src]) else { return (nil, "page \(k + 1)'s IDML is missing " + src) }
                spreadTexts.append(t)
            }
            // references pointed at the base: layers and master pages by name, sections to the base's section
            var map: [String: String] = [:]
            for t in tags("Layer", pdm) {
                if let id = attr(t, "Self") { map[id] = attr(t, "Name").flatMap { baseLayers[$0] } ?? baseFirstLayer }
            }
            for t in tags("Section", pdm) { if let id = attr(t, "Self"), !baseSection.isEmpty { map[id] = baseSection } }
            var theirMasters: [String: (name: String, src: String, text: String)] = [:]
            for src in matches("<idPkg:MasterSpread src=\"([^\"]+)\"", pdm) {
                guard let t = text(pk[src]), let tag = tags("MasterSpread", t).first, let id = attr(tag, "Self") else { continue }
                theirMasters[id] = (attr(tag, "Name") ?? "", src, t)
            }
            var copiedMasters: [String] = []
            for used in Set(spreadTexts.flatMap { matches("AppliedMaster=\"([^\"]+)\"", $0) }) where used != "n" {
                guard let m = theirMasters[used] else { continue }
                if let bid = baseMasters[m.name] { map[used] = bid } else { copiedMasters.append(m.text) }
            }
            // its stories: the ones its text frames use
            let storyIDs = Array(Set((spreadTexts + copiedMasters).flatMap { matches("ParentStory=\"([^\"]+)\"", $0) })).filter { $0 != "n" }.sorted()
            var storyTexts: [(String, String)] = []
            for sid in storyIDs {
                let src = "Stories/Story_" + sid + ".xml"
                guard let t = text(pk[src]) else { return (nil, "page \(k + 1)'s IDML is missing a story") }
                storyTexts.append((sid, t))
            }
            // every id these files define gets a new one
            for t in spreadTexts + storyTexts.map({ $0.1 }) + copiedMasters {
                for id in matches("Self=\"([^\"]+)\"", t) where map[id] == nil { map[id] = newID() }
            }
            for t in spreadTexts {
                let sid = attr(tags("Spread", t).first ?? "", "Self").flatMap { map[$0] } ?? newID()
                let name = "Spreads/Spread_" + sid + ".xml"
                files[name] = Data(remap(t, map).utf8)
                addSpreads += "\t<idPkg:Spread src=\"" + name + "\" />\n"
                pageCount += tags("Page", t).count
            }
            for (sid, t) in storyTexts {
                let nid = map[sid] ?? newID()
                let name = "Stories/Story_" + nid + ".xml"
                files[name] = Data(remap(t, map).utf8)
                addStories += "\t<idPkg:Story src=\"" + name + "\" />\n"
                newStoryIDs.append(nid)
            }
            for t in copiedMasters {
                let r = remap(t, map)
                guard let tag = tags("MasterSpread", r).first, let id = attr(tag, "Self") else { continue }
                let name = "MasterSpreads/MasterSpread_" + id + ".xml"
                files[name] = Data(r.utf8)
                addMasters += "\t<idPkg:MasterSpread src=\"" + name + "\" />\n"
                if let nm = attr(tag, "Name") { baseMasters[nm] = id }
            }
            // what it made that the base doesn't have: colours, styles, fonts
            if let g = text(pk["Resources/Graphic.xml"]) {
                for e in elements(["Color", "Tint", "Gradient", "MixedInk", "Swatch"], g) where !graphicIDs.contains(e.selfID) {
                    graphic = insert(graphic, before: "</idPkg:Graphic>", "\t" + e.xml + "\n")
                    graphicIDs.insert(e.selfID)
                }
            }
            if let st = text(pk["Resources/Styles.xml"]) {
                for (tag, root) in [("ParagraphStyle", "RootParagraphStyleGroup"), ("CharacterStyle", "RootCharacterStyleGroup"),
                                    ("ObjectStyle", "RootObjectStyleGroup")] {
                    for e in elements([tag], st) where !styleIDs.contains(e.selfID) {
                        styles = insert(styles, before: "</" + root + ">", "\t\t" + e.xml + "\n")
                        styleIDs.insert(e.selfID)
                    }
                }
            }
            if let f = text(pk["Resources/Fonts.xml"]) {
                for e in elements(["FontFamily"], f) {
                    guard let tag = tags("FontFamily", e.xml).first, let nm = attr(tag, "Name"), !fontNames.contains(nm) else { continue }
                    var fm: [String: String] = [:]
                    for id in matches("Self=\"([^\"]+)\"", e.xml) { fm[id] = newID() }
                    fonts = insert(fonts, before: "</idPkg:Fonts>", "\t" + remap(e.xml, fm) + "\n")
                    fontNames.insert(nm)
                }
            }
        }
        files["Resources/Graphic.xml"] = Data(graphic.utf8)
        files["Resources/Styles.xml"] = Data(styles.utf8)
        files["Resources/Fonts.xml"] = Data(fonts.utf8)
        // the designmap: every spread, story and master page; the section and the story list
        if let last = matches("(<idPkg:Spread src=\"[^\"]+\"\\s*/>)", dm).last, let r = dm.range(of: last, options: .backwards) {
            dm.replaceSubrange(r.upperBound..<r.upperBound, with: "\n" + addSpreads.trimmingCharacters(in: .newlines))
        }
        if !addStories.isEmpty {
            if let last = matches("(<idPkg:Story src=\"[^\"]+\"\\s*/>)", dm).last, let r = dm.range(of: last, options: .backwards) {
                dm.replaceSubrange(r.upperBound..<r.upperBound, with: "\n" + addStories.trimmingCharacters(in: .newlines))
            } else {
                dm = insert(dm, before: "<idPkg:BackingStory", addStories.trimmingCharacters(in: .whitespaces))
            }
        }
        if !addMasters.isEmpty, let last = matches("(<idPkg:MasterSpread src=\"[^\"]+\"\\s*/>)", dm).last, let r = dm.range(of: last, options: .backwards) {
            dm.replaceSubrange(r.upperBound..<r.upperBound, with: "\n" + addMasters.trimmingCharacters(in: .newlines))
        }
        if !newStoryIDs.isEmpty, let old = matches("StoryList=\"([^\"]*)\"", dm).first {
            let list = (old.isEmpty ? [] : [old]) + newStoryIDs
            dm = dm.replacingOccurrences(of: "StoryList=\"" + old + "\"", with: "StoryList=\"" + list.joined(separator: " ") + "\"")
        }
        if let sec = tags("Section", dm).first {
            var s2 = sec
            for a in ["Length", "AlternateLayoutLength"] {
                if let v = attr(s2, a) { s2 = s2.replacingOccurrences(of: " " + a + "=\"" + v + "\"", with: " " + a + "=\"\(pageCount)\"") }
            }
            dm = dm.replacingOccurrences(of: sec, with: s2)
        }
        // InstaBinder's binder, as the document's label
        let kv = "<KeyValuePair Key=\"instabinder\" Value=\"" + xmlAttr(label) + "\" />"
        if let old = matches("(<KeyValuePair Key=\"instabinder\" Value=\"[^\"]*\"\\s*/>)", dm).first {
            dm = dm.replacingOccurrences(of: old, with: kv)
        } else if !label.isEmpty, let r = dm.range(of: "</Label>") {
            dm.replaceSubrange(r.lowerBound..<r.lowerBound, with: "\t" + kv + "\n\t\t")
        }
        files["designmap.xml"] = Data(dm.utf8)
        if let p = text(files["Resources/Preferences.xml"]), let v = matches("PagesPerDocument=\"([0-9]+)\"", p).first {
            files["Resources/Preferences.xml"] = Data(p.replacingOccurrences(of: "PagesPerDocument=\"" + v + "\"", with: "PagesPerDocument=\"\(pageCount)\"").utf8)
        }
        // the package: mimetype first (stored), the rest in a steady order
        var entries: [(name: String, data: Data)] = []
        if let m = files["mimetype"] { entries.append(("mimetype", m)) } else { entries.append(("mimetype", Data("application/vnd.adobe.indesign-idml-package".utf8))) }
        for n in files.keys.sorted() where n != "mimetype" { entries.append((n, files[n]!)) }
        return (IBZip.write(entries), nil)
    }
}

/// The pages' one-page IDMLs as read last (kept while the file is unchanged), so the combined IDML reads only new
/// or changed pages. Used on one background queue.
final class IBIDMLPages {
    private var cache: [String: (stamp: [Double], files: [String: Data])] = [:]
    /// Identical entries (most pages share their resources) kept once.
    private var pool: [String: Data] = [:]

    /// A page IDML's entries (nil: missing or unreadable).
    func entries(_ path: String) -> [String: Data]? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let stamp = [((a[.size] as? NSNumber)?.doubleValue ?? 0), ((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)]
        if let c = cache[path], c.stamp == stamp { return c.files }
        guard let d = FileManager.default.contents(atPath: path), var files = IBZip.read(d) else { return nil }
        for (k, v) in files {
            let key = "\(v.count)-\(IBZip.crc32(v))"
            if let same = pool[key], same == v { files[k] = same } else { pool[key] = v }
        }
        cache[path] = (stamp, files)
        return files
    }

    /// Forget what isn't in `keep` (pages gone, replaced revisions).
    func keepOnly(_ keep: Set<String>) {
        for k in cache.keys where !keep.contains(k) { cache.removeValue(forKey: k) }
        var used: [String: Data] = [:]
        for (_, c) in cache { for (_, v) in c.files { let key = "\(v.count)-\(IBZip.crc32(v))"; if used[key] == nil, pool[key] == v { used[key] = v } } }
        pool = used
    }
}

/// The Live Binder's combined files are made on one queue, one at a time; the pages' IDMLs as read are kept there.
enum IBLiveCombine {
    static let queue = DispatchQueue(label: "instabinder.live.combined", qos: .utility)
    static let pages = IBIDMLPages()
}
