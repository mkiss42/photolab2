// FindReplace.swift
// 0.18: Find & Replace over a selection or a whole folder (optionally with its subfolders), in file names
// or in picture metadata (caption, headline, keywords ...). This file only works out the changes for the
// preview; renaming is FileOperations.renameBatch, metadata is FileOperations.writeMetadata (both checked,
// both one Undo). Pure Foundation, tested on Linux.
// alpha.127 (user): several steps in order (a recipe) - each picture is read once, every step runs in
// memory, and it is written once, only when the end result differs. A step can be a regular expression
// (off by default). Recipes: a few built-in ones (read-only) and the user's own, kept per Mac and taken
// along by Export PhotoLab Data. Lists (keywords...) are split again after every step, so a step that
// makes new keywords hands them to the next step one by one.

import Foundation

enum FindReplaceTarget: Int {
    case names = 0, metadata
}

/// One step: find this, put that in its place.
struct FindReplaceStep: Equatable {
    var find = ""
    var replaceWith = ""
    /// A regular expression ($1... in the replacement); off = plain text.
    var regex = false
    var caseSensitive = false

    init(find: String = "", replaceWith: String = "", regex: Bool = false, caseSensitive: Bool = false) {
        self.find = find
        self.replaceWith = replaceWith
        self.regex = regex
        self.caseSensitive = caseSensitive
    }

    /// nil = fine; otherwise why the step can't run (a regular expression that doesn't parse).
    /// alpha.165: variables in it are checked as a plain word (their values are taken literally).
    var problem: String? {
        guard regex, !find.isEmpty else { return nil }
        let pattern = hasVariables ? FindReplaceVars.sample(find) : find
        do { _ = try NSRegularExpression(pattern: pattern, options: []) } catch { return "the regular expression \u{201C}\(find)\u{201D} is not valid" }
        return nil
    }

    /// alpha.165 (user): {variables} in Find or Replace, worked out for each file.
    var hasVariables: Bool { return MetaTemplate.hasToken(find) || MetaTemplate.hasToken(replaceWith) }

    var dictionary: [String: Any] {
        return ["find": find, "replace": replaceWith, "regex": regex, "case": caseSensitive]
    }

    init?(dictionary d: [String: Any]) {
        guard let f = d["find"] as? String else { return nil }
        self.init(find: f, replaceWith: d["replace"] as? String ?? "", regex: d["regex"] as? Bool ?? false,
                  caseSensitive: d["case"] as? Bool ?? false)
    }
}

struct FindReplaceQuery {
    var steps: [FindReplaceStep] = []
    /// Metadata: the fields searched (default: all text fields).
    var fields: [MetaField] = MetaField.textFields

    /// The steps that do something (an empty Find is skipped).
    var active: [FindReplaceStep] { return steps.filter { !$0.find.isEmpty } }
    var isEmpty: Bool { return active.isEmpty }

    /// alpha.165: a step has variables, so every file gets its own steps (and its details are read).
    var hasVariables: Bool { return active.contains { $0.hasVariables } }
    /// The texts with variables (to know which details to read).
    var variableTexts: [String] { return active.flatMap { [$0.find, $0.replaceWith] }.filter { MetaTemplate.hasToken($0) } }

    /// The first step that can't run: "Step 2: ...".
    var problem: String? {
        for (i, s) in steps.enumerated() { if let p = s.problem { return "Step \(i + 1): \(p)" } }
        return nil
    }
}

/// alpha.165 (user): variables in the steps. `render(text, wrap)` = the text with one file's variables worked out,
/// each value passed through `wrap` (MetaTemplate.render with that file's details).
typealias FindReplaceRender = (_ text: String, _ wrap: ((String) -> String)?) -> String

enum FindReplaceVars {
    /// A step with one file's values in it. In a regular expression a value is matched literally (a "." in a
    /// name is a dot) and put in literally ("$1" in a caption stays "$1"); typed text keeps its meaning.
    static func step(_ s: FindReplaceStep, _ render: FindReplaceRender) -> FindReplaceStep {
        guard s.hasVariables else { return s }
        var o = s
        if s.regex {
            o.find = render(s.find, { NSRegularExpression.escapedPattern(for: $0) })
            o.replaceWith = render(s.replaceWith, { NSRegularExpression.escapedTemplate(for: $0) })
        } else {
            o.find = render(s.find, nil)
            o.replaceWith = render(s.replaceWith, nil)
        }
        return o
    }

    /// A Find with every known variable as a plain word, for checking a regular expression before any file.
    static func sample(_ text: String) -> String {
        return MetaTemplate().render(text, rec: [:], path: "/a/b", seq: 1, wrap: { _ in "x" })
    }
}

/// The steps made ready once (regular expressions compiled), then run on many texts.
struct FindReplaceRunner {
    private let ops: [(String) -> String]

    /// alpha.165: `render` - one file's variables (nil: the steps as typed). A step whose Find comes out empty
    /// for this file ({suppcat2} with no value) does nothing.
    init(_ q: FindReplaceQuery, render: FindReplaceRender? = nil) {
        var ops: [(String) -> String] = []
        for raw in q.active {
            let s = render.map { FindReplaceVars.step(raw, $0) } ?? raw
            if s.find.isEmpty { continue }
            if s.regex {
                guard let re = try? NSRegularExpression(pattern: s.find, options: s.caseSensitive ? [] : [.caseInsensitive]) else { continue }
                let template = s.replaceWith
                ops.append { t in
                    re.stringByReplacingMatches(in: t, options: [], range: NSRange(location: 0, length: (t as NSString).length), withTemplate: template)
                }
            } else {
                let find = s.find, repl = s.replaceWith
                let opts: String.CompareOptions = s.caseSensitive ? [.literal] : [.literal, .caseInsensitive]
                ops.append { t in t.replacingOccurrences(of: find, with: repl, options: opts) }
            }
        }
        self.ops = ops
    }

    var isEmpty: Bool { return ops.isEmpty }

    /// A text: [as it is, after step 1, after step 2, ...].
    func traceText(_ s: String) -> [String] {
        var out = [s]
        var t = s
        for op in ops { t = op(t); out.append(t) }
        return out
    }

    /// A list (keywords...): each value on its own, the list split again after every step (so a step that
    /// turns "/" into ", " makes new values for the next step), empty values dropped. [as it is, after 1, ...]
    func traceList(_ values: [String]) -> [[String]] {
        var out = [values]
        var v = values
        for op in ops {
            v = v.flatMap { MetaPlan.listValues(op($0)) }
            out.append(v)
        }
        return out
    }

    /// The end result of a text (nil = nothing changed).
    func text(_ s: String) -> String? {
        let t = traceText(s).last ?? s
        return t == s ? nil : t
    }

    /// The end result of a list, each value once (nil = nothing changed). The same values in another
    /// letter case count as one (the first is kept).
    func list(_ values: [String]) -> [String]? {
        let t = traceList(values).last ?? values
        if t == values { return nil }
        return FindReplaceRunner.once(t)
    }

    static func once(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for v in values where !seen.contains(v.lowercased()) { seen.insert(v.lowercased()); out.append(v) }
        return out
    }
}

/// One picture's metadata change for the preview: each field's old and new text, and the text after
/// each step (the preview's "show each step").
struct MetaReplaceItem {
    let image: String
    let change: MetaChange
    let fields: [(field: MetaField, old: String, new: String, trace: [String])]
}

// MARK: - Recipes

/// A named list of steps. Built-in ones can't be changed or deleted (Save As makes an own copy).
struct FindReplaceRecipe: Equatable {
    var name: String
    var steps: [FindReplaceStep]
    var builtIn = false

    init(name: String, steps: [FindReplaceStep], builtIn: Bool = false) {
        self.name = name
        self.steps = steps
        self.builtIn = builtIn
    }
}

enum FindReplaceRecipes {
    /// The user's own recipes (settings; Export PhotoLab Data takes them along, Import lists them one by one).
    static let key = "FindReplace.recipes"

    /// This Mac's own recipes (any thread).
    static var own: [FindReplaceRecipe] {
        get { return decode(UserDefaults.standard.array(forKey: key)) }
        set { UserDefaults.standard.set(encode(newValue), forKey: key) }
    }

    /// alpha.127 (user): a minimal set that makes sense in any job. Built-ins can't know a drive's or a
    /// folder's name: for "Folder path -> keywords", Save As and add a first step that removes the start
    /// of the path (e.g. "/Volumes/Share/Clients/").
    static let builtIn: [FindReplaceRecipe] = [
        FindReplaceRecipe(name: "Folder path \u{2192} keywords", steps: [
            FindReplaceStep(find: "/", replaceWith: ", "),
            // "03.Selects" -> "Selects", "01_RAWs" -> "RAWs" (1-3 digits, so a year like 2026 stays)
            FindReplaceStep(find: "^[0-9]{1,3}[._][ ]*", replaceWith: "", regex: true),
            FindReplaceStep(find: "[ \\t]{2,}", replaceWith: " ", regex: true),
        ], builtIn: true),
        FindReplaceRecipe(name: "Tidy spaces and underscores", steps: [
            FindReplaceStep(find: "[ \\t]{2,}", replaceWith: " ", regex: true),
            FindReplaceStep(find: "_{2,}", replaceWith: "_", regex: true),
            FindReplaceStep(find: "[ \\t]+([,;])", replaceWith: "$1", regex: true),
            FindReplaceStep(find: "^[ \\t]+|[ \\t]+$", replaceWith: "", regex: true),
        ], builtIn: true),
    ]

    static func decode(_ raw: Any?) -> [FindReplaceRecipe] {
        guard let arr = raw as? [[String: Any]] else { return [] }
        var out: [FindReplaceRecipe] = []
        for d in arr {
            guard let n = d["name"] as? String, let s = d["steps"] as? [[String: Any]] else { continue }
            let name = n.trimmingCharacters(in: .whitespaces)
            if name.isEmpty || out.contains(where: { $0.name == name }) || builtIn.contains(where: { $0.name == name }) { continue }
            out.append(FindReplaceRecipe(name: name, steps: s.compactMap { FindReplaceStep(dictionary: $0) }))
        }
        return out
    }

    static func encode(_ recipes: [FindReplaceRecipe]) -> [[String: Any]] {
        return recipes.filter { !$0.builtIn }.map { ["name": $0.name, "steps": $0.steps.map { $0.dictionary }] }
    }

    static func encodeSteps(_ steps: [FindReplaceStep]) -> [[String: Any]] { return steps.map { $0.dictionary } }
    static func decodeSteps(_ raw: Any?) -> [FindReplaceStep] {
        return (raw as? [[String: Any]] ?? []).compactMap { FindReplaceStep(dictionary: $0) }
    }

    /// A name not yet used by a built-in or an own recipe: "X", "X 2", ...
    static func uniqueName(_ base: String, in own: [FindReplaceRecipe]) -> String {
        let taken = Set((own + builtIn).map { $0.name.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        var i = 2
        while taken.contains("\(base) \(i)".lowercased()) { i += 1 }
        return "\(base) \(i)"
    }

    /// Import PhotoLab Data: a recipe from another Mac, replacing the one of its name or beside it under a
    /// new name ("X (imported)"). Returns the new list.
    static func merge(_ r: FindReplaceRecipe, into own: [FindReplaceRecipe], keepBoth: Bool) -> [FindReplaceRecipe] {
        var list = own
        if let i = list.firstIndex(where: { $0.name == r.name }) {
            if keepBoth {
                let taken = Set((list + builtIn).map { $0.name.lowercased() })
                list.append(FindReplaceRecipe(name: DataTransfer.importedName(r.name, taken: taken), steps: r.steps))
            } else {
                list[i] = FindReplaceRecipe(name: r.name, steps: r.steps)
            }
        } else {
            list.append(FindReplaceRecipe(name: r.name, steps: r.steps))
        }
        return list
    }

    /// A short text for the import window: "3 steps: / -> , ; ..."
    static func describe(_ steps: [FindReplaceStep]) -> String {
        let parts = steps.map { s in (s.regex ? "re:" : "") + s.find + " \u{2192} " + (s.replaceWith.isEmpty ? "\u{2205}" : s.replaceWith) }
        return "\(steps.count) step\(steps.count == 1 ? "" : "s"): " + parts.joined(separator: "; ")
    }
}

enum FindReplace {
    /// A name's part the steps change (not the extension; folders have none), and the extension.
    static func nameParts(_ name: String, isFolder: Bool) -> (base: String, ext: String) {
        let extLen = isFolder ? 0 : Paths.fileExtension(name).count
        if extLen == 0 { return (name, "") }
        return (String(name.dropLast(extLen + 1)), String(name.suffix(extLen)))
    }

    /// The names plan: every item whose NAME (not extension) the steps change. Uses the batch-rename
    /// checks (valid names, no clash in the folder). Items the steps don't change are left out.
    static func namesPlan(paths: [String], isFolder: (String) -> Bool, query: FindReplaceQuery,
                          existing: (String) -> [String]) -> RenamePlan {
        return namesPlan(groups: paths.map { [$0] }, isFolder: isFolder, query: query, existing: existing)
    }

    /// alpha.131: groups (owner first, PictureGroups) - the steps change the owner's name and every member
    /// follows it, so a RAW, its JPG and its sidecar keep one name.
    /// alpha.165: `render(path)` - that file's variables, when the steps have any.
    static func namesPlan(groups: [[String]], isFolder: (String) -> Bool, query: FindReplaceQuery,
                          existing: (String) -> [String], render: ((String) -> FindReplaceRender)? = nil) -> RenamePlan {
        let runner = FindReplaceRunner(query)
        var rule = RenameRule()
        rule.mode = .replace
        if let r = render, query.hasVariables {
            rule.transformPath = { base, path in FindReplaceRunner(query, render: r(path)).traceText(base).last ?? base }
        } else {
            rule.transform = { base in runner.traceText(base).last ?? base }
        }
        let hits = groups.filter { g in
            guard let p = g.first else { return false }
            let n = Paths.lastComponent(p)
            return rule.apply(to: n, index: 0, isFolder: isFolder(p), path: p) != n
        }
        return RenamePlan.make(groups: hits, isFolder: isFolder, rule: rule, existing: existing)
    }

    /// The metadata changes: for each picture, every chosen field the steps change. Pictures whose end
    /// result is the same as now are left out (no write).
    /// `records` = each picture's current metadata (ExifTool record of its current set), by picture path.
    /// alpha.165: `render(path, rec)` - that picture's variables, when the steps have any.
    static func metadataPlan(records: [String: [String: Any]], order: [String], query: FindReplaceQuery,
                             render: ((String, [String: Any]) -> FindReplaceRender)? = nil) -> [MetaReplaceItem] {
        var out: [MetaReplaceItem] = []
        let shared = FindReplaceRunner(query)
        guard !query.isEmpty else { return out }
        for img in order {
            guard let rec = records[img] else { continue }
            let runner = (render != nil && query.hasVariables) ? FindReplaceRunner(query, render: render!(img, rec)) : shared
            var c = MetaChange()
            var fs: [(field: MetaField, old: String, new: String, trace: [String])] = []
            for f in query.fields {
                let old = MetaPlan.current(f, in: rec)
                if old.isEmpty { continue }
                var replaced: String? = nil
                var trace: [String] = []
                if f.isList {
                    // Each keyword / photographer on its own, so the separators are never touched.
                    let vals = MetaPlan.listValues(old)
                    let tr = runner.traceList(vals)
                    trace = tr.map { $0.joined(separator: ", ") }
                    if let nv = runner.list(vals) { replaced = nv.joined(separator: ", ") }
                } else {
                    trace = runner.traceText(old)
                    replaced = runner.text(old)
                }
                if let new = replaced, new != old {
                    c.set[f] = new
                    fs.append((f, old, new, trace))
                }
            }
            if !c.isEmpty { out.append(MetaReplaceItem(image: img, change: c, fields: fs)) }
        }
        return out
    }

    /// Files to look at: the selection, or every item of the folder (and its subfolders). Hidden items,
    /// packages' insides and symbolic links are never included. `list(dir)` returns (name, isFolder).
    static func collect(folder: String, subfolders: Bool, includeFolders: Bool, limit: Int = 200_000,
                        list: (String) -> [(name: String, isFolder: Bool)]) -> (paths: [String], truncated: Bool) {
        var out: [String] = []
        var queue = [folder]
        while let dir = queue.first {
            queue.removeFirst()
            for (n, isDir) in list(dir).sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                if n.hasPrefix(".") { continue }
                let p = Paths.join(dir, n)
                if isDir {
                    if includeFolders { out.append(p) }
                    if subfolders { queue.append(p) }
                } else {
                    out.append(p)
                }
                if out.count >= limit { return (out, true) }
            }
        }
        return (out, false)
    }
}
