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
    static let minWidth: Double = 260
    static let maxWidth: Double = 720
    static func clampWidth(_ w: Double) -> Double {
        if !w.isFinite || w <= 0 { return 340 }
        return min(maxWidth, max(minWidth, w))
    }
}
