// DesktopLayout.swift - alpha.78 (user): Global PhotoLab Mode's Desktop - where the icons go.
// Platform-independent (tested in --selfcheck, T-SAFE-91..93).
//
// The Desktop is a grid of slots, filled like Finder's: the first column at the right edge, top to
// bottom, then the next column to its left. An item the user put somewhere keeps that slot (saved as
// "column,row" by name); new items take the first free slots. Clean Up forgets the saved slots.

import Foundation

struct DesktopSlot: Hashable {
    var col: Int
    var row: Int
    var key: String { return "\(col),\(row)" }
    init(col: Int, row: Int) { self.col = col; self.row = row }
    init?(key: String) {
        let p = key.split(separator: ",")
        guard p.count == 2, let c = Int(p[0]), let r = Int(p[1]), c >= 0, r >= 0 else { return nil }
        col = c; row = r
    }
}

struct DesktopLayout {
    /// The area icons may use (points, origin top-left).
    var width: Double
    var height: Double
    var cellWidth: Double
    var cellHeight: Double
    var margin: Double = 10

    var columns: Int { return max(1, Int((width - margin) / cellWidth)) }
    var rows: Int { return max(1, Int((height - margin) / cellHeight)) }
    var slotCount: Int { return columns * rows }

    /// Top-left corner of a slot.
    func origin(_ s: DesktopSlot) -> (x: Double, y: Double) {
        return (width - margin - Double(s.col + 1) * cellWidth, margin + Double(s.row) * cellHeight)
    }

    /// The n-th slot in fill order (right column first, top to bottom).
    func slot(_ n: Int) -> DesktopSlot {
        return DesktopSlot(col: n / rows, row: n % rows)
    }

    func contains(_ s: DesktopSlot) -> Bool { return s.col < columns && s.row < rows }

    /// The slot under a point (clamped to the grid).
    func slot(atX x: Double, y: Double) -> DesktopSlot {
        let c = Int(((width - margin) - x) / cellWidth)
        let r = Int((y - margin) / cellHeight)
        return DesktopSlot(col: min(max(0, c), columns - 1), row: min(max(0, r), rows - 1))
    }

    /// The free slot nearest to `s` (s itself when free); nil when the Desktop is full.
    func nearestFree(to s: DesktopSlot, taken: Set<DesktopSlot>) -> DesktopSlot? {
        if contains(s) && !taken.contains(s) { return s }
        var best: DesktopSlot? = nil
        var bestD = Int.max
        for c in 0..<columns {
            for r in 0..<rows {
                let t = DesktopSlot(col: c, row: r)
                if taken.contains(t) { continue }
                let d = (c - s.col) * (c - s.col) + (r - s.row) * (r - s.row)
                if d < bestD || (d == bestD && best.map({ c < $0.col || (c == $0.col && r < $0.row) }) ?? true) {
                    best = t
                    bestD = d
                }
            }
        }
        return best
    }

    /// Slots for `names` (in the order given): saved slots that are still on the grid and not already
    /// used keep their place; the rest take the free slots in fill order. Items that do not fit get none.
    func place(_ names: [String], saved: [String: String]) -> [String: DesktopSlot] {
        var out: [String: DesktopSlot] = [:]
        var taken = Set<DesktopSlot>()
        for n in names {
            guard let k = saved[n], let s = DesktopSlot(key: k), contains(s), !taken.contains(s) else { continue }
            out[n] = s
            taken.insert(s)
        }
        var next = 0
        for n in names where out[n] == nil {
            while next < slotCount && taken.contains(slot(next)) { next += 1 }
            if next >= slotCount { break }
            let s = slot(next)
            out[n] = s
            taken.insert(s)
        }
        return out
    }

    /// Items moved together by a drag: each keeps its offset from the one grabbed, landing on the nearest
    /// free slot. `moving` -> its current slot; the result holds the new slots.
    func move(_ moving: [(name: String, from: DesktopSlot)], grabbed: DesktopSlot, to target: DesktopSlot,
              others: Set<DesktopSlot>) -> [String: DesktopSlot] {
        var taken = others
        var out: [String: DesktopSlot] = [:]
        let dc = target.col - grabbed.col, dr = target.row - grabbed.row
        for m in moving {
            let want = DesktopSlot(col: min(max(0, m.from.col + dc), columns - 1), row: min(max(0, m.from.row + dr), rows - 1))
            guard let s = nearestFree(to: want, taken: taken) else { continue }
            out[m.name] = s
            taken.insert(s)
        }
        return out
    }
}
