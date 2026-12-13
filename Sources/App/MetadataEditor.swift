// MetadataEditor.swift
// Edit IPTC/XMP metadata (caption, keywords, photographer ...) and the rating of the selected pictures,
// written so Photo Mechanic reads them. Shows the current values; with several pictures, a field whose
// values differ says so and is left alone unless you type in it. Only fields you change are written,
// through FileOperations.writeMetadata (copy, write the copy, verify, swap; RAW files: their IPTC/XMP fields and their sidecar, same values).

import AppKit

final class MetadataEditorWindow: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    /// 0.18.15: Edit Metadata (I) shows the selected pictures' own values; Metadata Template (Cmd-I) is
    /// a form you fill in once and apply to any selection - the ticked fields are written - kept for next time.
    enum Mode { case selection, template }
    let mode: Mode
    private let paths: [String]
    /// The pictures to write to, asked when Apply is pressed (template: whatever is selected then).
    var pathsNow: () -> [String]
    /// The one Metadata Template window (kept while Find runs; its contents are kept in Settings too).
    static var template: MetadataEditorWindow?
    var applyTo: ([String], MetaChange, @escaping (BatchReport) -> Void) -> Void
    private var fields: [MetaField: NSTextField] = [:]
    private var ticks: [MetaField: NSButton] = [:]
    /// 0.18.16: the window takes the size its contents need.
    private var laidOut: NSView?
    private var initial: [MetaField: String] = [:]
    private let ratingPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let addKeywords = NSButton(checkboxWithTitle: "Add these keywords to the ones already there (instead of replacing them)", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "Reading the current metadata\u{2026}")
    private let applyButton = NSButton(title: "Apply", target: nil, action: nil)
    // PhotoLab P19 (PhotoLab 1's stationery): how each ticked field joins the picture's own value,
    // named presets, {seq} start; per-picture values (tokens, append / prepend) go through applyItems.
    private var modes: [MetaField: NSPopUpButton] = [:]
    private let presetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let seqField = NSTextField(string: "1")
    private let syncLocation = NSButton(checkboxWithTitle: "Synchronize location info", target: nil, action: nil)
    var applyItems: (([(image: String, change: MetaChange)], @escaping (BatchReport) -> Void) -> Void)?

    init(mode: Mode, paths: [String], pathsNow: @escaping () -> [String], apply: @escaping ([String], MetaChange, @escaping (BatchReport) -> Void) -> Void) {
        self.mode = mode
        self.paths = paths
        self.pathsNow = pathsNow
        self.applyTo = apply
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: mode == .template ? 1110 : 1060, height: 760),
                         styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        if mode == .template {
            w.title = "Metadata Template"
        } else {
            w.title = paths.count == 1 ? "Edit Metadata \u{2013} \(Paths.lastComponent(paths[0]))" : "Edit Metadata \u{2013} \(paths.count) pictures"
        }
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        build()
        if mode == .template {
            // alpha.93 (user): Cmd-Backspace wipes the whole template (every field empty, like Clear Template)
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
                guard let s = self, let w = s.window, w.isKeyWindow, ev.keyCode == 51,
                    ev.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return ev }
                w.makeFirstResponder(nil)
                s.clearTemplate(nil)
                App.log.info("Metadata Template wiped (Cmd-Backspace)")
                return nil
            }
        }
        if let st = laidOut {
            st.layoutSubtreeIfNeeded()
            let fit = st.fittingSize
            if fit.width > 100 && fit.height > 100 { w.setContentSize(NSSize(width: fit.width + 36, height: fit.height + 34)) }
        }
        if mode == .template {
            // Where it was last time (kept as four numbers).
            if let a = UserDefaults.standard.array(forKey: "metadataTemplateFrame") as? [Double], a.count == 4, a[2] > 200, a[3] > 200 {
                // Same top-left corner as last time; the size is what the contents need now.
                let sz = w.frame.size
                w.setFrame(NSRect(x: a[0], y: a[1] + a[3] - Double(sz.height), width: Double(sz.width), height: Double(sz.height)), display: false)
            } else {
                w.center()
            }
            loadTemplate()
        } else {
            w.center()
            load()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    private func build() {
        guard let content = window?.contentView else { return }
        var rows: [NSView] = []
        func row(_ title: String, _ v: NSView) -> NSView {
            let l = NSTextField(labelWithString: title)
            l.alignment = .right
            l.translatesAutoresizingMaskIntoConstraints = false
            l.widthAnchor.constraint(equalToConstant: 140).isActive = true
            let s = NSStackView(views: [l, v])
            s.orientation = .horizontal
            s.alignment = .firstBaseline
            s.spacing = 10
            return s
        }
        ratingPopup.addItems(withTitles: ["Leave as it is", "No rating", "\u{2605}", "\u{2605}\u{2605}", "\u{2605}\u{2605}\u{2605}",
                                          "\u{2605}\u{2605}\u{2605}\u{2605}", "\u{2605}\u{2605}\u{2605}\u{2605}\u{2605}"])
        // 0.18.13: Photo Mechanic's fields in its groups, two columns.
        var columns: [[NSView]] = [[row("Rating", ratingPopup)], []]
        // 0.18.16: Supplemental Categories as Photo Mechanic shows them - three fields, under Rating. The
        // value written is still the one standard list (IPTC / XMP), of the three in order.
        let supp = SuppCategoriesField(string: "")
        fields[.suppCategories] = supp
        for i in 0..<3 {
            let t = NSTextField(string: "")
            t.translatesAutoresizingMaskIntoConstraints = false
            t.widthAnchor.constraint(equalToConstant: 330).isActive = true
            t.toolTip = "Supplemental category \(i + 1) (the IPTC field holds 32 characters)"
            supp.parts.append(t)
            if mode == .template {
                t.delegate = self
                let tickOrSpace: NSView
                if i == 0 {
                    let tick = NSButton(checkboxWithTitle: "", target: self, action: #selector(templateEdited(_:)))
                    tick.title = ""
                    tick.imagePosition = .imageOnly
                    tick.toolTip = "Ticked: the three supplemental categories are written (all empty: cleared). Unticked: left as they are."
                    ticks[.suppCategories] = tick
                    tickOrSpace = tick
                } else {
                    let space = NSView()
                    space.translatesAutoresizingMaskIntoConstraints = false
                    space.widthAnchor.constraint(equalToConstant: 18).isActive = true
                    tickOrSpace = space
                }
                let pair = NSStackView(views: [tickOrSpace, t] + (i == 0 ? [modePopup(.suppCategories)] : []))
                pair.orientation = .horizontal
                pair.spacing = 4
                pair.alignment = .firstBaseline
                columns[0].append(row("Supplemental Category \(i + 1)", pair))
            } else {
                columns[0].append(row("Supplemental Category \(i + 1)", t))
            }
        }
        for g in MetaField.groups {
            let h = NSTextField(labelWithString: g.title)
            h.font = NSFont.boldSystemFont(ofSize: 12)
            let hs = NSStackView(views: [h])
            hs.edgeInsets = NSEdgeInsets(top: 6, left: 0, bottom: 0, right: 0)
            columns[g.column].append(hs)
            for f in g.fields where f != .suppCategories {
                let tall = f == .caption || f == .keywords || f == .personsShown
                let t: NSTextField = tall ? ScrollingTextField(string: "") : NSTextField(string: "")
                var shown: NSView = t
                t.translatesAutoresizingMaskIntoConstraints = false
                if let s = t as? ScrollingTextField {
                    // PhotoLab: caption, keywords and persons taller, wrapping (Return = a new line in the caption).
                    // alpha.165 (user): they scroll when the text is longer than the field.
                    shown = s.embedded(width: 330, height: f == .caption ? 66 : 44)
                } else {
                    t.widthAnchor.constraint(equalToConstant: 330).isActive = true
                }
                if f.isList { t.toolTip = "Several values: separate them with commas or semicolons" }
                if f == .dateCreated { t.placeholderString = "YYYY-MM-DD"; t.toolTip = "The date the picture was taken, e.g. 2026-11-26 (a time may follow: 2026-11-26 14:30:00)" }
                if f == .copyrightMarked { t.placeholderString = "True or False"; t.toolTip = "True = copyrighted, False = public domain, empty = not stated" }
                if f == .category || f == .countryCode { t.toolTip = "The IPTC field holds 3 characters (the XMP field the whole text)" }
                fields[f] = t
                if mode == .template {
                    // A tick per field: ticked = written (an empty ticked field is cleared). Typing ticks it.
                    let tick = NSButton(checkboxWithTitle: "", target: self, action: #selector(templateEdited(_:)))
                    tick.title = ""                     // 0.18.16: no "Button" text beside the box
                    tick.imagePosition = .imageOnly
                    tick.toolTip = "Ticked: this field is written to the pictures (empty: the field is cleared). Unticked: left as it is."
                    ticks[f] = tick
                    t.delegate = self
                    let pair = NSStackView(views: [tick, shown] + (f == .dateCreated || f == .copyrightMarked ? [] : [modePopup(f)]))
                    pair.orientation = .horizontal
                    pair.spacing = 4
                    pair.alignment = .firstBaseline
                    columns[g.column].append(row(f.label, pair))
                } else {
                    columns[g.column].append(row(f.label, shown))
                }
                if f == .keywords && mode != .template { columns[g.column].append(row("", addKeywords)) }
            }
        }
        let colViews: [NSView] = columns.map { views in
            let c = NSStackView(views: views)
            c.orientation = .vertical
            c.alignment = .leading
            c.spacing = 5
            return c
        }
        let twoCols = NSStackView(views: colViews)
        twoCols.orientation = .horizontal
        twoCols.alignment = .top
        twoCols.spacing = 24
        if mode == .template {
            // PhotoLab P19: named presets and the {seq} start, above the fields.
            presetPopup.target = self
            presetPopup.action = #selector(presetChosen(_:))
            let save = NSButton(title: "Save Preset\u{2026}", target: self, action: #selector(savePreset(_:)))
            let del = NSButton(title: "Delete Preset", target: self, action: #selector(deletePreset(_:)))
            for b in [save, del] { b.bezelStyle = .rounded }
            seqField.translatesAutoresizingMaskIntoConstraints = false
            seqField.widthAnchor.constraint(equalToConstant: 60).isActive = true
            seqField.toolTip = "{seq} is this number for the first picture, then one more for each picture (in the order of the selection)."
            seqField.delegate = self
            let tokens = NSTextField(labelWithString: "Tokens (hover for the list)")
            tokens.textColor = NSColor.secondaryLabelColor
            tokens.toolTip = MetadataEditorWindow.tokenHelp
            seqField.toolTip = "{seqn} is this number for the first picture, then one more for each (in the order of the selection). Its digits: 0001 gives 0001, 0002..."
            syncLocation.target = self
            syncLocation.action = #selector(syncChanged(_:))
            syncLocation.state = UserDefaults.standard.bool(forKey: "syncLocationInfo") ? .on : .off
            syncLocation.toolTip = "On: typing a sublocation, city, state, country or country code fills (and ticks) the same field in the other two location blocks."
            let bar = NSStackView(views: [NSTextField(labelWithString: "Preset:"), presetPopup, save, del,
                                          NSTextField(labelWithString: "   {seqn} starts at"), seqField, VariablesMenu.button(), tokens, syncLocation])
            bar.orientation = .horizontal
            bar.spacing = 8
            rows.append(bar)
            refreshPresets()
        }
        rows.append(twoCols)
        status.textColor = NSColor.secondaryLabelColor
        status.translatesAutoresizingMaskIntoConstraints = false
        status.widthAnchor.constraint(equalToConstant: 1000).isActive = true
        let cancel = NSButton(title: mode == .template ? "Close" : "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        applyButton.target = self
        applyButton.action = #selector(applyChanges(_:))
        applyButton.keyEquivalent = "\r"
        applyButton.isEnabled = false
        var buttonViews: [NSView] = []
        if mode == .template {
            applyButton.title = "Apply to Selected"
            let clear = NSButton(title: "Clear Template", target: self, action: #selector(clearTemplate(_:)))
            clear.bezelStyle = .rounded
            // 0.18.16: fill the template from an XMP file (a Photo Mechanic template, any sidecar).
            let fromXMP = NSButton(title: "Fill from XMP File", target: self, action: #selector(fillFromXMP(_:)))
            fromXMP.bezelStyle = .rounded
            fromXMP.toolTip = "Fill the template from an .xmp file - a Photo Mechanic IPTC template or a picture's sidecar. Its fields replace the template's and are ticked."
            // alpha.60 (user): the template saved as an .xmp file, into a folder chosen in PhotoLab's own window.
            let saveXMP = NSButton(title: "Save XMP\u{2026}", target: self, action: #selector(saveXMP(_:)))
            saveXMP.bezelStyle = .rounded
            saveXMP.toolTip = "Save the ticked fields (and the rating) as an .xmp file - a template Photo Mechanic and Bridge can load, or a sidecar to copy."
            buttonViews.append(fromXMP)
            buttonViews.append(clear)
            buttonViews.append(saveXMP)
            ratingPopup.target = self
            ratingPopup.action = #selector(templateEdited(_:))
            addKeywords.target = self
            addKeywords.action = #selector(templateEdited(_:))
        }
        for b in [cancel, applyButton] { b.bezelStyle = .rounded }
        let buttons = NSStackView(views: buttonViews + [cancel, applyButton])
        buttons.orientation = .horizontal
        buttons.spacing = 10
        let note = NSTextField(wrappingLabelWithString: (mode == .template ? "A template: what you type here is kept for next time (Cmd-I). Apply to Selected writes the TICKED fields to the pictures selected at that moment - an empty ticked field is cleared, unticked fields are left as they are. The window stays open for the next selection. " : "") + "Shown: each picture's current metadata (its own, or its XMP sidecar's if that was changed later). Written to: " + [MetaPlan.writeSidecar ? "the .xmp sidecar (RAW: made when missing)" : nil, MetaPlan.writeEmbeddedXMP ? "the embedded XMP" : nil, MetaPlan.writeEmbeddedIPTC ? "the embedded IPTC" : nil].compactMap { $0 }.joined(separator: ", ") + " (Settings > Contact Sheet). Only metadata is written, never the picture, and every value is checked before a new version replaces the original. Edit > Undo puts the old values back.")
        note.textColor = NSColor.secondaryLabelColor
        note.font = NSFont.systemFont(ofSize: 11)
        note.translatesAutoresizingMaskIntoConstraints = false
        note.widthAnchor.constraint(equalToConstant: 1000).isActive = true
        let stack = NSStackView(views: rows + [note, status, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        content.addSubview(stack)
        laidOut = stack
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16),
            buttons.trailingAnchor.constraint(equalTo: status.trailingAnchor),
        ])
    }

    /// Current values, read in the background (ExifTool): one picture's, or the values all share.
    private func load() {
        let paths = self.paths
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let targets = MetaPlan.targets(paths)
            // 0.18: each picture's CURRENT set - its own metadata or its sidecar's, whichever was changed
            // last (the same set the Info panel shows).
            var images: [String] = []
            for t in targets {
                if case .unsupported = t.kind { continue }
                if !images.contains(t.image) { images.append(t.image) }
            }
            let files = images.map { MetaPlan.currentFile(for: $0).file }
            // 0.18.13: Find's own reader where it can (opens faster), ExifTool for the rest.
            let recs = files.isEmpty ? [:] : App.ops.readMetadataValues(files)
            let unsupported = targets.filter { if case .unsupported = $0.kind { return true }; return false }.count
            var all: [[String: Any]] = []
            for f in files { all.append(recs[f] ?? [:]) }
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.fill(all, unsupported: unsupported, writable: all.count)
            }
        }
    }

    private func fill(_ recs: [[String: Any]], unsupported: Int, writable: Int) {
        for f in MetaField.all {
            guard let t = fields[f] else { continue }
            var values = Set(recs.map { MetaPlan.current(f, in: $0) })
            if f == .dateCreated {
                // Shown as 2026-11-26 (kept as ExifTool shows it, 2026:11:26).
                values = Set(values.map { v in
                    var u = Array(v.unicodeScalars)
                    for k in 0..<min(10, u.count) where u[k] == ":" { u[k] = "-" }
                    var o = ""
                    o.unicodeScalars.append(contentsOf: u)
                    return o
                })
            }
            if values.count <= 1 {
                t.stringValue = values.first ?? ""
                initial[f] = t.stringValue
            } else {
                t.stringValue = ""
                t.placeholderString = "(different in these pictures - left as they are unless you type here)"
                initial[f] = ""
            }
        }
        let ratings = Set(recs.map { MetaPlan.currentRating(in: $0) })
        ratingPopup.toolTip = ratings.count == 1 ? nil : "The pictures have different ratings"
        var s = writable == 1 ? "1 picture can be written." : "\(writable) pictures can be written."
        if unsupported > 0 { s += " \(unsupported) can't be (e.g. Photoshop files) and will be listed." }
        if App.ops.metadataTool == nil { s = "ExifTool is not available: nothing can be written." }
        status.stringValue = s
        applyButton.isEnabled = writable > 0 && App.ops.metadataTool != nil
    }

    private func change() -> MetaChange {
        if mode == .template { return templateChange() }
        var c = MetaChange()
        let r = ratingPopup.indexOfSelectedItem
        if r >= 1 { c.rating = r - 1 }
        for f in MetaField.all {
            guard let t = fields[f] else { continue }
            let now = t.stringValue
            if now == (initial[f] ?? "") { continue }
            if f == .keywords && addKeywords.state == .on {
                c.addKeywords = MetaPlan.listValues(now)
            } else {
                c.set[f] = now
            }
        }
        if addKeywords.state == .on, let t = fields[.keywords], t.stringValue == (initial[.keywords] ?? ""), !t.stringValue.isEmpty {
            // Ticked "add" without editing: add what is shown (harmless: no duplicates).
            c.addKeywords = MetaPlan.listValues(t.stringValue)
        }
        return c
    }

    @objc private func applyChanges(_ sender: Any?) {
        let targets = pathsNow()
        if targets.isEmpty {
            status.stringValue = "Select the pictures to write to first (in the window behind)."
            return
        }
        if mode == .template && needsPerPicture() && applyItems != nil {
            applyPerPicture(targets)
            return
        }
        let c = change()
        // 0.18.13: a date or True/False that can't be written is said here, before anything is written.
        for f in MetaField.all {
            if let v = c.set[f], let p = f.problem(v) {
                status.stringValue = p
                let focus = (fields[f] as? SuppCategoriesField)?.parts.first ?? fields[f]
                focus.map { window?.makeFirstResponder($0) }
                return
            }
        }
        if c.isEmpty {
            status.stringValue = "Nothing was changed."
            return
        }
        applyButton.isEnabled = false
        status.stringValue = "Writing and checking\u{2026} (\(c.describe))"
        saveTemplate()
        applyTo(targets, c) { [weak self] r in
            guard let s = self else { return }
            if r.failed.isEmpty {
                if s.mode == .template {
                    s.applyButton.isEnabled = true
                    s.status.stringValue = "Written to \(targets.count) picture\(targets.count == 1 ? "" : "s") and checked. Select others and Apply again, or Close."
                } else {
                    s.close()
                }
            } else {
                s.applyButton.isEnabled = true
                s.status.stringValue = "\(r.done.count) written, \(r.failed.count) not written (see the report)."
            }
        }
    }

    @objc private func cancel(_ sender: Any?) {
        close()
    }

    // MARK: Template (0.18.15)

    private func templateChange() -> MetaChange {
        var c = MetaChange()
        let r = ratingPopup.indexOfSelectedItem
        if r >= 1 { c.rating = r - 1 }
        for f in MetaField.all {
            guard let t = fields[f], ticks[f]?.state == .on else { continue }
            if f == .keywords && modeOf(.keywords) == .append {
                let k = MetaPlan.listValues(t.stringValue)
                if !k.isEmpty { c.addKeywords = k }
            } else {
                c.set[f] = t.stringValue
            }
        }
        return c
    }

    private func loadTemplate() {
        let saved = Prefs.metadataTemplate
        for f in MetaField.all {
            fields[f]?.stringValue = saved.values[f.rawValue] ?? ""
            ticks[f]?.state = saved.ticked.contains(f.rawValue) ? .on : .off
        }
        ratingPopup.selectItem(at: max(0, min(ratingPopup.numberOfItems - 1, saved.rating)))
        addKeywords.state = saved.addKeywords ? .on : .off
        let savedModes = UserDefaults.standard.dictionary(forKey: "metadataTemplateModes") as? [String: String] ?? [:]
        for (f, p) in modes { setMode(p, MetaTemplate.Mode(rawValue: savedModes[f.rawValue] ?? "") ?? (f == .keywords && saved.addKeywords ? .append : .replace)) }
        seqField.stringValue = UserDefaults.standard.string(forKey: "metadataTemplateSeqText")
            ?? String(UserDefaults.standard.object(forKey: "metadataTemplateSeq") as? Int ?? 1)
        status.stringValue = App.ops.metadataTool == nil ? "ExifTool is not available: nothing can be written."
            : "Tick the fields to write, then select pictures and Apply to Selected."
        applyButton.isEnabled = App.ops.metadataTool != nil
    }

    private func saveTemplate() {
        guard mode == .template else { return }
        var values: [String: String] = [:]
        var ticked: [String] = []
        for f in MetaField.all {
            if let v = fields[f]?.stringValue, !v.isEmpty { values[f.rawValue] = v }
            if ticks[f]?.state == .on { ticked.append(f.rawValue) }
        }
        Prefs.metadataTemplate = (values, ticked, ratingPopup.indexOfSelectedItem, modeOf(.keywords) == .append)
        UserDefaults.standard.set(currentModes(), forKey: "metadataTemplateModes")
        UserDefaults.standard.set(Int(seqField.stringValue) ?? 1, forKey: "metadataTemplateSeq")
        UserDefaults.standard.set(seqField.stringValue, forKey: "metadataTemplateSeqText")
    }

    // MARK: PhotoLab P19 - merge modes, presets, per-picture values

    static let tokenHelp = """
    Values may hold tokens, worked out for each picture:
    {filename} {filenamebase} {extension} {folder} {folder-1} {folder-2} {path}
    {pathfrom:/Volumes/Share} {pathto:Job}
    {date} {datesort} {time} (taken)  {datenow} {timenow}
    {seq} {seq:4} (0001)  {=seq+100}  {uuid} {uuidshort} {random} {prefix}
    {IPTC:City} or any ExifTool tag  {filename[0:5]} (a part)
    Fields: {tags} {persons} {category} {location} {city} {suppcat1} {suppcat2} {suppcat3}
    {headline} {caption} {creator} {copyright} {event} {jobid}... - the value typed here,
    else the picture's own.
    """

    private func modePopup(_ f: MetaField) -> NSView {
        let p = NSPopUpButton(frame: .zero, pullsDown: false)
        p.controlSize = .small
        p.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        p.addItems(withTitles: f.isList ? ["Replace", "Append"] : ["Replace", "Prepend", "Append"])
        p.toolTip = f.isList ? "Replace: the list becomes this one (empty: cleared). Append: these values are added to the picture's (only the ones not there yet)."
            : "Replace: this value (empty: cleared). Prepend / Append: added before / after the picture's own text (empty: nothing changes)."
        p.target = self
        p.action = #selector(templateEdited(_:))
        modes[f] = p
        return p
    }

    private func modeOf(_ f: MetaField) -> MetaTemplate.Mode {
        guard let p = modes[f], let t = p.titleOfSelectedItem else { return .replace }
        return MetaTemplate.Mode(rawValue: t.lowercased()) ?? .replace
    }

    private func setMode(_ p: NSPopUpButton, _ m: MetaTemplate.Mode) {
        let t = m.rawValue.prefix(1).uppercased() + m.rawValue.dropFirst()
        if p.indexOfItem(withTitle: t) >= 0 { p.selectItem(withTitle: t) } else { p.selectItem(at: 0) }
    }

    private func currentModes() -> [String: String] {
        var m: [String: String] = [:]
        for f in modes.keys where modeOf(f) != .replace { m[f.rawValue] = modeOf(f).rawValue }
        return m
    }

    /// Ticked fields that need each picture's own values (tokens, prepend / append other than keywords).
    private func needsPerPicture() -> Bool {
        for f in MetaField.all where ticks[f]?.state == .on {
            let v = fields[f]?.stringValue ?? ""
            if MetaTemplate.hasToken(v) { return true }
            let m = modeOf(f)
            if m != .replace && !(f == .keywords && m == .append) { return true }
        }
        return false
    }

    private func applyPerPicture(_ targets: [String]) {
        guard let applyItems = applyItems else { return }
        var typed: [MetaField: String] = [:]
        for f in MetaField.all { if let v = fields[f]?.stringValue, !v.isEmpty { typed[f] = v } }
        var tmpl = MetaTemplate(typed: typed, now: Date())
        let seqText = seqField.stringValue.trimmingCharacters(in: .whitespaces)
        tmpl.seqStart = Int(seqText) ?? 1
        tmpl.seqWidth = seqText.hasPrefix("0") ? seqText.count : 0
        tmpl.total = targets.count
        tmpl.colorNames = Prefs.colorClassNames
        let ticked: [(MetaField, String, MetaTemplate.Mode)] = MetaField.all.compactMap { f in
            guard ticks[f]?.state == .on, let t = fields[f] else { return nil }
            return (f, t.stringValue, modeOf(f))
        }
        let r = ratingPopup.indexOfSelectedItem
        let start = Int(seqField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 1
        let loops = tmpl.loops()
        let texts = ticked.map { $0.1 } + Array(typed.values)
        saveTemplate()
        applyButton.isEnabled = false
        status.stringValue = "Reading the pictures' metadata\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let recs = TemplateReads.records(targets, texts: texts)
            var items: [(image: String, change: MetaChange)] = []
            var problem: String? = nil
            for (i, p) in targets.enumerated() {
                let rec = recs[p] ?? [:]
                var c = MetaChange()
                if r >= 1 { c.rating = r - 1 }
                for (f, v, m) in ticked {
                    guard let out = tmpl.value(f, template: v, mode: m, rec: rec, path: p, seq: start + i) else { continue }
                    if problem == nil, let pr = f.problem(out) { problem = Paths.lastComponent(p) + ": " + pr }
                    c.set[f] = out
                }
                if !c.isEmpty { items.append((p, c)) }
            }
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.applyButton.isEnabled = true
                if let pr = problem { s.status.stringValue = pr + " Nothing was written."; return }
                if items.isEmpty { s.status.stringValue = "Nothing to change: the pictures already have these values."; return }
                let note = loops.isEmpty ? "" : " Note: " + loops.map { $0.map { $0.label }.joined(separator: " \u{2192} ") }.joined(separator: "; ")
                    + " refer to each other; the picture's own value was used where the loop closes."
                s.status.stringValue = "Writing and checking \(items.count) picture\(items.count == 1 ? "" : "s")\u{2026}" + note
                applyItems(items) { [weak s] rep in
                    guard let s = s else { return }
                    s.status.stringValue = (rep.failed.isEmpty ? "Written to \(rep.done.count) picture\(rep.done.count == 1 ? "" : "s") and checked."
                        : "\(rep.done.count) written, \(rep.failed.count) not written (see the report).") + note
                }
            }
        }
    }

    private static let presetsKey = "metadataPresets"

    private func refreshPresets(select: String? = nil) {
        let all = UserDefaults.standard.dictionary(forKey: MetadataEditorWindow.presetsKey) ?? [:]
        presetPopup.removeAllItems()
        presetPopup.addItem(withTitle: all.isEmpty ? "(no presets yet)" : "Choose a preset\u{2026}")
        for n in all.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) { presetPopup.addItem(withTitle: n) }
        if let s = select, presetPopup.indexOfItem(withTitle: s) > 0 { presetPopup.selectItem(withTitle: s) }
    }

    @objc private func presetChosen(_ sender: Any?) {
        guard presetPopup.indexOfSelectedItem > 0, let name = presetPopup.titleOfSelectedItem,
            let p = (UserDefaults.standard.dictionary(forKey: MetadataEditorWindow.presetsKey) ?? [:])[name] as? [String: Any] else { return }
        let values = p["values"] as? [String: String] ?? [:]
        let ticked = Set(p["ticked"] as? [String] ?? [])
        let pm = p["modes"] as? [String: String] ?? [:]
        for f in MetaField.all {
            fields[f]?.stringValue = values[f.rawValue] ?? ""
            ticks[f]?.state = ticked.contains(f.rawValue) ? .on : .off
        }
        for (f, pop) in modes { setMode(pop, MetaTemplate.Mode(rawValue: pm[f.rawValue] ?? "") ?? .replace) }
        ratingPopup.selectItem(at: max(0, min(ratingPopup.numberOfItems - 1, p["rating"] as? Int ?? 0)))
        seqField.stringValue = String(p["seq"] as? Int ?? 1)
        saveTemplate()
        status.stringValue = "Preset \u{201C}\(name)\u{201D} recalled."
    }

    @objc private func savePreset(_ sender: Any?) {
        let a = NSAlert()
        a.messageText = "Save the template as a preset"
        a.informativeText = "Name of the preset (a preset with the same name is replaced):"
        let tf = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        if presetPopup.indexOfSelectedItem > 0 { tf.stringValue = presetPopup.titleOfSelectedItem ?? "" }
        a.accessoryView = tf
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = tf
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let name = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var values: [String: String] = [:]
        var ticked: [String] = []
        for f in MetaField.all {
            if let v = fields[f]?.stringValue, !v.isEmpty { values[f.rawValue] = v }
            if ticks[f]?.state == .on { ticked.append(f.rawValue) }
        }
        var all = UserDefaults.standard.dictionary(forKey: MetadataEditorWindow.presetsKey) ?? [:]
        all[name] = ["values": values, "ticked": ticked, "modes": currentModes(), "rating": ratingPopup.indexOfSelectedItem,
                     "seq": Int(seqField.stringValue) ?? 1] as [String: Any]
        UserDefaults.standard.set(all, forKey: MetadataEditorWindow.presetsKey)
        refreshPresets(select: name)
        status.stringValue = "Preset \u{201C}\(name)\u{201D} saved."
    }

    @objc private func deletePreset(_ sender: Any?) {
        guard presetPopup.indexOfSelectedItem > 0, let name = presetPopup.titleOfSelectedItem else {
            status.stringValue = "Choose the preset to delete first."
            return
        }
        let a = NSAlert()
        a.messageText = "Delete the preset \u{201C}\(name)\u{201D}?"
        a.informativeText = "Only the preset is deleted; the template and the pictures stay as they are."
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        var all = UserDefaults.standard.dictionary(forKey: MetadataEditorWindow.presetsKey) ?? [:]
        all.removeValue(forKey: name)
        UserDefaults.standard.set(all, forKey: MetadataEditorWindow.presetsKey)
        refreshPresets()
        status.stringValue = "Preset \u{201C}\(name)\u{201D} deleted."
    }

    /// Typing in a field ticks it; every change is kept at once.
    // Informal NSObject method in the 10.13 SDK (needs `override`); a protocol method in later SDKs.
    #if swift(>=4.2)
    func controlTextDidChange(_ obj: Notification) { templateTyped(obj) }
    #else
    override func controlTextDidChange(_ obj: Notification) { templateTyped(obj) }
    #endif

    private func templateTyped(_ obj: Notification) {
        guard mode == .template, let t = obj.object as? NSTextField else { return }
        let suppPart = (fields[.suppCategories] as? SuppCategoriesField)?.parts.contains { $0 === t } ?? false
        guard let f = suppPart ? MetaField.suppCategories : fields.first(where: { $0.value === t })?.key else { return }
        ticks[f]?.state = .on
        if syncLocation.state == .on {
            for twin in f.locationTwins {
                fields[twin]?.stringValue = t.stringValue
                ticks[twin]?.state = .on
            }
        }
        saveTemplate()
    }

    @objc private func syncChanged(_ sender: Any?) {
        UserDefaults.standard.set(syncLocation.state == .on, forKey: "syncLocationInfo")
    }

    /// Return in the caption makes a new line (Photo Mechanic); elsewhere it ends the field as usual.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)), control === fields[.caption] {
            textView.insertNewlineIgnoringFieldEditor(nil)
            return true
        }
        // alpha.94 (user): Return in Keywords and Persons Shown is a comma divider (the next value starts)
        if commandSelector == #selector(NSResponder.insertNewline(_:)), control === fields[.keywords] || control === fields[.personsShown] {
            let ns = textView.string as NSString
            let at = textView.selectedRange().location
            let before = ns.substring(to: min(at, ns.length)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !before.isEmpty && !before.hasSuffix(",") && !before.hasSuffix(";") {
                textView.insertText(", ", replacementRange: textView.selectedRange())
            }
            return true
        }
        return false
    }

    @objc private func templateEdited(_ sender: Any?) {
        saveTemplate()
    }

    @objc private func fillFromXMP(_ sender: Any?) {
        guard let path = FolderChooser.chooseFiles(title: "Fill from XMP File", prompt: "Fill",
                                                   message: "Choose an XMP file to fill the template from (a Photo Mechanic template or a picture's sidecar)",
                                                   start: UserDefaults.standard.string(forKey: "templateXMPFolder"), types: ["xmp"]).first else { return }
        status.stringValue = "Reading \(Paths.lastComponent(path))\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Find's own reader, ExifTool for a file it can't read for sure. Only read, never written.
            let rec = App.ops.readMetadataValues([path])[path]
            DispatchQueue.main.async {
                guard let s = self else { return }
                guard let r = rec else {
                    s.status.stringValue = "\(Paths.lastComponent(path)) could not be read as XMP. The template is unchanged."
                    return
                }
                var n = 0
                for f in MetaField.all {
                    guard let t = s.fields[f] else { continue }
                    let v = MetadataEditorWindow.shown(f, MetaPlan.current(f, in: r))
                    t.stringValue = v
                    s.ticks[f]?.state = v.isEmpty ? .off : .on
                    if !v.isEmpty { n += 1 }
                }
                s.addKeywords.state = .off
                s.saveTemplate()
                s.status.stringValue = "Filled \(n) field\(n == 1 ? "" : "s") from \(Paths.lastComponent(path)) and ticked them; the others are empty and unticked. The rating is as it was."
            }
        }
    }

    /// A value as the editor shows it (Date Created as 2026-11-26).
    static func shown(_ f: MetaField, _ v: String) -> String {
        guard f == .dateCreated else { return v }
        var u = Array(v.unicodeScalars)
        for k in 0..<min(10, u.count) where u[k] == ":" { u[k] = "-" }
        var o = ""
        o.unicodeScalars.append(contentsOf: u)
        return o
    }

    // MARK: Save XMP (alpha.60)

    /// The template as an XMP packet: the ticked fields and the rating, written by PhotoLab's own XMP
    /// writer (as for sidecars) and read back before it is used. nil = nothing ticked or it didn't read back.
    static func templateXMP(_ c: MetaChange) -> Data? {
        var full = c
        if !c.addKeywords.isEmpty {
            var kw = MetaPlan.listValues(full.set[.keywords] ?? "")
            for k in c.addKeywords where !kw.contains(k) { kw.append(k) }
            full.set[.keywords] = kw.joined(separator: ", ")
            full.addKeywords = []
        }
        // Empty ticked fields mean "clear" when applying; a file has nothing to clear, so they are left out.
        for (f, v) in full.set where v.trimmingCharacters(in: .whitespaces).isEmpty { full.set[f] = nil }
        if full.isEmpty { return nil }
        guard let data = XMPEditor.edit(nil, InPlaceValues(full, current: [:]).xmpChanges()),
            let text = String(data: data, encoding: .utf8), let rec = XMPEditor.read(text),
            MetaPlan.verify(full, readBack: rec, target: MetaTarget(image: "", file: "", kind: .sidecarNew)) == nil else { return nil }
        return data
    }

    @objc private func saveXMP(_ sender: Any?) {
        let c = templateChange()
        for f in MetaField.all {
            if let v = c.set[f], !v.isEmpty, let p = f.problem(v) { status.stringValue = p; return }
        }
        guard let data = MetadataEditorWindow.templateXMP(c) else {
            status.stringValue = "Nothing to save: tick the fields (with values) to put in the XMP file."
            return
        }
        let last = UserDefaults.standard.string(forKey: "templateXMPFolder")
        guard var target = FolderChooser.saveFile(title: "Save XMP", prompt: "Save",
                                                  message: "The template\u{2019}s ticked fields with a value, and the rating if one is set, as an .xmp file.",
                                                  start: last, name: UserDefaults.standard.string(forKey: "templateXMPName") ?? "Metadata Template.xmp") else { return }
        if Paths.fileExtension(target).lowercased() != "xmp" { target += ".xmp" }
        let dir = Paths.parent(target), name = Paths.lastComponent(target)
        UserDefaults.standard.set(name, forKey: "templateXMPName")
        UserDefaults.standard.set(dir, forKey: "templateXMPFolder")
        status.stringValue = "Saving \(name)\u{2026}"
        // Off the main thread (the folder may be on a share). A new file: temporary name, read back, then
        // put in place - never over another file (FileOperations.writeNewFile).
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var msg: String
            do {
                let (path, _) = try App.ops.writeNewFile(data, in: dir, name: name)
                msg = "Saved \(Paths.lastComponent(path)) in \(Paths.lastComponent(dir))."
            } catch {
                msg = "The XMP file could not be saved: " + ((error as? FileOpError)?.description ?? "\(error)") + ". Nothing was changed."
            }
            DispatchQueue.main.async { self?.status.stringValue = msg }
        }
    }

    @objc private func clearTemplate(_ sender: Any?) {
        for f in MetaField.all { fields[f]?.stringValue = ""; ticks[f]?.state = .off }
        for p in modes.values { p.selectItem(at: 0) }
        seqField.stringValue = "1"
        ratingPopup.selectItem(at: 0)
        addKeywords.state = .off
        saveTemplate()
        status.stringValue = "Template cleared."
    }

    private var keyMonitor: Any?

    func windowWillClose(_ notification: Notification) {
        saveTemplate()      // (the key watch stays: the template window is opened again later)
        if mode == .template, let f = window?.frame {
            UserDefaults.standard.set([Double(f.origin.x), Double(f.origin.y), Double(f.size.width), Double(f.size.height)], forKey: "metadataTemplateFrame")
        }
    }
}

/// 0.18.16: Supplemental Categories shown as three fields (Photo Mechanic's way). Not shown itself: its
/// value is the three fields' values as one list ("a, b, c"), and setting it fills them (a fourth and more
/// go into the third field). The rest of the editor treats it as any other field.
final class SuppCategoriesField: NSTextField {
    var parts: [NSTextField] = []
    override var stringValue: String {
        get {
            return parts.map { $0.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
        set {
            let l = MetaPlan.listValues(newValue)
            for (i, p) in parts.enumerated() {
                p.stringValue = i < parts.count - 1 ? (i < l.count ? l[i] : "") : l.dropFirst(parts.count - 1).joined(separator: ", ")
            }
        }
    }
    override var placeholderString: String? {
        get { return parts.first?.placeholderString }
        set { parts.first?.placeholderString = newValue }
    }
}
