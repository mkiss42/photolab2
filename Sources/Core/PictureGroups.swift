// PictureGroups.swift
// alpha.131 (user and Justin, decided together): ONE rule for which files belong together as one picture -
// used by the List (one row per group) and the Contact Sheet (one tile per group), by every command and by
// where metadata is read and written. Pure Foundation (listings only, no file read), tested on Linux.
//
// The rule:
// - only files in the same folder with the same base name (upper / lower case ignored);
// - a camera RAW (NEF, CR3 ... not DNG) owns the JPG / JPEG / HEIC / HEIF and the XMP / ACR sidecar of its
//   name; a DNG of the same name stands alone (it was converted later);
// - no camera RAW but a DNG: the DNG owns them (a camera that shoots DNG);
// - two camera RAWs of one name, or no RAW at all (JPG + XMP): no group - every file stands alone;
// - "DSC_1.NEF.xmp" belongs only to DSC_1.NEF; "DSC_1.xmp" to the group's RAW.
//
// What follows from it (PLAN.md Decision Log 2026-12-07):
// - a view that combines (List: Settings "one row", Contact Sheet: "one tile") moves, copies, trashes,
//   renames and writes metadata to the whole group; a view that separates acts on exactly the files picked;
// - a RAW's metadata always goes to its sidecar too (where it lives), in either view; a JPG / HEIC is its own
//   picture for metadata (it never reads or writes the RAW's sidecar) unless the view combines.

import Foundation

enum PictureGroups {
    enum Role { case cameraRaw, dng, image, sidecar }

    static let imageExts: Set<String> = ["jpg", "jpeg", "jpe", "heic", "heif"]
    static let sidecarExts: Set<String> = ["xmp", "acr"]

    /// What a file is in a group, nil = never in one.
    static func role(_ name: String) -> Role? {
        let e = Paths.fileExtension(name)
        if sidecarExts.contains(e) { return .sidecar }
        if e == "dng" { return .dng }
        if PhotoFormats.raw.contains(e) { return .cameraRaw }
        if imageExts.contains(e) { return .image }
        return nil
    }

    /// "DSC_1" for DSC_1.NEF, DSC_1.JPG, DSC_1.xmp and DSC_1.NEF.xmp (the last one also says it is for
    /// "DSC_1.NEF"). The name's own case.
    static func base(_ name: String) -> (base: String, sidecarFor: String?) {
        let b = Paths.baseName(name)
        if role(name) == .sidecar, let r = role(b), r != .sidecar {
            return (Paths.baseName(b), b)
        }
        return (b, nil)
    }

    /// One folder's groups (only those of two or more files): the owner (RAW or DNG) first, then the other
    /// pictures, then the sidecars, each by name.
    static func groups(_ names: [String]) -> [[String]] {
        var byKey: [String: [String]] = [:]
        var order: [String] = []
        for n in names where role(n) != nil {
            let k = base(n).base.lowercased()
            if byKey[k] == nil { order.append(k) }
            byKey[k, default: []].append(n)
        }
        var out: [[String]] = []
        for k in order {
            let files = byKey[k]!.sorted()
            let raws = files.filter { role($0) == .cameraRaw }
            let dngs = files.filter { role($0) == .dng }
            let owner: String
            if raws.count == 1 {
                owner = raws[0]
            } else if raws.isEmpty && dngs.count == 1 {
                owner = dngs[0]
            } else {
                continue
            }
            var g = [owner]
            g += files.filter { role($0) == .image }
            for s in files where role(s) == .sidecar {
                if let f = base(s).sidecarFor, f.lowercased() != owner.lowercased() { continue }   // another file's
                g.append(s)
            }
            if g.count >= 2 { out.append(g) }
        }
        return out
    }

    /// The group `name` is in (owner first), or just [name].
    static func group(of name: String, in names: [String]) -> [String] {
        let low = name.lowercased()
        return groups(names).first { g in g.contains { $0.lowercased() == low } } ?? [name]
    }

    /// The owner -> sidecar name of one folder (RAWs and DNGs that own one).
    static func sidecars(_ names: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for g in groups(names) {
            if let s = g.first(where: { PhotoFormats.isSidecar($0) }) { out[g[0]] = s }
        }
        return out
    }

    /// `paths` with every group mate (same folder) added, each path once, in order. `list(dir)` gives the
    /// names in a folder (called once per folder).
    static func expand(_ paths: [String], list: (String) -> [String]) -> [String] {
        var byFolder: [String: [[String]]] = [:]
        var out: [String] = []
        var seen = Set<String>()
        for p in paths {
            if seen.insert(p).inserted { out.append(p) }
            guard role(Paths.lastComponent(p)) != nil else { continue }
            let dir = Paths.parent(p)
            if byFolder[dir] == nil { byFolder[dir] = groups(list(dir)) }
            let low = Paths.lastComponent(p).lowercased()
            guard let g = byFolder[dir]!.first(where: { g in g.contains { $0.lowercased() == low } }) else { continue }
            for n in g {
                let m = Paths.join(dir, n)
                if seen.insert(m).inserted { out.append(m) }
            }
        }
        return out
    }

    /// THE decision for every file operation and metadata write from a view: combined = the whole groups,
    /// separate = exactly the files picked (safety: a separate view never takes a file along).
    static func forOperation(_ paths: [String], combined: Bool, list: (String) -> [String]) -> [String] {
        return combined ? expand(paths, list: list) : paths
    }

    /// `paths` as groups (owner first): each picked file's group once; files in no group alone. For batch
    /// renames (one number per group) and Find and Replace on names.
    static func operationGroups(_ paths: [String], combined: Bool, list: (String) -> [String]) -> [[String]] {
        if !combined { return paths.map { [$0] } }
        var byFolder: [String: [[String]]] = [:]
        var out: [[String]] = []
        var taken = Set<String>()
        for p in paths where !taken.contains(p) {
            let dir = Paths.parent(p)
            if role(Paths.lastComponent(p)) != nil && byFolder[dir] == nil { byFolder[dir] = groups(list(dir)) }
            let low = Paths.lastComponent(p).lowercased()
            if let g = byFolder[dir]?.first(where: { g in g.contains { $0.lowercased() == low } }) {
                let full = g.map { Paths.join(dir, $0) }
                for m in full { taken.insert(m) }
                out.append(full)
            } else {
                taken.insert(p)
                out.append([p])
            }
        }
        return out
    }

    /// A group renamed by its owner: every member gets the owner's new base name and keeps the rest of its
    /// own name (".JPG", ".NEF.xmp"). nil when the new name changes the owner's extension.
    static func renames(members: [String], owner: String, newOwnerName: String) -> [(path: String, newName: String)]? {
        let ownerName = Paths.lastComponent(owner)
        let oldExt = Paths.fileExtension(ownerName), newExt = Paths.fileExtension(newOwnerName)
        guard oldExt == newExt else { return nil }
        let newBase = newExt.isEmpty ? newOwnerName : String(newOwnerName.dropLast(newExt.count + 1))
        guard !newBase.isEmpty else { return nil }
        return members.map { m in (path: m, newName: PictureGroups.newName(Paths.lastComponent(m), newBase: newBase)) }
    }

    /// "DSC_1.NEF.xmp" with the new base "Job_1" -> "Job_1.NEF.xmp".
    static func newName(_ name: String, newBase: String) -> String {
        let b = base(name).base
        return newBase + String(name.dropFirst(b.count))
    }

    /// The badge of a combined tile: the pictures' types ("NEF+JPG"); nil when only a sidecar is with it.
    static func badge(_ group: [String]) -> String? {
        let pics = group.filter { role($0) != .sidecar }
        if pics.count < 2 { return nil }
        return pics.map { Paths.fileExtension($0).uppercased() }.joined(separator: "+")
    }
}
