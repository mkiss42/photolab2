// DataTransfer.swift  (PhotoLab, PLAN.md Decision Log 2026-11-30)
// Export / Import PhotoLab Data: what a user set up on one Mac (settings and presets, workspaces, face
// databases, Goodbye Drill trainings, optionally the AI models) in one .photolabdata file (a zip),
// taken to another Mac on a memory stick. The plain logic, checked by --facetest:
// - which settings travel (not this Mac's own: window places, its face-database identity, counters);
// - what an import would change: new, the same, or different from what is here (a conflict the user
//   decides: keep mine, take the imported one, or keep both where that makes sense).

import Foundation

enum DataTransfer {
    static let formatVersion = 1
    static let fileExtension = "photolabdata"

    /// Settings that belong to this Mac and never travel.
    static func excluded(_ key: String) -> Bool {
        let prefixes = ["NSWindow Frame", "NSSplitView", "NSTableView", "NSToolbar", "NSNav", "NSOutlineView", "Apple", "com.apple",
                        "WebKit", "NSStatusItem", "NSScroll", "MSApp", "SU"]
        if prefixes.contains(where: { key.hasPrefix($0) }) { return true }
        // This Mac's identity in the face records (two Macs must never share it), where its models
        // are, its counters and its own history.
        let own: Set<String> = ["faces.origin", "faces.models", "faces.database", "ingest.shotSeq", "ingest.runSeq", "ingest.history",
                                "metadataTemplateFrame", "settingsHelpShown", "comm.history"]
        return own.contains(key) || key.lowercased().contains("recent")
    }

    static func group(_ key: String) -> String {
        let k = key.lowercased()
        if k.hasPrefix("ingest") { return "Ingest" }
        if k.hasPrefix("goodbye") { return "Goodbye Drill" }
        if k.hasPrefix("faces") { return "Faces" }
        if k.hasPrefix("metadata") || k.hasPrefix("meta") { return "Metadata" }
        if k.hasPrefix("fileinfo") { return "File Info" }
        if k.hasPrefix("rename") || k.hasPrefix("findreplace") { return "Rename" }
        if k.hasPrefix("cs") || k.hasPrefix("sheet") || k.hasPrefix("thumb") || k.hasPrefix("photo") { return "Contact Sheet" }
        if k.contains("ftp") { return "FTP" }
        if k.hasPrefix("elvis") { return "Elvis" }
        return "Other settings"
    }

    enum Status: String { case new, same, different }

    /// Settings in an import compared with this Mac's.
    static func compare(local: [String: Any], imported: [String: Any]) -> [(key: String, status: Status)] {
        return imported.keys.filter { !excluded($0) }.sorted().map { k in
            guard let l = local[k] else { return (k, .new) }
            return (k, (l as AnyObject).isEqual(imported[k]) ? .same : .different)
        }
    }

    /// The settings to export.
    static func exportable(_ all: [String: Any]) -> [String: Any] {
        return all.filter { !excluded($0.key) }
    }

    /// A short text for a setting's value (the import window shows mine against the imported one).
    static func describe(_ v: Any?) -> String {
        guard let v = v else { return "(not set)" }
        var s: String
        switch v {
        case let x as String: s = x
        case let x as NSNumber: s = x.stringValue
        case let x as [Any]: s = "\(x.count) item\(x.count == 1 ? "" : "s")"
        case let x as [String: Any]: s = "\(x.count) value\(x.count == 1 ? "" : "s")"
        case let x as Data: s = "\(x.count) bytes"
        default: s = "\(v)"
        }
        s = s.replacingOccurrences(of: "\n", with: " ")
        return s.count > 60 ? String(s.prefix(57)) + "..." : s
    }

    /// "Bob" -> "Bob (imported)", "Bob (imported 2)"... not in `taken`.
    static func importedName(_ n: String, taken: Set<String>) -> String {
        var c = n + " (imported)", i = 2
        while taken.contains(c.lowercased()) { c = n + " (imported \(i))"; i += 1 }
        return c
    }
}
