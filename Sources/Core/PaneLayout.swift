// PaneLayout.swift
// alpha.101 (user, docs/LAYOUT.md 4; alpha.101: several panes inserted at once): a window's panes as a tree - splits (side by side or stacked) whose
// children are panes or other splits. The window builds nested split views from it; this file holds only
// the rules (platform-independent, T-SAFE-104). Panes are numbers here; the window maps them to panes.
//
// Kept tidy after every change: a split has at least two children; a split never holds a split of its
// own direction (that one's children join it); each split's fractions add up to 1.

import Foundation

struct PaneLayout: Codable, Equatable {
    /// A leaf: the pane's number. nil for a split.
    var pane: Int?
    /// A split: children side by side (true) or stacked top to bottom (false).
    var vertical: Bool
    var children: [PaneLayout]
    /// A split: each child's share of its length (side by side: width; stacked: height).
    var fractions: [Double]

    enum Edge: String {
        case left, right, top, bottom
        var vertical: Bool { return self == .left || self == .right }
        var after: Bool { return self == .right || self == .bottom }
    }

    static func leaf(_ id: Int) -> PaneLayout { return PaneLayout(pane: id, vertical: true, children: [], fractions: []) }

    static func split(_ vertical: Bool, _ kids: [PaneLayout], _ fr: [Double]? = nil) -> PaneLayout {
        let f = fr ?? Array(repeating: 1 / Double(max(1, kids.count)), count: kids.count)
        return PaneLayout(pane: nil, vertical: vertical, children: kids, fractions: f)
    }

    /// Windows saved before the tree: their panes in one row (or one column), with their saved sizes when
    /// they add up to something sensible.
    static func flat(_ ids: [Int], stacked: Bool, sizes: [Double] = []) -> PaneLayout {
        if ids.count <= 1 { return .leaf(ids.first ?? 0) }
        var fr: [Double]? = nil
        if sizes.count == ids.count, sizes.allSatisfy({ $0 > 1 }) {
            let t = sizes.reduce(0, +)
            fr = sizes.map { $0 / t }
        }
        return .split(!stacked, ids.map { .leaf($0) }, fr)
    }

    var isLeaf: Bool { return pane != nil }

    /// The panes in reading order (left to right, top to bottom).
    var leaves: [Int] {
        if let p = pane { return [p] }
        return children.flatMap { $0.leaves }
    }

    func contains(_ id: Int) -> Bool { return leaves.contains(id) }

    // MARK: Changes

    /// A new pane `id` beside pane `target`, on that edge. It takes half of the target's room.
    mutating func insert(_ id: Int, beside target: Int, edge: Edge) {
        insert(node: .leaf(id), beside: target, edge: edge)
    }

    /// alpha.101: several panes at once (a window docked with its own arrangement), beside pane `target`.
    mutating func insert(node: PaneLayout, beside target: Int, edge: Edge) {
        guard contains(target), Set(leaves).isDisjoint(with: node.leaves) else { return }
        self = PaneLayout.inserting(self, node, target, edge)
        tidy()
    }

    private static func inserting(_ n: PaneLayout, _ node: PaneLayout, _ target: Int, _ edge: Edge) -> PaneLayout {
        if n.pane == target {
            let kids: [PaneLayout] = edge.after ? [n, node] : [node, n]
            return .split(edge.vertical, kids)
        }
        guard !n.isLeaf else { return n }
        var m = n
        // The target is a direct child and this split runs the same way: the new pane joins it here.
        if m.vertical == edge.vertical, let i = m.children.firstIndex(where: { $0.pane == target }) {
            let half = m.fractions[i] / 2
            m.fractions[i] = half
            let at = edge.after ? i + 1 : i
            m.children.insert(node, at: at)
            m.fractions.insert(half, at: at)
            return m
        }
        m.children = m.children.map { $0.contains(target) ? inserting($0, node, target, edge) : $0 }
        return m
    }

    /// A new pane `id` along a whole side of the window: a third of the room (a share as big as the
    /// others' when that side's split already runs that way).
    mutating func insertAtWindowEdge(_ id: Int, edge: Edge) {
        insertAtWindowEdge(node: .leaf(id), edge: edge)
    }

    mutating func insertAtWindowEdge(node: PaneLayout, edge: Edge) {
        guard Set(leaves).isDisjoint(with: node.leaves) else { return }
        if !isLeaf && vertical == edge.vertical {
            let n = Double(children.count)
            let share = 1 / (n + 1)
            fractions = fractions.map { $0 * (1 - share) }
            if edge.after { children.append(node); fractions.append(share) }
            else { children.insert(node, at: 0); fractions.insert(share, at: 0) }
        } else {
            let old = self
            self = edge.after ? .split(edge.vertical, [old, node], [2.0 / 3, 1.0 / 3])
                              : .split(edge.vertical, [node, old], [1.0 / 3, 2.0 / 3])
        }
        tidy()
    }

    /// Pane `id` taken out; its room goes to its neighbours. False if it is the last pane (nothing changes).
    @discardableResult
    mutating func remove(_ id: Int) -> Bool {
        guard contains(id), leaves.count > 1 else { return false }
        self = PaneLayout.removing(self, id) ?? self
        tidy()
        return true
    }

    private static func removing(_ n: PaneLayout, _ id: Int) -> PaneLayout? {
        if n.pane == id { return nil }
        guard !n.isLeaf else { return n }
        var kids: [PaneLayout] = []
        var fr: [Double] = []
        for (c, f) in zip(n.children, n.fractions) {
            if let k = c.contains(id) ? removing(c, id) : c { kids.append(k); fr.append(f) }
        }
        if kids.isEmpty { return nil }
        if kids.count == 1 { return kids[0] }
        return .split(n.vertical, kids, fr)
    }

    /// Pane `id` swapped with the next (+1) or previous (-1) child of its split; the sizes travel with
    /// the panes. False at either end or when the pane is alone.
    @discardableResult
    mutating func move(_ id: Int, by d: Int) -> Bool {
        guard let pp = parentPath(of: id) else { return false }
        let path = pp.path, i = pp.index
        var ok = false
        PaneLayout.update(&self, path) { s in
            let j = i + d
            guard j >= 0 && j < s.children.count else { return }
            s.children.swapAt(i, j)
            s.fractions.swapAt(i, j)
            ok = true
        }
        return ok
    }

    /// Where pane `id` can move in its split: (earlier, later).
    func canMove(_ id: Int) -> (earlier: Bool, later: Bool) {
        guard let pp = parentPath(of: id), let s = node(at: pp.path) else { return (false, false) }
        return (pp.index > 0, pp.index < s.children.count - 1)
    }

    /// The split holding pane `id` turned side by side (true) or stacked, its children made equal.
    /// False when the pane is alone in the window.
    @discardableResult
    mutating func arrange(around id: Int, vertical v: Bool) -> Bool {
        guard let pp = parentPath(of: id) else { return false }
        PaneLayout.update(&self, pp.path) { s in
            s.vertical = v
            s.fractions = Array(repeating: 1 / Double(s.children.count), count: s.children.count)
        }
        tidy()
        return true
    }

    /// Which way the split holding pane `id` runs (nil: the pane is alone).
    func parentVertical(of id: Int) -> Bool? {
        guard let pp = parentPath(of: id) else { return nil }
        return node(at: pp.path)?.vertical
    }

    // MARK: Paths and tidying

    /// The child indexes from the root to the split that holds `id`, and `id`'s index in it.
    private func parentPath(of id: Int) -> (path: [Int], index: Int)? {
        guard !isLeaf else { return nil }
        for (i, c) in children.enumerated() {
            if c.pane == id { return ([], i) }
            if let pp = c.parentPath(of: id) { return ([i] + pp.path, pp.index) }
        }
        return nil
    }

    private func node(at path: [Int]) -> PaneLayout? {
        var n = self
        for i in path {
            guard i < n.children.count else { return nil }
            n = n.children[i]
        }
        return n
    }

    private static func update(_ n: inout PaneLayout, _ path: [Int], _ f: (inout PaneLayout) -> Void) {
        if path.isEmpty { f(&n); return }
        update(&n.children[path[0]], Array(path.dropFirst()), f)
    }

    /// Splits with one child replaced by it; a split inside one of the same direction merged into it; the
    /// fractions of every split made to add up to 1 (equal shares when they are missing or broken).
    mutating func tidy() {
        guard !isLeaf else { children = []; fractions = []; return }
        var kids: [PaneLayout] = []
        var fr: [Double] = []
        let ok = fractions.count == children.count && fractions.allSatisfy { $0 > 0 && $0.isFinite }
        for (i, c0) in children.enumerated() {
            var c = c0
            c.tidy()
            let f = ok ? fractions[i] : 1
            if !c.isLeaf && c.vertical == vertical {
                for (g, gf) in zip(c.children, c.fractions) { kids.append(g); fr.append(f * gf) }
            } else {
                kids.append(c)
                fr.append(f)
            }
        }
        if kids.count == 1 { self = kids[0]; return }
        let t = fr.reduce(0, +)
        children = kids
        fractions = t > 0 ? fr.map { $0 / t } : fr.map { _ in 1 / Double(fr.count) }
    }

    /// The pane numbers changed (when saving: 0, 1, 2 ... in reading order; when reopening: the new panes').
    func renumbered(_ map: [Int: Int]) -> PaneLayout {
        var n = self
        if let p = pane { n.pane = map[p] ?? p; return n }
        n.children = children.map { $0.renumbered(map) }
        return n
    }
}
