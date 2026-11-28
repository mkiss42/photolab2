// TemplateVars.swift  (PhotoLab P19)
// What the metadata windows, Batch Rename and Ingest share for variables:
//   TemplateSnapshot - the Metadata Template (Cmd-I) or a named preset, as saved.
//   TemplateReads    - the camera and capture details the variables need, read only when a value has one.
//   VariablesMenu    - Photo Mechanic's "Variables" button: a menu that types a variable where the cursor is.

import AppKit

struct TemplateSnapshot {
    var values: [MetaField: String] = [:]
    var ticked = Set<MetaField>()
    var modes: [MetaField: MetaTemplate.Mode] = [:]
    var rating = 0          // the template's rating menu: 0 leave, 1 none, 2... stars
    var seq = 1

    /// nil: the Metadata Template as it is now; else the preset of that name.
    static func load(preset: String?) -> TemplateSnapshot {
        var t = TemplateSnapshot()
        let d = UserDefaults.standard
        if let name = preset {
            guard let p = (d.dictionary(forKey: "metadataPresets") ?? [:])[name] as? [String: Any] else { return t }
            for (k, v) in p["values"] as? [String: String] ?? [:] { if let f = MetaField(rawValue: k) { t.values[f] = v } }
            for k in p["ticked"] as? [String] ?? [] { if let f = MetaField(rawValue: k) { t.ticked.insert(f) } }
            for (k, v) in p["modes"] as? [String: String] ?? [:] {
                if let f = MetaField(rawValue: k), let m = MetaTemplate.Mode(rawValue: v) { t.modes[f] = m }
            }
            t.rating = p["rating"] as? Int ?? 0
            t.seq = p["seq"] as? Int ?? 1
            return t
        }
        let saved = Prefs.metadataTemplate
        for (k, v) in saved.values { if let f = MetaField(rawValue: k) { t.values[f] = v } }
        for k in saved.ticked { if let f = MetaField(rawValue: k) { t.ticked.insert(f) } }
        for (k, v) in d.dictionary(forKey: "metadataTemplateModes") as? [String: String] ?? [:] {
            if let f = MetaField(rawValue: k), let m = MetaTemplate.Mode(rawValue: v) { t.modes[f] = m }
        }
        if saved.addKeywords && t.modes[.keywords] == nil { t.modes[.keywords] = .append }
        t.rating = saved.rating
        t.seq = d.object(forKey: "metadataTemplateSeq") as? Int ?? 1
        return t
    }

    static var presetNames: [String] {
        return (UserDefaults.standard.dictionary(forKey: "metadataPresets") ?? [:]).keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The change for one picture: ticked fields joined with its values, variables worked out.
    func change(for path: String, rec: [String: Any], seq: Int, template: MetaTemplate) -> (MetaChange, String?) {
        var c = MetaChange()
        if rating >= 1 { c.rating = rating - 1 }
        var problem: String? = nil
        for f in MetaField.all where ticked.contains(f) {
            guard let out = template.value(f, template: values[f] ?? "", mode: modes[f] ?? .replace, rec: rec, path: path, seq: seq) else { continue }
            if problem == nil, let p = f.problem(out) { problem = Paths.lastComponent(path) + ": " + p }
            c.set[f] = out
        }
        return (c, problem)
    }

    var template: MetaTemplate {
        var m = MetaTemplate(typed: values.filter { !$0.value.isEmpty }, now: Date())
        m.colorNames = Prefs.colorClassNames
        return m
    }

    var texts: [String] { return Array(values.values) }
}

enum TemplateReads {
    /// `rec` plus the camera / capture tags the variables in `texts` need, read from the picture itself
    /// (one ExifTool request; nothing when no value has a variable). Off the main thread.
    static func withExtras(_ rec: [String: Any], image: String, texts: [String]) -> [String: Any] {
        let tags = MetaTemplate.extraTags(texts)
        guard !tags.isEmpty, let tool = App.ops.metadataTool else { return rec }
        var out = rec
        for (k, v) in tool.read(tags, files: [image])[image] ?? [:] where out[k] == nil { out[k] = v }
        return out
    }

    /// Several pictures: their metadata values (the current set: sidecar or file) plus the extras.
    static func records(_ images: [String], texts: [String]) -> [String: [String: Any]] {
        let files = images.map { MetaPlan.currentFile(for: $0).file }
        let recs = App.ops.readMetadataValues(files)
        let tags = MetaTemplate.extraTags(texts)
        let extras: [String: [String: Any]] = tags.isEmpty || App.ops.metadataTool == nil ? [:] : App.ops.metadataTool!.read(tags, files: images)
        var out: [String: [String: Any]] = [:]
        for (i, img) in images.enumerated() {
            var r = recs[files[i]] ?? [:]
            for (k, v) in extras[img] ?? [:] where r[k] == nil { r[k] = v }
            out[img] = r
        }
        return out
    }
}

/// Photo Mechanic's "Variables" button: choosing one types it where the cursor is (the text field
/// being edited in the key window).
final class VariablesMenu: NSObject {
    static let shared = VariablesMenu()

    static func button(title: String = "Variables") -> NSPopUpButton {
        let b = NSPopUpButton(frame: .zero, pullsDown: true)
        b.refusesFirstResponder = true
        b.addItem(withTitle: title)
        b.toolTip = "Puts a variable where the cursor is. Variables are worked out for each picture: {filenamebase}, {seqn}, {datesort}, {city}, {suppcat1}... Changes: {filenamebase:0,3} (3 characters), {city:0:UC} (uppercase), {caption:0:tr: /_} (spaces to _)."
        for g in MetaTemplate.menu {
            let sub = NSMenu(title: g.group)
            for (t, v) in g.items {
                let it = NSMenuItem(title: "\(t)   \(v)", action: #selector(insert(_:)), keyEquivalent: "")
                it.target = shared
                it.representedObject = v
                sub.addItem(it)
            }
            let gi = NSMenuItem(title: g.group, action: nil, keyEquivalent: "")
            gi.submenu = sub
            b.menu?.addItem(gi)
        }
        return b
    }

    @objc func insert(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView else {
            NSSound.beep()
            return
        }
        tv.insertText(v, replacementRange: tv.selectedRange())
    }
}
