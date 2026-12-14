// ElvisChanges.swift
// 1.0.0-alpha.167 (user, PLAN.md Decision Log 2026-12-13 "Plugins through PhotoLab's Elvis"): the rules for
// changing an Elvis asset - which fields may be written, which renames are allowed, how a batch is looked at
// before anything is sent (the preflight), and how a write is matched against what the user confirmed.
// Pure logic (no Elvis, no UI): ElvisClient applies the field and rename rules itself on every change; the app's
// preflight (ElvisPluginHost) shows these verdicts and examples and asks once per batch.

import Foundation

enum ElvisChanges {
    /// Never written, whatever the field definitions say: where and what the asset is, Elvis's own bookkeeping.
    static let systemFields: Set<String> = ["id", "name", "filename", "extension", "mimetype", "assetpath", "folderpath", "permissions",
                                            "versionnumber", "checkedout", "checkedoutby", "metadatacomplete", "sceid", "scepublished"]
    static let systemPrefixes = ["asset", "file", "folder", "preview", "thumbnail", "original", "version", "checked", "relation",
                                 "parent", "ancestor", "container", "sce", "highres"]

    /// Why field `name` may not be written with `value` (nil: it may). `def`: its imported field definition (none:
    /// refused - PhotoLab writes only fields it knows). On an archived asset a field Elvis writes into the file is
    /// refused: Elvis would fetch the original from tape.
    static func fieldProblem(_ name: String, _ def: ElvisField?, value: Any, archived: Bool, archivedField: String) -> String? {
        let low = name.lowercased()
        if name.isEmpty || name.count > 100 { return "not a field name" }
        if !archivedField.isEmpty && low == archivedField.lowercased() { return "the archived flag is Elvis's own (PhotoLab never writes it)" }
        if systemFields.contains(low) || systemPrefixes.contains(where: { low.hasPrefix($0) }) { return "a field Elvis keeps itself (where and what the asset is)" }
        guard let d = def else { return "not in the imported field definitions (Settings > Elvis)" }
        if !d.editable { return "Elvis's field definitions say it can't be edited" }
        if archived && d.fileFields { return "Elvis writes this field into the file, and the asset is archived - restore it first" }
        if value is [Any] && !d.multivalue { return "it holds one value, not a list" }
        if key(value).count > 10_000 { return "the value is too long" }
        return nil
    }

    /// Why renaming `old` to `new` is not an in-place suffix change (nil: it is). Allowed: the same extension, and the
    /// new name's stem is the old one with up to 40 characters added at its end, or the other way round (a suffix
    /// taken off). Nothing else: no other folder, no other name.
    static func suffixRenameProblem(old: String, new: String) -> String? {
        if new.isEmpty || new.contains("/") || new == "." || new == ".." { return "not a file name" }
        if new.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return "the new name holds an invisible character" }
        if new == old { return "the name is the same" }
        let (os, oe) = split(old), (ns, ne) = split(new)
        if oe != ne { return "the extension would change" }
        let longer = ns.count > os.count ? ns : os, shorter = ns.count > os.count ? os : ns
        if shorter.isEmpty || !longer.hasPrefix(shorter) { return "only a suffix may be added or taken off (the rest of the name stays)" }
        if longer.count - shorter.count > 40 { return "the suffix is longer than 40 characters" }
        if longer.dropFirst(shorter.count).trimmingCharacters(in: .whitespaces).isEmpty { return "the suffix is only spaces" }
        return nil
    }

    static func split(_ name: String) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[dot...]))
    }

    /// A value as compared with a confirmed one: lists in order, true/false, numbers and text as Elvis shows them.
    static func key(_ v: Any?) -> String {
        guard let v = v, !(v is NSNull) else { return "" }
        if let a = v as? [Any] { return a.map { key($0) }.joined(separator: "\u{1F}") }
        if let n = v as? NSNumber {
            #if canImport(Darwin)
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            #endif
            return n.stringValue
        }
        if let b = v as? Bool { return b ? "true" : "false" }
        return "\(v)".trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A value for the confirmation's examples (short, one line).
    static func shown(_ v: Any?) -> String {
        let k = key(v).replacingOccurrences(of: "\u{1F}", with: ", ").replacingOccurrences(of: "\n", with: " \u{21B5} ")
        if k.isEmpty { return "(empty)" }
        return k.count > 60 ? String(k.prefix(57)) + "\u{2026}" : k
    }

    // MARK: The preflight - a batch looked at before anything is sent

    /// One asked-for change: fields to set, a new name, or (File Router's Replace) a file to put in its place.
    struct Item {
        var id: String
        var set: [String: Any] = [:]
        var name: String? = nil
        var file: String? = nil
        var fileName: String? = nil
        var fileFolder: String? = nil
        var fileSize: Int64? = nil
        init(id: String) { self.id = id }
    }

    /// What the preflight found for one item: refused (and why), or the lines that show what will change.
    struct Verdict {
        var id: String
        var asset: String
        var why: String?
        var lines: [String]
        /// what a confirmed write may set: field -> the new value and the value now (to put it back)
        var fields: [String: Set<String>]
        var names: Set<String>
    }

    /// `md`: the asset's metadata read fresh (nil: Elvis doesn't have it). `fieldDef`: the imported definitions.
    static func verdict(_ it: Item, md: [String: Any]?, archivedField: String, fieldDef: (String) -> ElvisField?) -> Verdict {
        var v = Verdict(id: it.id, asset: it.id, why: nil, lines: [], fields: [:], names: [])
        guard ElvisClient.isAssetID(it.id) else { v.why = "not an Elvis asset id"; return v }
        guard let m = md else { v.why = "Elvis doesn't have it (or this login can't see it)"; return v }
        let path = ElvisClient.str(m["assetPath"])
        let name = Paths.lastComponent(path)
        v.asset = name.isEmpty ? it.id : name
        if archivedField.isEmpty { v.why = "the archived flag field is not set (Settings > Elvis)"; return v }
        let archived = ElvisCatalog.isArchivedValue(m[archivedField])
        let collection = ElvisClient.str(m["assetDomain"]).lowercased() == "container"
        if it.set.isEmpty && it.name == nil && it.file == nil { v.why = "nothing to change"; return v }
        for k in it.set.keys.sorted() {
            if let why = fieldProblem(k, fieldDef(k), value: it.set[k] as Any, archived: archived, archivedField: archivedField) {
                v.why = "\(k): \(why)"; return v
            }
            v.fields[k] = [key(it.set[k]), key(m[k])]
            v.lines.append("\(v.asset) \u{2014} \(k): \u{201C}\(shown(m[k]))\u{201D} \u{2192} \u{201C}\(shown(it.set[k]))\u{201D}")
        }
        if let n = it.name {
            if archived { v.why = "archived - restore it first (a rename would make Elvis read the tape)"; return v }
            if collection { v.why = "collections are not renamed this way"; return v }
            if let why = suffixRenameProblem(old: name, new: n) { v.why = "\(name) \u{2192} \(n): \(why)"; return v }
            v.names = [n, name]
            v.lines.append("\(name) \u{2192} \(n) (renamed where it is)")
        }
        if let f = it.file {
            if archived { v.why = "archived - restore it first"; return v }
            if collection { v.why = "a collection has no file"; return v }
            let want = it.fileName ?? Paths.lastComponent(f)
            if want != name { v.why = "the file is \(want), the asset \(name)"; return v }
            if let folder = it.fileFolder, folder != Paths.parent(path) { v.why = "the asset is in another folder"; return v }
            let held = ElvisClient.int(m["fileSize"]).map { Int64($0) }
            func mb(_ n: Int64?) -> String { return n.map { String(format: "%.1f MB", Double($0) / 1_048_576) } ?? "?" }
            v.lines.append("\(name): the file replaced (\(mb(held)) in Elvis \u{2192} \(mb(it.fileSize)) new; Elvis keeps the earlier one as a version)")
        }
        return v
    }

    /// The fields a preflight must read for these items.
    static func fieldsToRead(_ items: [Item], archivedField: String) -> [String] {
        var f = Set(["assetPath", "folderPath", "filename", "assetDomain", "fileSize"])
        if !archivedField.isEmpty { f.insert(archivedField) }
        for i in items { f.formUnion(i.set.keys) }
        return f.sorted()
    }
}
