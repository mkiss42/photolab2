// ElvisToolsState.swift
// 1.0.0-alpha.139: which Elvis Tools are open, kept as one text pref ("metadata,relations").
// Unknown names (a tool from a newer PhotoLab) are dropped, doubles are dropped, and the tools always stand in the
// strip's order, so the stack in the panel never depends on the order they were opened in.

import Foundation

enum ElvisToolsState {
    static func parse(_ text: String, known: [String]) -> [String] {
        let want = Set(text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        return known.filter { want.contains($0) }
    }

    static func encode(_ open: [String], known: [String]) -> String {
        return parse(open.joined(separator: ","), known: known).joined(separator: ",")
    }

    /// `open` with `tool` opened (or closed when it was open).
    static func toggled(_ open: [String], _ tool: String, known: [String]) -> [String] {
        let now = parse(open.joined(separator: ","), known: known)
        if now.contains(tool) { return now.filter { $0 != tool } }
        return parse((now + [tool]).joined(separator: ","), known: known)
    }

    /// Width of the docked panel, kept between these limits.
    static let minWidth: Double = 190      // alpha.145: narrower (user)
    static let maxWidth: Double = 720
    static func clampWidth(_ w: Double) -> Double {
        if !w.isFinite || w <= 0 { return 340 }
        return min(maxWidth, max(minWidth, w))
    }
}

/// alpha.143 (user): the Metadata tool's pinned fields - a list of field names shown on top (below Elvis ID), in
/// the user's order, kept as they are in their own category too. Reordered only among themselves.
enum ElvisMetaPins {
    static func toggled(_ pins: [String], _ field: String) -> [String] {
        if pins.contains(field) { return pins.filter { $0 != field } }
        return pins + [field]
    }

    /// `moving` dropped at `index` of the pinned list (an index counted before they were taken out).
    static func moved(_ pins: [String], _ moving: [String], to index: Int) -> [String] {
        let set = Set(moving)
        let keep = moving.filter { pins.contains($0) }
        if keep.isEmpty { return pins }
        let before = pins.prefix(max(0, min(index, pins.count))).filter { !set.contains($0) }.count
        var rest = pins.filter { !set.contains($0) }
        rest.insert(contentsOf: keep, at: min(before, rest.count))
        return rest
    }

    static let multiple = "[ multiple values ]"

    /// Several assets' records as one: a field the same everywhere shows its value, otherwise "[ multiple values ]".
    static func merge(_ records: [[String: Any]]) -> [String: Any] {
        guard let first = records.first else { return [:] }
        if records.count == 1 { return first }
        var keys = Set<String>()
        for r in records { keys.formUnion(r.keys) }
        var out: [String: Any] = [:]
        for k in keys {
            let vals = records.map { ElvisClient.display($0[k]) }
            out[k] = Set(vals).count == 1 ? vals[0] : multiple
        }
        return out
    }
}
