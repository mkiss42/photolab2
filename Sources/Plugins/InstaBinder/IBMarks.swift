// IBMarks.swift - InstaBinder alpha.117 (the user's second notes): swatches, placeholders, markers,
// highlights, numbered custom captions and the export preflight. Foundation + CoreGraphics only (self-tested).
//  - A placeholder stands in for a picture still to be shot: coloured, with its text as large as fits. It is a
//    "picture" whose path is "ibph:" + its description, so it goes everywhere a picture goes (pages, 2- to
//    4-ups, custom layout slots, crops are not offered) and exports as a coloured frame with its text. A real
//    picture dropped on it takes its place.
//  - A marker is a page that marks a spot in the sequence ("sequenced to here"): drawn see-through with a thick
//    dashed edge; never combined with pictures, never exported, not counted in page numbers.
//  - A highlight marks a picture ("reject, replace", "fix gloomy sky"): a thick edge of its colour, a 25 %
//    overlay and its text, in the grid and in the export. A picture dropped on it replaces it (the replaced one
//    goes to Outs) and the highlight goes with it.

import Foundation
import CoreGraphics

struct IBSwatch: Equatable {
    let name: String
    let r: Int, g: Int, b: Int
    let lightText: Bool            // white text on it reads better than black

    static let all: [IBSwatch] = [
        IBSwatch(name: "white", r: 255, g: 255, b: 255, lightText: false),
        IBSwatch(name: "red", r: 220, g: 40, b: 40, lightText: true),
        IBSwatch(name: "green", r: 30, g: 160, b: 70, lightText: true),
        IBSwatch(name: "blue", r: 40, g: 90, b: 215, lightText: true),
        IBSwatch(name: "cyan", r: 0, g: 185, b: 225, lightText: false),
        IBSwatch(name: "magenta", r: 215, g: 40, b: 165, lightText: true),
        IBSwatch(name: "yellow", r: 250, g: 215, b: 40, lightText: false),
        IBSwatch(name: "grey", r: 140, g: 140, b: 140, lightText: true),
        IBSwatch(name: "black", r: 20, g: 20, b: 20, lightText: true),
    ]

    static func named(_ n: String) -> IBSwatch { return all.first { $0.name == n } ?? all[0] }

    var rgb: [Int] { return [r, g, b] }
    var textRGB: [Int] { return lightText ? [255, 255, 255] : [0, 0, 0] }
}

/// A picture still to be shot.
struct IBPlaceholder: Equatable {
    static let prefix = "ibph:"
    var id = ibNewID()
    var text: String
    var color: String
    var vertical: Bool

    var aspect: CGFloat { return vertical ? 2.0 / 3.0 : 1.5 }

    /// The "path" the placeholder has in pages.
    var path: String {
        let j: [String: Any] = ["id": id, "t": text, "c": color, "v": vertical]
        let d = (try? JSONSerialization.data(withJSONObject: j, options: [.sortedKeys])) ?? Data()
        let b = d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return IBPlaceholder.prefix + b
    }

    static func isPlaceholder(_ path: String) -> Bool { return path.hasPrefix(prefix) }

    private static var cache: [String: IBPlaceholder] = [:]
    private static let lock = NSLock()

    static func from(_ path: String) -> IBPlaceholder? {
        guard path.hasPrefix(prefix) else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let c = cache[path] { return c }
        var b = String(path.dropFirst(prefix.count)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let d = Data(base64Encoded: b), let j = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any] else { return nil }
        let p = IBPlaceholder(id: j["id"] as? String ?? "", text: j["t"] as? String ?? "", color: j["c"] as? String ?? "white", vertical: ibBool(j["v"], false))
        cache[path] = p
        return p
    }

    /// A picture's name for captions, search and file names: a placeholder's text.
    static func displayName(_ path: String) -> String {
        if let p = from(path) { return p.text.isEmpty ? "Placeholder" : p.text }
        return IBNames.base(path)
    }
}

/// A marker page: a spot in the sequence.
struct IBMarker: Equatable {
    var text: String
    var color: String
    var json: [String: Any] { return ["text": text, "color": color] }
    init(text: String, color: String) { self.text = text; self.color = color }
    init?(json j: [String: Any]?) {
        guard let j = j else { return nil }
        text = j["text"] as? String ?? ""
        color = j["color"] as? String ?? "yellow"
    }
}

/// A highlighted picture.
struct IBHighlight: Equatable {
    var text: String
    var color: String
    var json: [String: Any] { return ["text": text, "color": color] }
    init(text: String, color: String) { self.text = text; self.color = color }
    init?(json j: [String: Any]?) {
        guard let j = j else { return nil }
        text = j["text"] as? String ?? ""
        color = j["color"] as? String ?? "red"
    }
}

/// One numbered custom caption of a custom layout page ("custom caption 1", "custom caption 2"...).
struct IBCustomText: Equatable {
    var text = ""
    var align = IBAlign.center
    var style = IBStyle.regular
    var json: [String: Any] { return ["text": text, "align": align.rawValue, "style": style.rawValue] }
    init() {}
    init(json j: [String: Any]) {
        text = j["text"] as? String ?? ""
        align = (j["align"] as? String).flatMap(IBAlign.init(rawValue:)) ?? .center
        style = (j["style"] as? String).flatMap(IBStyle.init(rawValue:)) ?? .regular
    }
}

/// What the preflight found before an export.
struct IBPreflight {
    var highlights = 0
    var placeholders = 0
    var typos: [String] = []
    var ignored: [String] = []
    var missing = 0

    /// Highlights and placeholders on the pages to export (markers are not exported).
    static func basics(_ pages: [IBPage], highlights: [String: IBHighlight]) -> IBPreflight {
        var f = IBPreflight()
        for p in pages where !p.isMarker {
            for img in p.images {
                if IBPlaceholder.isPlaceholder(img) { f.placeholders += 1 }
                if highlights[img] != nil { f.highlights += 1 }
            }
        }
        return f
    }

    /// Words found by the spelling checker: in captions it has not passed (typos) or has (ignored), each once.
    mutating func addWords(_ words: [String], clean: Bool) {
        for w in words {
            if clean { if !ignored.contains(w) { ignored.append(w) } } else if !typos.contains(w) { typos.append(w) }
        }
    }

    var problems: Bool { return highlights > 0 || placeholders > 0 || !typos.isEmpty || missing > 0 }

    private static func n(_ k: Int, _ one: String, _ many: String) -> String { return "\(k) " + (k == 1 ? one : many) }

    /// The window's heading and lines, as the user described them.
    var text: (title: String, lines: [String]) {
        if problems {
            var l: [String] = []
            if highlights > 0 { l.append(IBPreflight.n(highlights, "unhandled highlight", "unhandled highlights")) }
            if placeholders > 0 { l.append(IBPreflight.n(placeholders, "placeholder", "placeholders")) }
            if !typos.isEmpty { l.append(IBPreflight.n(typos.count, "typo", "typos") + ": " + typos.prefix(12).joined(separator: ", ") + (typos.count > 12 ? "\u{2026}" : "")) }
            if missing > 0 { l.append(IBPreflight.n(missing, "missing link", "missing links") + " (left empty)") }
            if !ignored.isEmpty { l.append("and " + IBPreflight.n(ignored.count, "ignored word spelling", "ignored word spellings") + ": " + ignored.joined(separator: ", ")) }
            return ("This export has:", l)
        }
        if !ignored.isEmpty {
            return ("Preflight pass with notes:", ["no highlights", "no placeholders",
                    IBPreflight.n(ignored.count, "ignored word spelling", "ignored word spellings") + ": " + ignored.joined(separator: ", "), "no missing links"])
        }
        return ("Preflight pass, all clean.", [])
    }
}
