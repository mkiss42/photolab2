// SheetRouting.swift
// alpha.100 (user, docs/LAYOUT.md section 3): which Contact Sheet takes "Open in Contact Sheet".
// Platform-independent (T-SAFE-103): frames are plain numbers, windows plain flags.

import Foundation

enum SheetRouting {
    /// A pane's frame in its window (any coordinate system where y grows one way for every frame).
    struct Box: Equatable {
        var x: Double, y: Double, width: Double, height: Double
        var maxX: Double { return x + width }
        var maxY: Double { return y + height }
        var midX: Double { return x + width / 2 }
        var midY: Double { return y + height / 2 }
    }

    /// The docked sheet for a request from the pane at `source`: first a sheet to its right that overlaps it
    /// vertically, then any sheet to its right, then any sheet - nearest (centre to centre) within each group.
    /// Returns an index into `sheets`, nil when there is none.
    static func dockedTarget(source s: Box, sheets: [Box]) -> Int? {
        var best: (index: Int, tier: Int, distance: Double)?
        for (i, f) in sheets.enumerated() {
            let right = f.x >= s.maxX - 1
            let overlaps = f.y < s.maxY && f.maxY > s.y
            let tier = right && overlaps ? 0 : (right ? 1 : 2)
            let dx = f.midX - s.midX, dy = f.midY - s.midY
            let d = dx * dx + dy * dy
            if let b = best, (b.tier, b.distance) <= (tier, d) { continue }
            best = (i, tier, d)
        }
        return best?.index
    }

    /// A floating sheet window as the routing sees it.
    struct Floating: Equatable {
        /// Larger = became the active window more recently.
        var lastActive: Double
        var visible: Bool
        var minimized: Bool
        /// On the desktop (Space) shown now. Meaningless while not visible.
        var onThisDesktop: Bool
        /// Available to take a folder without pulling it from the Dock or another desktop: shown here, or
        /// hidden with Esc (it comes back on this desktop).
        var available: Bool { return !minimized && (!visible || onThisDesktop) }
    }

    /// The floating sheet for a request: the last active one unless it is minimized or on another desktop;
    /// then the most recently active one visible here; then one hidden with Esc. nil = open a new one.
    static func floatingTarget(_ sheets: [Floating]) -> Int? {
        let order = sheets.indices.sorted { sheets[$0].lastActive > sheets[$1].lastActive }
        guard let last = order.first else { return nil }
        if sheets[last].available { return last }
        if let v = order.first(where: { sheets[$0].visible && sheets[$0].available }) { return v }
        return order.first(where: { sheets[$0].available })
    }
}
