// IBShare.swift - InstaBinder alpha.120: one binder open on several Macs at once (docs/INSTABINDER.md 21).
//  - The Macs that have the same .instabinder open form a room (PhotoLab's lab network: host.room.*). The
//    one that opened it first is the writer: it alone saves the file and decides the order of changes.
//  - Every change made on another Mac goes to the writer as that Mac's whole binder plus the revision it
//    started from; the writer merges it (IBMerge: what that Mac changed since then is applied), counts a
//    new revision and sends the result to everyone. Two Macs changing the same thing at the same time: the
//    change that reached the writer first stays; the other Mac is told its change was not applied.
//  - The writer leaving (closing the binder, quitting, its Mac asleep): the next-oldest Mac becomes the
//    writer; it holds the whole binder already.
//  - Pictures are named for the other Macs by their share ({host, share, rel}), each Mac finds them under
//    its own mount (host.paths.lab / host.paths.local).
//  - A save stamp in the file guards against two writers that cannot see each other: a stamp the writer
//    never heard of means another Mac saved the file, and the writer stops writing.
// IBMerge is plain Foundation (self-tested: T-IB-27, T-IB-28).

import Foundation

enum IBMerge {
    /// Keys whose differences are never reported as conflicts (bookkeeping): the other Mac's value is taken.
    static let quiet: Set<String> = ["spellChecked", "globalSpellChecked", "aspects"]

    /// JSON (as JSONSerialization makes it) without Swift types, so values compare reliably.
    static func normalize(_ j: Any) -> Any? {
        guard JSONSerialization.isValidJSONObject(j), let d = try? JSONSerialization.data(withJSONObject: j, options: []) else { return nil }
        return try? JSONSerialization.jsonObject(with: d, options: [])
    }

    static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (nil, let x?), (let x?, nil): return x is NSNull
        case (let x?, let y?): return (x as AnyObject).isEqual(y)
        }
    }

    private static func idList(_ v: Any?) -> [[String: Any]]? {
        guard let a = v as? [Any] else { return nil }
        var out: [[String: Any]] = []
        for e in a { guard let d = e as? [String: Any], d["id"] is String else { return nil }; out.append(d) }
        return out
    }

    private static func ids(_ a: [[String: Any]]) -> [String] { return a.map { $0["id"] as? String ?? "" } }

    /// Did the relative order of the elements both lists hold change?
    private static func reordered(_ from: [String], _ to: [String]) -> Bool {
        let both = Set(from).intersection(to)
        return from.filter { both.contains($0) } != to.filter { both.contains($0) }
    }

    /// `theirs` (what another Mac made of `base`) applied to `mine` (what this Mac made of it meanwhile).
    /// Where both changed the same value differently, `mine` stays and the place is added to `conflicts`.
    /// Lists of objects with an "id" (pages) are merged element by element: added, removed, reordered.
    static func merge(base: Any?, mine: Any?, theirs: Any?, path: [String] = [], conflicts: inout [[String]]) -> Any? {
        if same(theirs, base) { return mine }
        if same(mine, base) { return theirs }
        if same(mine, theirs) { return mine }
        let key = path.last ?? ""
        if quiet.contains(key) { return theirs }
        if let m = mine as? [String: Any], let t = theirs as? [String: Any], (base == nil || base is NSNull || base is [String: Any]) {
            let b = base as? [String: Any] ?? [:]
            var out = m
            for k in Set(m.keys).union(t.keys).union(b.keys) {
                let r = merge(base: b[k], mine: m[k], theirs: t[k], path: path + [k], conflicts: &conflicts)
                if let v = r { out[k] = v } else { out.removeValue(forKey: k) }
            }
            return out
        }
        if let m = idList(mine), let t = idList(theirs), let b = idList(base ?? [Any]()) {
            return mergeList(b, m, t, path: path, conflicts: &conflicts)
        }
        conflicts.append(path)
        return mine
    }

    private static func mergeList(_ b: [[String: Any]], _ m: [[String: Any]], _ t: [[String: Any]], path: [String],
                                  conflicts: inout [[String]]) -> [Any] {
        var bb: [String: [String: Any]] = [:], mm = bb, tt = bb
        for e in b { bb[e["id"] as? String ?? ""] = e }
        for e in m { mm[e["id"] as? String ?? ""] = e }
        for e in t { tt[e["id"] as? String ?? ""] = e }
        var keep: [String: Any] = [:]
        for id in Set(mm.keys).union(tt.keys) {
            let inB = bb[id] != nil, inM = mm[id] != nil, inT = tt[id] != nil
            switch (inB, inM, inT) {
            case (true, true, true):
                keep[id] = merge(base: bb[id], mine: mm[id], theirs: tt[id], path: path + [id], conflicts: &conflicts)
            case (true, true, false):                    // they removed it
                if same(mm[id], bb[id]) { continue }
                conflicts.append(path + [id]); keep[id] = mm[id]    // I changed it meanwhile: it stays
            case (true, false, true):                    // I removed it
                if !same(tt[id], bb[id]) { conflicts.append(path + [id]) }
            case (false, true, _): keep[id] = mm[id]     // added here
            case (false, false, true): keep[id] = tt[id] // added there
            default: break
            }
        }
        // the order: theirs when only they reordered, else mine; what only the other side has goes after the
        // element it follows there
        let bo = ids(b), mo = ids(m), to = ids(t)
        let theirsFirst = reordered(bo, to) && !reordered(bo, mo)
        let primary = theirsFirst ? to : mo, secondary = theirsFirst ? mo : to
        var order = primary.filter { keep[$0] != nil }
        var placed = Set(order)
        for (i, id) in secondary.enumerated() where keep[id] != nil && !placed.contains(id) {
            var at = 0
            for j in stride(from: i - 1, through: 0, by: -1) {
                if let k = order.firstIndex(of: secondary[j]) { at = k + 1; break }
            }
            order.insert(id, at: at)
            placed.insert(id)
        }
        return order.compactMap { keep[$0] }
    }

    /// The places where `a` and `b` differ (for whose change a value is).
    static func changedPaths(_ a: Any?, _ b: Any?, path: [String] = [], into out: inout [[String]]) {
        if same(a, b) { return }
        if let x = a as? [String: Any], let y = b as? [String: Any] {
            for k in Set(x.keys).union(y.keys) { changedPaths(x[k], y[k], path: path + [k], into: &out) }
            return
        }
        if let x = idList(a), let y = idList(b) {
            var xx: [String: [String: Any]] = [:], yy = xx
            for e in x { xx[e["id"] as? String ?? ""] = e }
            for e in y { yy[e["id"] as? String ?? ""] = e }
            for id in Set(xx.keys).union(yy.keys) { changedPaths(xx[id], yy[id], path: path + [id], into: &out) }
            // alpha.128 (user: "the second editor can't change the sequence"): a new order is a change too
            if reordered(ids(x), ids(y)) { out.append(path) }
            return
        }
        out.append(path)
    }
}

/// What a binder open on several Macs needs to know (main thread).
final class IBShare {
    struct Member { var id: String; var name: String; var since: Double }

    let file: String
    var me = Member(id: "", name: "", since: 0)
    var members: [Member] = []
    var joined = false
    /// The revision this Mac holds (the writer's latest it has seen; the writer's own).
    var rev = 0
    /// Followers: the writer's last binder (content, this Mac's paths) - what this Mac's own changes are
    /// changes of.
    var confirmed: [String: Any]?
    /// The writer: recent revisions (to merge changes made on them).
    var history: [Int: [String: Any]] = [:]
    /// Followers: this Mac's changes sent so far / the last one the writer took.
    var seq = 0
    var ackedSeq = 0
    /// The writer: the last change it took from each Mac; who changed each place last (for "iMac3 changed...").
    var ackedBy: [String: Int] = [:]
    var authors: [String: String] = [:]
    /// Which pages each other Mac has selected (its name).
    var presence: [String: (name: String, pages: [String])] = [:]
    var waitingForWriter = false
    /// alpha.128 (user): the Mac that took control - only it changes the binder meanwhile (the writer still
    /// saves; nil: everyone edits).
    var control: Member?
    /// Paths <-> how other Macs find them ("lab:" tokens), remembered.
    var toLab: [String: String] = [:]
    var fromLab: [String: String] = [:]

    init(file: String) { self.file = file }

    /// The writer: the Mac in the room the longest (ties: the smaller id).
    var writer: Member? {
        return members.min { ($0.since, $0.id) < ($1.since, $1.id) }
    }
    var isWriter: Bool { return writer.map { $0.id == me.id } ?? true }
    var others: [Member] { return members.filter { $0.id != me.id } }
    var isShared: Bool { return joined && !others.isEmpty }

    static func token(_ d: [String: Any]) -> String? {
        guard let h = d["host"] as? String, let s = d["share"] as? String, let r = d["rel"] as? String else { return nil }
        return "lab:" + h + "\t" + s + "\t" + r
    }

    static func shareDict(_ token: String) -> [String: Any]? {
        guard token.hasPrefix("lab:") else { return nil }
        let p = String(token.dropFirst(4)).components(separatedBy: "\t")
        guard p.count == 3 else { return nil }
        return ["host": p[0], "share": p[1], "rel": p[2]]
    }

    func remember(history j: [String: Any], at r: Int) {
        history[r] = j
        for k in history.keys where k < r - 40 { history.removeValue(forKey: k) }
    }

    func author(of path: [String]) -> String? {
        var p = path
        while !p.isEmpty {
            if let a = authors[p.joined(separator: "/")] { return a }
            p.removeLast()
        }
        return nil
    }
}
