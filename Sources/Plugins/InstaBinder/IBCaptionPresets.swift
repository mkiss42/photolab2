// IBCaptionPresets.swift - alpha.165 (user): caption presets. Anyone picks one by its name in the dropdown above
// the Global Caption; behind the name a preset is a start text with variables ({filename}...) and then steps,
// each a Find and Replace in turn (as PhotoLab's Find and Replace recipes): Find and Replace with may hold
// variables too, and a step can be a regular expression (with Match case). Every page works the steps out for
// itself (PhotoLab's host.template.render with "steps"). A few presets come with InstaBinder (read-only;
// Duplicate to change one); the lab's own are kept by PhotoLab (host.lab.shared.*), the same on every Mac of the
// lab network, and carried by Export PhotoLab Data. A binder keeps a copy of the preset it uses (it opens the
// same on a Mac that never had that preset).

import AppKit

/// One step: find this (variables allowed), put that in its place. JSON as PhotoLab's FindReplaceStep.
struct IBCaptionStep: Equatable {
    var find = ""
    var replace = ""
    var regex = false
    var caseSensitive = false

    init(find: String = "", replace: String = "", regex: Bool = false, caseSensitive: Bool = false) {
        self.find = find; self.replace = replace; self.regex = regex; self.caseSensitive = caseSensitive
    }

    init?(json d: [String: Any]) {
        guard let f = d["find"] as? String else { return nil }
        self.init(find: f, replace: d["replace"] as? String ?? "", regex: ibBool(d["regex"], false), caseSensitive: ibBool(d["case"], false))
    }

    var json: [String: Any] { return ["find": find, "replace": replace, "regex": regex, "case": caseSensitive] }

    /// Why it can't run (a regular expression that doesn't parse, its variables taken as plain words).
    var problem: String? {
        guard regex, !find.isEmpty else { return nil }
        let sample = IBCaptionStep.blankVariables(find)
        if (try? NSRegularExpression(pattern: sample, options: [])) == nil { return "the regular expression \u{201C}\(find)\u{201D} is not valid" }
        return nil
    }

    /// {variables} as "x" (for checking a regular expression before any page). {3}, {2,5} stay (they are counts).
    static func blankVariables(_ s: String) -> String {
        guard let re = try? NSRegularExpression(pattern: "\\{[^{}0-9,][^{}]*\\}", options: []) else { return s }
        return re.stringByReplacingMatches(in: s, options: [], range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "x")
    }

    static func decode(_ v: Any?) -> [IBCaptionStep] { return (v as? [[String: Any]] ?? []).compactMap { IBCaptionStep(json: $0) } }
    static func encode(_ s: [IBCaptionStep]) -> [[String: Any]] { return s.map { $0.json } }
}

struct IBCaptionPreset: Equatable {
    var id: String
    var name: String
    var start: String
    var steps: [IBCaptionStep]
    var builtIn = false

    var json: [String: Any] { return ["name": name, "start": start, "steps": IBCaptionStep.encode(steps)] }

    init(id: String, name: String, start: String, steps: [IBCaptionStep] = [], builtIn: Bool = false) {
        self.id = id; self.name = name; self.start = start; self.steps = steps; self.builtIn = builtIn
    }

    init?(id: String, json j: [String: Any]) {
        guard let n = j["name"] as? String, !n.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        self.init(id: id, name: n, start: j["start"] as? String ?? "", steps: IBCaptionStep.decode(j["steps"]))
    }

    /// "{filename}, then 3 steps"
    var summary: String {
        let s = start.replacingOccurrences(of: "\n", with: " \u{21B5} ")
        return steps.isEmpty ? s : "\(s)  \u{2192} \(steps.count) step\(steps.count == 1 ? "" : "s")"
    }
}

enum IBCaptionPresets {
    static let collection = "instabinder.captions"

    /// alpha.165 (user): the ones InstaBinder comes with. The lab's names start with the date (20261204_...), and
    /// files that came from Elvis may end with Elvis's asset id (22 letters and digits, mixed case).
    static let builtIn: [IBCaptionPreset] = [
        IBCaptionPreset(id: "builtin.filename", name: "File Name", start: "{filename}", builtIn: true),
        IBCaptionPreset(id: "builtin.filenamebase", name: "File Name without extension", start: "{filenamebase}", builtIn: true),
        IBCaptionPreset(id: "builtin.nodatesort", name: "File Name Without Datesort and Elvis ID", start: "{filenamebase}", steps: [
            // a leading date: 20261204_ or 2026-12-04_ (and the separators after it)
            IBCaptionStep(find: "^(19|20)[0-9]{2}-?[01][0-9]-?[0-3][0-9][ _-]*", replace: "", regex: true),
            // a trailing Elvis id: 22 letters and digits with a capital, a small letter and a digit, after _ - or a space
            IBCaptionStep(find: "[ _-]+(?=[A-Za-z0-9]{22}$)(?=[A-Za-z0-9]*[0-9])(?=[A-Za-z0-9]*[a-z])(?=[A-Za-z0-9]*[A-Z])[A-Za-z0-9]{22}$",
                          replace: "", regex: true, caseSensitive: true),
            // what is left at either end: separators
            IBCaptionStep(find: "^[ _-]+|[ _-]+$", replace: "", regex: true),
        ], builtIn: true),
    ]

    /// The lab's own presets as PhotoLab holds them (deleted ones left out), sorted by name. Off the main thread.
    static func fetchOwn() -> [IBCaptionPreset]? {
        guard let r = PluginKit.shared.callAndWait("host.lab.shared.get", ["collection": collection], timeout: 10).result else { return nil }
        return own(from: r["records"])
    }

    static func own(from raw: Any?) -> [IBCaptionPreset] {
        var out: [IBCaptionPreset] = []
        for rec in raw as? [[String: Any]] ?? [] {
            guard let id = rec["id"] as? String, !ibBool(rec["deleted"], false), let js = rec["json"] as? String,
                  let d = js.data(using: .utf8), let j = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any],
                  let p = IBCaptionPreset(id: id, json: j) else { continue }
            out.append(p)
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Kept (or deleted: nil) through PhotoLab, which tells the other Macs. Off the main thread. nil = done.
    static func put(_ p: IBCaptionPreset?, id: String) -> String? {
        var params: [String: Any] = ["collection": collection, "id": id]
        if let p = p {
            guard let d = try? JSONSerialization.data(withJSONObject: p.json, options: [.sortedKeys]),
                  let s = String(data: d, encoding: .utf8) else { return "the preset could not be written as text" }
            params["json"] = s
        }
        let r = PluginKit.shared.callAndWait("host.lab.shared.put", params, timeout: 10)
        return r.result == nil ? (r.message ?? "PhotoLab did not answer") : nil
    }

    /// A name not used yet: "X", "X 2", ...
    static func uniqueName(_ base: String, taken: [String]) -> String {
        let t = Set(taken.map { $0.lowercased() })
        if !t.contains(base.lowercased()) { return base }
        var i = 2
        while t.contains("\(base) \(i)".lowercased()) { i += 1 }
        return "\(base) \(i)"
    }
}
