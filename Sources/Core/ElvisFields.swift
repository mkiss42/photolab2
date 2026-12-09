// ElvisFields.swift
// 1.0.0-alpha.134: Elvis's field definitions (names, categories, editable, multivalue, fileFields...).
// Elvis serves them only on an admin page, so they are imported by hand (Settings > Elvis): either that page
// saved as HTML, or the JSON the lab's assetinfo converter makes from it. They are kept on this Mac only
// (they name the lab's own fields: never in the public repository) and travel with Export PhotoLab Data.
// PhotoLab will not log in to Elvis without them: later releases decide from `fileFields` which metadata
// writes Elvis would embed into an original (and so fetch an archived one back from tape).

import Foundation

struct ElvisField: Codable, Equatable {
    var name: String
    var category: String
    var description: String
    var editable: Bool
    var multivalue: Bool
    var datatype: String
    /// Elvis embeds this field into the original file (and reads it from there).
    var fileFields: Bool
    var predefined: [String]
    /// alpha.136: the file tags Elvis maps the field to (ExifTool names, "XMP-dc:Description"...): File Info
    /// fills its {variables} from them. nil in definitions imported before alpha.136 (import them again).
    var tags: [String]?
}

enum ElvisFields {
    /// Fields every Elvis has: a file without them is not a field-definitions file.
    static let required = ["assetPath", "filename", "folderPath"]

    /// HTML (the admin page) or JSON (the converter's file), whichever `data` is.
    static func parse(_ data: Data) -> [ElvisField]? {
        let head = String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let list = head.hasPrefix("{") ? parseJSON(data) : parseHTML(data)
        guard let l = list, !l.isEmpty else { return nil }
        let names = Set(l.map { $0.name })
        return required.allSatisfy({ names.contains($0) }) ? l : nil
    }

    // MARK: JSON (assetinfo_convert.py: {"field": {"Description", "editable", "fileFields": [...], ...}})

    static func parseJSON(_ data: Data) -> [ElvisField]? {
        guard let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        // JSONSerialization forgets the order; the file's own order (the admin page's) is found in its text.
        let text = String(decoding: data, as: UTF8.self)
        func position(_ k: String) -> Int {
            guard let r = text.range(of: ElvisClient.quoted(k) + ":") ?? text.range(of: ElvisClient.quoted(k) + " :") else { return Int.max }
            return text.distance(from: text.startIndex, to: r.lowerBound)
        }
        var out: [(Int, ElvisField)] = []
        for (k, v) in d {
            guard let e = v as? [String: Any] else { continue }
            out.append((position(k), field(k, e)))
        }
        return out.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.name < $1.1.name }.map { $0.1 }
    }

    private static func flag(_ x: Any?) -> Bool {
        if let b = x as? Bool { return b }
        if let n = x as? NSNumber { return n.intValue != 0 }
        if let s = x as? String { return s.lowercased() == "true" }
        return false
    }

    private static func field(_ name: String, _ e: [String: Any]) -> ElvisField {
        let ff = e["fileFields"]
        let hasFF = (ff as? [Any]).map { !$0.isEmpty } ?? (ff as? String).map { !$0.isEmpty } ?? false
        let tags: [String] = (ff as? [Any])?.map { "\($0)" } ?? (ff as? String).map { [$0] } ?? []
        return ElvisField(name: name,
                          category: e["fieldCategory"] as? String ?? "",
                          description: (e["Description"] as? String) ?? (e["description"] as? String) ?? "",
                          editable: flag(e["editable"]),
                          multivalue: flag(e["multivalue"]),
                          datatype: e["datatype"] as? String ?? "",
                          fileFields: hasFF,
                          predefined: (e["predefinedValues"] as? [Any])?.map { "\($0)" } ?? [],
                          tags: tags)
    }

    // MARK: HTML (the admin page: one table; section rows <td colspan="4"><h2>; field rows of four cells)

    static func parseHTML(_ data: Data) -> [ElvisField]? {
        #if os(macOS)
        guard let doc = try? XMLDocument(data: data, options: [.documentTidyHTML]) else { return nil }
        // (tidied HTML may carry a namespace: match by local name)
        var rows = (try? doc.nodes(forXPath: "//tr")) ?? []
        if rows.isEmpty { rows = (try? doc.nodes(forXPath: "//*[local-name()='tr']")) ?? [] }
        func tag(_ n: XMLNode) -> String { return (n.localName ?? n.name ?? "").lowercased() }
        var out: [ElvisField] = []
        var section = ""
        for row in rows {
            let cells = (row.children ?? []).compactMap { $0 as? XMLElement }.filter { tag($0) == "td" }
            if let c = cells.first, c.attribute(forName: "colspan")?.stringValue == "4" {
                if let h = ((try? c.nodes(forXPath: ".//*[local-name()='h2']")) ?? []).first {
                    section = (h.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                continue
            }
            if cells.count < 4 { continue }
            let name = (cells[0].stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { continue }
            var e: [String: Any] = ["fieldCategory": section]
            // Description cell: free text, then "<strong>predefinedValues</strong>(onlyFromList=true)" and
            // "<strong>fileFields</strong>" each followed by one value per line (<br/> between them).
            var desc = ""
            var listKey: String? = nil
            var lists: [String: [String]] = [:]
            for n in cells[1].children ?? [] {
                if let el = n as? XMLElement {
                    let tg = tag(el)
                    let t = (el.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if tg == "br" { continue }
                    if tg == "strong" && (t == "predefinedValues" || t == "fileFields") {
                        listKey = t
                        lists[t] = lists[t] ?? []
                        continue
                    }
                    listKey = nil
                    desc += " " + t
                    continue
                }
                let s = n.stringValue ?? ""
                guard let k = listKey else { desc += s; continue }
                var rest = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if rest.hasPrefix("("), let close = rest.firstIndex(of: ")") {
                    let inner = rest[rest.index(after: rest.startIndex)..<close]
                    let kv = inner.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    if kv.count == 2 { e[kv[0]] = kv[1].lowercased() == "true" }
                    rest = String(rest[rest.index(after: close)...])
                }
                for line in rest.components(separatedBy: .newlines) {
                    let l = line.trimmingCharacters(in: .whitespaces)
                    if !l.isEmpty { lists[k, default: []].append(l) }
                }
            }
            e["Description"] = desc.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            if let p = lists["predefinedValues"], !p.isEmpty { e["predefinedValues"] = p }
            if let f = lists["fileFields"], !f.isEmpty { e["fileFields"] = f }
            // Settings cells: "<strong>editable</strong>=true" pairs.
            for c in cells[2...3] {
                for s in (try? c.nodes(forXPath: ".//*[local-name()='strong']")) ?? [] {
                    let key = (s.stringValue ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "= \t\n\r"))
                    if key.isEmpty { continue }
                    var v = (s.nextSibling?.kind == .text ? s.nextSibling?.stringValue : nil) ?? ""
                    v = v.trimmingCharacters(in: .whitespacesAndNewlines)
                    while v.hasPrefix("=") { v.removeFirst() }
                    v = v.trimmingCharacters(in: .whitespacesAndNewlines)
                    let low = v.lowercased()
                    if low == "true" { e[key] = true } else if low == "false" { e[key] = false } else { e[key] = v }
                }
            }
            out.append(field(name, e))
        }
        return out
        #else
        return nil
        #endif
    }

    // MARK: Kept on this Mac

    static func encode(_ list: [ElvisField]) -> Data? { return try? JSONEncoder().encode(list) }
    static func decode(_ d: Data?) -> [ElvisField] {
        guard let d = d, let l = try? JSONDecoder().decode([ElvisField].self, from: d) else { return [] }
        return l
    }
}
