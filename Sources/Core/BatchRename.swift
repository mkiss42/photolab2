// BatchRename.swift
// Batch rename rules and the checked plan (old name -> new name) shown in the live preview.
// Pure Foundation, tested on Linux. Renaming itself happens in FileOperations.renameBatch.

import Foundation

enum RenameMode: Int {
    case replace = 0, addText, format, changeCase, variables
    static let titles = ["Replace Text", "Add Text", "Format (name + number)", "Change Case", "Variables ({datesort}_{seqn}...)"]
}

enum CaseChange: Int {
    case lower = 0, upper, title
    static let titles = ["lowercase", "UPPERCASE", "Title Case"]
}

enum ExtensionCase: Int {
    case keep = 0, lower, upper
    static let titles = ["Keep extension as it is", "Extension lowercase", "Extension UPPERCASE"]
}

struct RenameRule {
    var mode = RenameMode.replace
    // Replace
    var find = ""
    var replaceWith = ""
    var caseSensitive = false
    // Add text
    var addText = ""
    var addAtStart = false
    // Format
    var baseName = ""
    var startAt = 1
    var digits = 3
    var separator = "_"
    var numberFirst = false
    // Change case
    var caseChange = CaseChange.lower
    // Extension (all modes)
    var extensionCase = ExtensionCase.keep
    // PhotoLab: variables - the new name (without extension) worked out for each file
    // (path, index in the batch) -> name; nil = not known yet (the name stays).
    var template = ""
    var render: ((String, Int) -> String?)? = nil
    // alpha.127: Find and Replace's steps (a recipe) for the name part; when set, Replace uses it instead of find.
    var transform: ((String) -> String)? = nil
    // alpha.165: the same with the file's path (steps with variables, worked out per file).
    var transformPath: ((String, String) -> String)? = nil
    // alpha.165 (user): variables in every mode's text (Find, Replace with, Text, Name) - (text, path, index in
    // the batch) -> the text for that file; nil = not known yet (the name stays as it is for now).
    var vars: ((String, String, Int) -> String?)? = nil

    /// A rendered text that goes into a name: no "/" or ":", no new lines.
    static func nameSafe(_ s: String) -> String {
        let n = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return n.components(separatedBy: .newlines).joined(separator: " ")
    }

    /// New name for `name`, the `index`-th item (0-based) of the batch. The extension is kept apart
    /// (folders have none), so rules change the name part only.
    func apply(to name: String, index: Int, isFolder: Bool, path: String = "") -> String {
        // The extension as written in the name (fileExtension gives it lowercased).
        let extLen = isFolder ? 0 : Paths.fileExtension(name).count
        let ext = extLen == 0 ? "" : String(name.suffix(extLen))
        var base = isFolder || ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        // alpha.165: a field's variables for this file (nil while the files' details are still being read).
        func v(_ text: String) -> String? {
            guard MetaTemplate.hasToken(text), let r = vars else { return text }
            return r(text, path, index).map(RenameRule.nameSafe)
        }
        switch mode {
        case .replace:
            if let t = transformPath {
                base = t(base, path)
            } else if let t = transform {
                base = t(base)
            } else if !find.isEmpty {
                guard let f = v(find), let rw = v(replaceWith) else { return name }
                if !f.isEmpty {
                    base = base.replacingOccurrences(of: f, with: rw, options: caseSensitive ? [] : [.caseInsensitive])
                }
            }
        case .addText:
            guard let a = v(addText) else { return name }
            base = addAtStart ? a + base : base + a
        case .format:
            var n = String(startAt + index)
            if n.count < digits { n = String(repeating: "0", count: digits - n.count) + n }
            guard let bn = v(baseName) else { return name }
            let b = bn.isEmpty ? base : bn
            base = numberFirst ? n + separator + b : b + separator + n
        case .variables:
            if !template.isEmpty, let r = render?(path, index) {
                // A name can't hold "/" or ":" (PhotoLab 1's sanitize_component); new lines go too.
                var n = r.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                n = n.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                while n.hasPrefix(".") { n.removeFirst() }
                if !n.isEmpty { base = n }
            }
        case .changeCase:
            switch caseChange {
            case .lower: base = base.lowercased()
            case .upper: base = base.uppercased()
            case .title: base = base.capitalized
            }
        }
        if ext.isEmpty { return base }
        let e: String
        switch extensionCase {
        case .keep: e = ext
        case .lower: e = ext.lowercased()
        case .upper: e = ext.uppercased()
        }
        return base + "." + e
    }
}

struct RenamePlanItem {
    let path: String
    let oldName: String
    let newName: String
    /// nil = fine; otherwise why this item can't be renamed.
    var problem: String?
    var unchanged: Bool { return oldName == newName }
}

struct RenamePlan {
    var items: [RenamePlanItem] = []
    var problems: Int { return items.filter { $0.problem != nil }.count }
    var changes: Int { return items.filter { !$0.unchanged && $0.problem == nil }.count }
    var canRun: Bool { return problems == 0 && changes > 0 }

    /// Check every new name: valid, not the same as another new name in the folder, and not the name
    /// of a file that isn't part of the batch. Names are compared ignoring case (macOS volumes usually
    /// are case-insensitive). `existing` gives the names already in a folder.
    static func make(paths: [String], isFolder: (String) -> Bool, rule: RenameRule,
                     existing: (String) -> [String]) -> RenamePlan {
        return make(groups: paths.map { [$0] }, isFolder: isFolder, rule: rule, existing: existing)
    }

    /// alpha.131: groups (PictureGroups.operationGroups, owner first) - the rule names the owner (one number
    /// per group), every other member takes the owner's new base name and keeps the rest of its own name.
    static func make(groups: [[String]], isFolder: (String) -> Bool, rule: RenameRule,
                     existing: (String) -> [String]) -> RenamePlan {
        var plan = RenamePlan()
        for (i, g) in groups.enumerated() {
            guard let p = g.first else { continue }
            let old = Paths.lastComponent(p)
            let new = rule.apply(to: old, index: i, isFolder: isFolder(p), path: p)
            plan.items.append(RenamePlanItem(path: p, oldName: old, newName: new, problem: nil))
            if g.count < 2 { continue }
            let ext = Paths.fileExtension(new)
            let newBase = ext.isEmpty ? new : String(new.dropLast(ext.count + 1))
            for m in g.dropFirst() {
                let mo = Paths.lastComponent(m)
                var mn = new == old ? mo : PictureGroups.newName(mo, newBase: newBase)
                // The extension's case as the rule says (each member's own extension).
                let me = Paths.fileExtension(mn).count
                if me > 0 && rule.extensionCase != .keep {
                    let e = String(mn.suffix(me))
                    mn = String(mn.dropLast(me)) + (rule.extensionCase == .lower ? e.lowercased() : e.uppercased())
                }
                plan.items.append(RenamePlanItem(path: m, oldName: mo, newName: mn, problem: nil))
            }
        }
        // Per folder: names leaving (the batch's old names) and names arriving.
        var byDir: [String: [Int]] = [:]
        for (i, it) in plan.items.enumerated() { byDir[Paths.parent(it.path), default: []].append(i) }
        for (dir, idx) in byDir {
            let leaving = Set(idx.map { plan.items[$0].oldName.lowercased() })
            let others = Set(existing(dir).map { $0.lowercased() }).subtracting(leaving)
            var seen: [String: Int] = [:]
            for i in idx {
                let n = plan.items[i].newName
                if let why = FileOperations.nameProblem(n) {
                    plan.items[i].problem = why
                    continue
                }
                let key = n.lowercased()
                if let j = seen[key] {
                    plan.items[i].problem = "same new name as \"\(plan.items[j].oldName)\""
                    if plan.items[j].problem == nil { plan.items[j].problem = "same new name as \"\(plan.items[i].oldName)\"" }
                    continue
                }
                seen[key] = i
                if !plan.items[i].unchanged && others.contains(key) {
                    plan.items[i].problem = "\"\(n)\" already exists in this folder"
                }
            }
        }
        return plan
    }
}
