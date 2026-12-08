// FileSets.swift  (ported from PhotoLab 2 0.9.2; PhotoLab 1's GROUPABLE_EXTENSIONS)
// One row per set in the list (lab decision 2026-11-25): the files of a set - a RAW, its JPEG/HEIC
// and its XMP/ACR sidecar with the same name - are shown as one row, by a representative member
// (the RAW if there is one, else the JPEG/HEIC, else the sidecar), with the members' total size and
// an Ext label like "NEF+JPG+XMP". Commands on that row (copy, move, trash, rename, drag) act on
// every member. Pure: works on listings only, no file is read.

import Foundation

struct SetRow {
    /// The representative; its size is all members together.
    let entry: FileEntry
    /// Ordinary files and folders: empty. A set: every member, in rank order (representative first).
    let members: [FileEntry]
}

enum FileSets {
    /// Settings: show sets as one row (default on).
    static var enabled: Bool {
        get { return UserDefaults.standard.object(forKey: "fileSets") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "fileSets") }
    }

    static func groupable(_ name: String) -> Bool { return PictureGroups.role(name) != nil }

    /// "DSC_1" and "NEF" from "DSC_1.NEF" (the last dot; a leading dot is part of the name).
    static func split(_ name: String) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        return (String(name[name.startIndex..<dot]), String(name[name.index(after: dot)...]))
    }

    /// 0 RAW, 1 JPEG/HEIC, 2 sidecar: representative choice and Ext order.
    static func rank(_ name: String) -> Int {
        if PhotoFormats.isRaw(name) { return 0 }
        let e = Paths.fileExtension(name).lowercased()
        return e == "xmp" || e == "acr" ? 2 : 1
    }

    static func rows(_ entries: [FileEntry]) -> [SetRow] {
        // alpha.131: the groups are PictureGroups' (the one rule of the List and the Contact Sheet).
        var byName: [String: FileEntry] = [:]
        for e in entries where e.kind == .file { byName[e.name] = e }
        var groupOf: [String: [String]] = [:]       // member name -> its group (owner first)
        for g in PictureGroups.groups(entries.filter { $0.kind == .file }.map { $0.name }) {
            for n in g { groupOf[n] = g }
        }
        var out: [SetRow] = []
        var done = Set<String>()
        for e in entries {
            guard e.kind == .file, let g = groupOf[e.name] else {
                out.append(SetRow(entry: e, members: []))
                continue
            }
            if done.contains(g[0]) { continue }
            done.insert(g[0])
            let m = g.compactMap { byName[$0] }.sorted { a, b in
                let ra = rank(a.name), rb = rank(b.name)
                return ra != rb ? ra < rb : a.name < b.name
            }
            if m.count < 2 { out.append(SetRow(entry: e, members: [])); continue }
            var rep = m[0]
            rep.size = m.reduce(Int64(0)) { $0 + max(0, $1.size) }
            out.append(SetRow(entry: rep, members: m))
        }
        return out
    }

    /// "NEF+JPG+XMP" (members in rank order); a single file: its extension.
    static func extLabel(_ name: String, members: [FileEntry]) -> String {
        if members.isEmpty { return split(name).ext.uppercased() }
        return members.map { split($0.name).ext.uppercased() }.joined(separator: "+")
    }

    /// Renaming a set's row to `newName`: every member gets the new base name and keeps the rest of its
    /// own name (".JPG", ".NEF.xmp"). Nil when the extension of the row itself would change (then only that
    /// file is renamed).
    static func renames(members: [FileEntry], repName: String, newName: String) -> [(path: String, newName: String)]? {
        guard let rep = members.first(where: { $0.name == repName }) else { return nil }
        return PictureGroups.renames(members: members.map { $0.path }, owner: rep.path, newOwnerName: newName)
    }

    /// "7 items (1 set, 9 total)" parts: rows, sets, files.
    static func counts(_ rows: [(entry: FileEntry, members: [FileEntry])]) -> (rows: Int, sets: Int, files: Int) {
        var sets = 0, files = 0
        for r in rows {
            if r.members.isEmpty { files += 1 } else { sets += 1; files += r.members.count }
        }
        return (rows.count, sets, files)
    }
}
