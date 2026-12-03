// InfoTemplate.swift  (PhotoLab alpha.95: File Info beside the preview, as Photo Mechanic's Info panel)
// A File Info preset is a name and a text with {variables} (MetaTemplate's: Photo Mechanic's names and
// short forms). The text is worked out per picture; a line whose variables all came out empty is left
// out, and empty lines never pile up. Which reads a text needs (the picture's description fields, its
// camera details) is worked out here, so a preset with neither reads nothing. Pure Foundation
// (T-SAFE-97); nothing here reads or changes a file.

import Foundation

struct InfoPreset: Equatable {
    var name: String
    var text: String
}

enum InfoTemplate {
    /// The user's preset (2026-12-02), the default.
    static let defaultName = "Photo Mechanic"
    static let defaultText = """
{actuations}
{uniqueid}
{folder}
Date: {date} | {time}
Camera: {modl} | {snum}
Frame #: {fnum}
Lens (mm): {lens}
{iso} | f{f} | {shut}s
Exp. Comp.: {comp} | Flash Comp.: {fcmp}
Program: {prgm}
Focus Mode: {fmod}
White Bal.: {baln}
Color: {icc}

{persons}

{caption}

{keywords}
"""

    static let builtIn: [InfoPreset] = [
        InfoPreset(name: defaultName, text: defaultText),
        InfoPreset(name: "Exposure", text: "{filename}\n{date} | {time}\n{modl}\n{lenstype}\n{lens} mm | ISO {iso} | f{f} | {shut}s | {comp}"),
        InfoPreset(name: "Caption and people", text: "{filename}\n\n{headline}\n\n{caption}\n\n{persons}\n\n{keywords}\n\n{city} {state} {country}"),
        InfoPreset(name: "File name only", text: "{filename}\n{folder}"),
    ]

    /// Variables worked out from the path alone (or the clock): no read.
    private static let noRead: Set<String> = [
        "filename", "filenamebase", "extension", "folder", "folderpath", "parentfolderpath", "path", "frame", "frame4",
        "prefix", "sequence", "index", "total", "nl", "tab", "uuid", "uuidshort", "random", "rand3", "rand4", "rand10",
        "rand100", "rand1000", "datenow", "today", "timenow", "now", "todaysort", "nowsort", "todayyear4", "todayyear2",
        "todaymonth0", "todayday0", "yesterday", "tomorrow", "pathfrom", "pathto", "seq",
    ]
    /// Variables from the description fields (XMP / IPTC), read with PhotoLab's own reader where it can.
    private static let fieldVars: Set<String> = ["rating", "colorclass", "colorclassval", "iptcdate", "iptcyear4", "iptcmonth0", "iptcday0"]

    /// What `text` needs read: the description fields, the camera details (ExifTool).
    static func needs(_ text: String) -> (fields: Bool, camera: Bool) {
        var fields = false, camera = false
        for inner in innermostTokens(text) {
            var t = inner.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("=") { continue }
            if t.hasSuffix("]"), let open = t.lastIndex(of: "[") { t = String(t[..<open]) }
            var name = (t.split(separator: ":", maxSplits: 1).first.map(String.init) ?? t).lowercased()
            if MetaTemplate.aliases[name] != nil { fields = true; continue }
            if let s = MetaTemplate.short[name] { name = s }
            if noRead.contains(name) || name.hasPrefix("folder-") { continue }
            if fieldVars.contains(name) { fields = true; continue }
            camera = true
        }
        return (fields, camera)
    }

    /// The texts between the innermost braces ("{a{b}}" gives "b").
    static func innermostTokens(_ text: String) -> [String] {
        var out: [String] = []
        var cur: String? = nil
        for ch in text {
            if ch == "{" { cur = "" } else if ch == "}" { if let c = cur { out.append(c) }; cur = nil } else if cur != nil { cur!.append(ch) }
        }
        return out
    }

    /// `text` worked out for one picture: lines whose variables all came out empty are left out, runs of
    /// empty lines become one, none at the start or the end.
    static func render(_ text: String, rec: [String: Any], path: String, colorNames: [String] = [], now: Date = Date()) -> String {
        var t = MetaTemplate()
        t.colorNames = colorNames
        t.now = now
        var lines: [String] = []
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let r = t.render(line, rec: rec, path: path, seq: 1)
            if MetaTemplate.hasToken(line) && r.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            lines.append(r)
        }
        var out: [String] = []
        for l in lines {
            let blank = l.trimmingCharacters(in: .whitespaces).isEmpty
            if blank && (out.last.map { $0.trimmingCharacters(in: .whitespaces).isEmpty } ?? true) { continue }
            out.append(blank ? "" : l)
        }
        while let last = out.last, last.isEmpty { out.removeLast() }
        return out.joined(separator: "\n")
    }

    // MARK: Stored presets (an array of {name, text} in the app's settings)

    static func decode(_ raw: Any?) -> [InfoPreset] {
        guard let arr = raw as? [[String: Any]] else { return builtIn }
        var out: [InfoPreset] = []
        for d in arr {
            guard let n = d["name"] as? String, let t = d["text"] as? String else { continue }
            let name = n.trimmingCharacters(in: .whitespaces)
            if name.isEmpty || out.contains(where: { $0.name == name }) { continue }
            out.append(InfoPreset(name: name, text: t))
        }
        return out.isEmpty ? builtIn : out
    }

    static func encode(_ presets: [InfoPreset]) -> [[String: String]] {
        return presets.map { ["name": $0.name, "text": $0.text] }
    }

    /// A name not yet used: "Copy of X", "Copy of X 2", ...
    static func uniqueName(_ base: String, in presets: [InfoPreset]) -> String {
        if !presets.contains(where: { $0.name == base }) { return base }
        var i = 2
        while presets.contains(where: { $0.name == "\(base) \(i)" }) { i += 1 }
        return "\(base) \(i)"
    }
}
