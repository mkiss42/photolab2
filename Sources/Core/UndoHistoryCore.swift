// UndoHistoryCore.swift - alpha.142 (user): the Undo History's rules, platform-independent. Any change in the list
// can be undone on its own (or redone), unless a later change - still in effect - touched the same items (the same
// path, or one inside the other): that one has to be undone first, so nothing is undone on top of a newer state.

import Foundation

enum UndoTouch {
    /// Every path a change involves (where things were and where they are now).
    static func paths(_ r: UndoRecord) -> [String] {
        switch r {
        case .renamed(let from, let to): return [from, to]
        case .renamedMany(let pairs): return pairs.flatMap { [$0.from, $0.to] }
        case .createdFolder(let path): return [path]
        case .trashed(let items): return items.map { $0.original }
        case .moved(let pairs): return pairs.flatMap { [$0.from, $0.to] }
        case .movedAcrossVolumes(let items): return items.flatMap { [$0.original, $0.copy] }
        case .copied(let paths): return paths
        case .createdItems(let paths, _): return paths
        case .tagsChanged(let items): return items.map { $0.path }
        case .metadata(let items): return items.map { $0.image }
        case .captureTimes(let items): return items.flatMap { [$0.image, $0.file] }
        case .group(let rs, _): return rs.flatMap { paths($0) }
        }
    }

    /// Do two sets of paths meet: the same item, or one inside the other?
    static func overlaps(_ a: [String], _ b: [String]) -> Bool {
        if a.isEmpty || b.isEmpty { return false }
        let sb = Set(b)
        for p in a where sb.contains(p) { return true }
        for p in a {
            for q in b where p.hasPrefix(q + "/") || q.hasPrefix(p + "/") { return true }
        }
        return false
    }

    /// The first later change (index into `entries`, oldest first) still in effect that touched what entry `i`
    /// touched - the one that has to be undone first - or nil when entry `i` can be undone (or redone) now.
    static func blocker(_ i: Int, _ entries: [(paths: [String], inEffect: Bool)]) -> Int? {
        guard i >= 0 && i < entries.count else { return nil }
        let mine = entries[i].paths
        var j = i + 1
        while j < entries.count {
            if entries[j].inEffect && overlaps(mine, entries[j].paths) { return j }
            j += 1
        }
        return nil
    }

    /// How many items a change is about (for the list).
    static func count(_ r: UndoRecord) -> Int {
        switch r {
        case .renamed, .createdFolder: return 1
        case .renamedMany(let p): return p.count
        case .trashed(let p): return p.count
        case .moved(let p): return p.count
        case .movedAcrossVolumes(let p): return p.count
        case .copied(let p): return p.count
        case .createdItems(let p, _): return p.count
        case .tagsChanged(let p): return p.count
        case .metadata(let p): return p.count
        case .captureTimes(let p): return p.count
        case .group(let rs, _): return rs.reduce(0) { $0 + count($1) }
        }
    }
}
