// MetaEditWindow.swift  (PhotoLab, after PhotoLab 1's metadata_editor.py)
// Edit Metadata (I): one window that follows the selection of the pane that opened it.
//   Left: Find's fields (Photo Mechanic's order, Supplemental Categories as three fields), each with a
//         "carry" tick: a carried field keeps its value as you go to the next picture and is written to
//         every picture that doesn't have it yet (copyright, location, a caption...). The ticks are kept
//         between sessions.
//   Right: the picture (zoom with the wheel / pinch, drag to pan, double-click = fit / 100%), with
//         Prev / Next, Copy / Paste, Apply / Apply+Next / Apply+Prev, Push (apply, copy, next, paste).
//   Bottom: the smart field (Quick Edit): a value and the fields it goes into (Append or Set). It stays
//         as it is while you move on, so names typed once are stamped on every picture with Apply+Next.
// Only fields whose value differs from the picture's own are written - in the background, through
// the same verified writer as the stars (a ring on the thumbnail until it is done; Edit > Undo).
// Several pictures selected: their shared values are shown, the others say "different" and are left
// as they are unless you type there. Keys: Cmd-Return Apply+Next, Cmd-Shift-Return Apply+Prev,
// Page Down / Page Up Next / Prev, Cmd-S Apply, Cmd-Shift-C / V Copy / Paste, Cmd-Shift-P Push, Esc closes.

import AppKit

final class MetaEditWindow: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSMenuDelegate {
    static var shared: MetaEditWindow?

    private weak var pane: BrowserPane?
    private(set) var paths: [String] = []
    private var fields: [MetaField: NSTextField] = [:]
    private var carry: [MetaField: NSButton] = [:]
    private var initial: [MetaField: String] = [:]
    private var initialRating = 0
    private var canEdit = false
    private var gen = 0
    private var seedCarry = true
    private var clipboard: (values: [MetaField: String], rating: Int)?
    private var pendingPaste = false
    private var editorMoving = false
    private var focusRestore: (field: NSTextField, cursor: Int, value: String)?
    private var writing = Set<String>()
    private var waitingForWrite = false
    /// Each picture's values as read (for {tokens} in what you type).
    private var recByImage: [String: [String: Any]] = [:]

    private let ratingPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// Replace / Prepend / Append for each field that can join (texts and lists).
    private var modes: [MetaField: NSPopUpButton] = [:]
    /// Fields whose value came from elsewhere (pasted, a template): their join mode counts.
    private var stamped = Set<MetaField>()
    private let syncLocation = NSButton(checkboxWithTitle: "Synchronize location info", target: nil, action: nil)
    private let templatePopup = NSPopUpButton(frame: .zero, pullsDown: true)
    private let canvas = PreviewCanvas(frame: NSRect(x: 0, y: 0, width: 520, height: 420))
    private let status = NSTextField(labelWithString: "")
    private var metaButtons: [NSButton] = []
    private var formViews: [NSControl] = []
    // Quick Edit (the smart field)
    private let quickFields = NSPopUpButton(frame: .zero, pullsDown: true)
    private let quickText = NSTextField(string: "")
    private let quickMode = NSSegmentedControl(labels: ["Append", "Set"], trackingMode: .selectOne, target: nil, action: nil)
    private var quickChecked = Set<MetaField>()
    static let quickChoices: [MetaField] = MetaField.textFields.filter { ![.category, .suppCategories, .countryCode].contains($0) }

    // MARK: Opening

    static func show(for pane: BrowserPane) {
        let w = shared ?? MetaEditWindow(forPane: pane)
        shared = w
        if w.window?.isVisible != true { w.seedCarry = true }
        w.pane = pane
        // One picture at a time: a multiple selection becomes its first picture.
        let sel = pane.selectedPicturePaths
        if sel.count > 1 { pane.selectSinglePicture(sel[0]) }
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        w.loadSelection()
    }

    /// The pane's selection settled (BrowserPane): follow it.
    static func selectionChanged(in pane: BrowserPane) {
        guard let w = shared, w.window?.isVisible == true, w.pane === pane else { return }
        let now = Array((w.pane?.selectedPicturePaths ?? []).prefix(1))
        if now == w.paths { return }
        if !w.editorMoving && w.isDirty {
            w.status.stringValue = "Unsaved changes to the previous picture were not written."
        }
        w.loadSelection()
    }

    init(forPane: BrowserPane) {
        pane = forPane
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Edit Metadata"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 900, height: 560)
        super.init(window: w)
        w.delegate = self
        build()
        if !w.setFrameUsingName("PhotoLabMetaEditor") { w.center() }
        w.setFrameAutosaveName("PhotoLabMetaEditor")
        let saved = UserDefaults.standard.stringArray(forKey: "metaEditorCarry") ?? []
        for f in saved { if let m = MetaField(rawValue: f) { carry[m]?.state = .on } }
        for f in UserDefaults.standard.stringArray(forKey: "metaEditorQuickFields") ?? [] {
            if let m = MetaField(rawValue: f) { quickChecked.insert(m) }
        }
        updateQuickMenu()
        NotificationCenter.default.addObserver(self, selector: #selector(pendingChanged(_:)), name: MetaPending.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Building

    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.alignment = .right
        l.translatesAutoresizingMaskIntoConstraints = false
        l.widthAnchor.constraint(equalToConstant: 150).isActive = true
        return l
    }

    private func carryTick(_ f: MetaField?) -> NSView {
        guard let f = f else {
            let v = NSView()
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalToConstant: 18).isActive = true
            return v
        }
        let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(carryChanged(_:)))
        b.title = ""
        b.imagePosition = .imageOnly
        b.toolTip = "Carry this field: keep its value when you go to the next picture and write it to every picture that doesn't have it yet. Kept between sessions."
        carry[f] = b
        return b
    }

    private func row(_ tick: NSView, _ title: String, _ v: NSView, _ extra: NSView? = nil) -> NSView {
        let s = NSStackView(views: [tick, label(title), v] + (extra.map { [$0] } ?? []))
        s.orientation = .horizontal
        s.alignment = .firstBaseline
        s.spacing = 6
        return s
    }

    /// The field, and the view that goes into its row (a tall field's scroll view).
    private func textField(_ f: MetaField) -> (field: NSTextField, view: NSView) {
        let tall = f == .caption || f == .keywords || f == .personsShown
        let t: NSTextField = tall ? ScrollingTextField(string: "") : NSTextField(string: "")
        var shown: NSView = t
        t.translatesAutoresizingMaskIntoConstraints = false
        t.delegate = self
        if let s = t as? ScrollingTextField {
            // Caption, keywords and persons taller, wrapping; Return = a new line in the caption.
            // alpha.165 (user): they scroll when the text is longer than the field.
            shown = s.embedded(width: 330, height: f == .caption ? 66 : 44)
        } else {
            t.widthAnchor.constraint(equalToConstant: 330).isActive = true
        }
        if f.isList { t.toolTip = "Several values: separate them with commas or semicolons" }
        if f == .dateCreated { t.placeholderString = "YYYY-MM-DD"; t.toolTip = "The date the picture was taken, e.g. 2026-11-26 (a time may follow: 2026-11-26 14:30:00)" }
        if f == .copyrightMarked { t.placeholderString = "True or False"; t.toolTip = "True = copyrighted, False = public domain, empty = not stated" }
        if f == .category || f == .countryCode { t.toolTip = "The IPTC field holds 3 characters (the XMP field the whole text)" }
        formViews.append(t)
        return (t, shown)
    }

    private func build() {
        guard let content = window?.contentView else { return }
        // ---- Left: the fields, one column, scrolling.
        var rows: [NSView] = []
        ratingPopup.addItems(withTitles: ["Leave as it is", "No rating", "\u{2605}", "\u{2605}\u{2605}", "\u{2605}\u{2605}\u{2605}",
                                          "\u{2605}\u{2605}\u{2605}\u{2605}", "\u{2605}\u{2605}\u{2605}\u{2605}\u{2605}"])
        formViews.append(ratingPopup)
        rows.append(row(carryTick(nil), "Rating", ratingPopup))
        syncLocation.target = self
        syncLocation.action = #selector(syncChanged(_:))
        syncLocation.state = UserDefaults.standard.bool(forKey: "syncLocationInfo") ? .on : .off
        syncLocation.toolTip = "On: typing a sublocation, city, state, country or country code fills the same field in the other two location blocks (IPTC Core, Location Created, Location Shown)."
        rows.append(row(carryTick(nil), "", syncLocation))
        for g in MetaField.groups {
            let h = NSTextField(labelWithString: g.title)
            h.font = NSFont.boldSystemFont(ofSize: 12)
            let hs = NSStackView(views: [h])
            hs.edgeInsets = NSEdgeInsets(top: 8, left: 24, bottom: 0, right: 0)
            rows.append(hs)
            for f in g.fields {
                if f == .suppCategories {
                    // Photo Mechanic's three fields; the value written is the one list, in order.
                    let supp = SuppCategoriesField(string: "")
                    fields[.suppCategories] = supp
                    for i in 0..<3 {
                        let t = NSTextField(string: "")
                        t.translatesAutoresizingMaskIntoConstraints = false
                        t.widthAnchor.constraint(equalToConstant: 330).isActive = true
                        t.toolTip = "Supplemental category \(i + 1) (the IPTC field holds 32 characters)"
                        t.delegate = self
                        supp.parts.append(t)
                        formViews.append(t)
                        rows.append(row(carryTick(i == 0 ? .suppCategories : nil), "SuppCat \(i + 1)", t,
                                        i == 0 ? modePopup(.suppCategories) : nil))
                    }
                    continue
                }
                let (t, shown) = textField(f)
                fields[f] = t
                rows.append(row(carryTick(f), f.label, shown, f == .dateCreated || f == .copyrightMarked ? nil : modePopup(f)))
            }
        }
        let form = NSStackView(views: rows)
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 5
        form.edgeInsets = NSEdgeInsets(top: 10, left: 6, bottom: 10, right: 10)
        let doc = FlippedView()
        doc.addSubview(form)
        form.translatesAutoresizingMaskIntoConstraints = false
        doc.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            form.topAnchor.constraint(equalTo: doc.topAnchor),
            form.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            form.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = doc
        doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor).isActive = true
        doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor).isActive = true
        let fit = form.fittingSize
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: min(560, fit.width + 20)).isActive = true

        // ---- Right: the picture, the buttons, the status.
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.wantsLayer = true
        canvas.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1).cgColor
        func btn(_ title: String, _ tip: String, _ key: String, _ mods: NSEvent.ModifierFlags, meta: Bool = true, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            b.toolTip = tip
            b.keyEquivalent = key
            b.keyEquivalentModifierMask = mods
            b.refusesFirstResponder = true
            if meta { metaButtons.append(b) }
            return b
        }
        let pgUp = String(Character(UnicodeScalar(NSPageUpFunctionKey)!))
        let pgDn = String(Character(UnicodeScalar(NSPageDownFunctionKey)!))
        let r0 = [btn("\u{25C0} Prev", "Previous picture (Page Up)", pgUp, [], meta: false, #selector(prev(_:))),
                  btn("Next \u{25B6}", "Next picture (Page Down)", pgDn, [], meta: false, #selector(next(_:))),
                  btn("Copy", "Copy all the values shown (Cmd-Shift-C)", "c", [.command, .shift], #selector(copyValues(_:))),
                  btn("Paste", "Paste the copied values into the fields (Cmd-Shift-V) - written with the next Apply", "v", [.command, .shift], #selector(pasteValues(_:)))]
        let r1 = [btn("\u{25C0} Apply", "Write the changes, then the previous picture (Cmd-Shift-Return)", "\r", [.command, .shift], #selector(applyPrev(_:))),
                  btn("Apply \u{25B6}", "Write the changes, then the next picture (Cmd-Return)", "\r", [.command], #selector(applyNext(_:))),
                  btn("Apply", "Write the changed fields to this picture (Cmd-S)", "s", [.command], #selector(applyOnly(_:)))]
        let r2 = [btn("\u{25C0} Push", "Write, copy, go to the previous picture and paste - carries this picture's metadata backwards", "", [], #selector(pushPrev(_:))),
                  btn("Push \u{25B6}", "Write, copy, go to the next picture and paste - carries this picture's metadata forwards (Cmd-Shift-P)", "p", [.command, .shift], #selector(pushNext(_:)))]
        func line(_ v: [NSView]) -> NSStackView {
            let s = NSStackView(views: v)
            s.orientation = .horizontal
            s.spacing = 6
            s.distribution = .fillEqually
            return s
        }
        status.textColor = NSColor.secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let close = NSButton(title: "Close", target: self, action: #selector(closeWindow(_:)))
        close.keyEquivalent = "\u{1b}"
        close.bezelStyle = .rounded
        let r2s = line(r2 + [close])
        // Apply Template: the Metadata Template (Cmd-I) or a preset, written to this picture.
        templatePopup.addItem(withTitle: "Apply Template")
        templatePopup.toolTip = "Writes the ticked fields of the Metadata Template, or of a preset, to this picture (with their Replace / Prepend / Append and variables). The fields show what was written; Edit > Undo takes it back."
        templatePopup.menu?.delegate = self
        metaButtons.append(templatePopup)
        let vars = VariablesMenu.button()
        let r3 = line([templatePopup, vars])
        let right = NSStackView(views: [canvas, line(r0), line(r1), r2s, r3, status])
        right.orientation = .vertical
        right.alignment = .leading
        right.spacing = 6
        for v in right.arrangedSubviews where v !== canvas && v !== status {
            v.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
        }
        canvas.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
        canvas.heightAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        canvas.setContentHuggingPriority(.defaultLow, for: .vertical)
        status.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addSubview(scroll)
        let rightHost = NSView()
        rightHost.addSubview(right)
        right.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            right.topAnchor.constraint(equalTo: rightHost.topAnchor, constant: 8),
            right.leadingAnchor.constraint(equalTo: rightHost.leadingAnchor, constant: 8),
            right.trailingAnchor.constraint(equalTo: rightHost.trailingAnchor, constant: -8),
            right.bottomAnchor.constraint(equalTo: rightHost.bottomAnchor, constant: -4),
        ])
        split.addSubview(rightHost)
        split.setHoldingPriority(NSLayoutConstraint.Priority(260), forSubviewAt: 0)
        split.setHoldingPriority(NSLayoutConstraint.Priority(250), forSubviewAt: 1)

        // ---- Bottom: the smart field.
        quickFields.addItem(withTitle: "Fields")
        quickFields.toolTip = "The fields the smart field's value goes into (tick several)"
        quickText.placeholderString = "Smart field - e.g. names to stamp on each picture with Apply \u{25B6}"
        quickText.toolTip = "Its value goes into the ticked fields at every Apply. It stays as it is while you move on."
        quickText.delegate = self
        quickMode.selectedSegment = 0
        quickMode.toolTip = "Append: add the values to the fields (lists: only the ones not there yet). Set: replace the fields with this value."
        let quickLabel = NSTextField(labelWithString: "Smart field:")
        let quick = NSStackView(views: [quickLabel, quickFields, quickText, quickMode])
        quick.orientation = .horizontal
        quick.spacing = 8
        quickText.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let sep = NSBox()
        sep.boxType = .separator

        for v in [split, sep, quick] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: content.topAnchor),
            split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            sep.topAnchor.constraint(equalTo: split.bottomAnchor, constant: 4),
            sep.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            sep.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            quick.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 8),
            quick.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            quick.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            quick.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
        ])
        DispatchQueue.main.async { split.setPosition(min(560, fit.width + 24), ofDividerAt: 0) }
    }

    // MARK: Smart field

    private func updateQuickMenu() {
        quickFields.menu?.removeAllItems()
        quickFields.menu?.addItem(withTitle: "Fields", action: nil, keyEquivalent: "")
        for f in MetaEditWindow.quickChoices {
            let it = NSMenuItem(title: f.label, action: #selector(quickToggled(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = f.rawValue
            it.state = quickChecked.contains(f) ? .on : .off
            quickFields.menu?.addItem(it)
        }
        quickFields.item(at: 0)?.title = quickChecked.isEmpty ? "Fields \u{25BE}" : "Fields (\(quickChecked.count)) \u{25BE}"
    }

    @objc private func quickToggled(_ sender: NSMenuItem) {
        guard let r = sender.representedObject as? String, let f = MetaField(rawValue: r) else { return }
        if quickChecked.contains(f) { quickChecked.remove(f) } else { quickChecked.insert(f) }
        UserDefaults.standard.set(quickChecked.map { $0.rawValue }, forKey: "metaEditorQuickFields")
        updateQuickMenu()
    }

    private func mergeQuick() {
        let raw = quickText.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        for f in MetaEditWindow.quickChoices where quickChecked.contains(f) {
            guard let t = fields[f] else { continue }
            let v = MetaPlan.smartMerge(t.stringValue, raw, list: f.isList, set: quickMode.selectedSegment == 1)
            if v != t.stringValue { t.stringValue = v }
        }
    }

    // MARK: Loading

    private func loadSelection() {
        guard let pane = pane else { return }
        // One picture: the first of the selection (the window says when more are selected).
        let selected = pane.selectedPicturePaths
        let now = Array(selected.prefix(1))
        paths = now
        gen += 1
        let g = gen
        focusRestoreIfMoving()
        canEdit = !now.isEmpty
        for c in formViews { c.isEnabled = canEdit }
        for b in metaButtons { b.isEnabled = canEdit }
        quickText.isEnabled = canEdit
        let seeding = seedCarry
        stamped = stamped.filter { carry[$0]?.state == .on }
        for (f, t) in fields where seeding || carry[f]?.state != .on {
            t.stringValue = ""
            t.placeholderString = f == .dateCreated ? "YYYY-MM-DD" : (f == .copyrightMarked ? "True or False" : nil)
        }
        initial = [:]
        initialRating = 0
        ratingPopup.selectItem(at: 0)
        guard let first = now.first else {
            window?.title = "Edit Metadata"
            canvas.clear()
            status.stringValue = "Select a picture in the window behind."
            return
        }
        window?.title = "Edit Metadata \u{2013} \(Paths.lastComponent(first))"
            + (selected.count > 1 ? "  (the first of \(selected.count) selected)" : "")
        showPicture(first, gen: g)
        if now.contains(where: { MetaPending.shared.contains($0) }) {
            // Reading now would race the write still going on: read when it is done.
            waitingForWrite = true
            status.stringValue = "Waiting for the previous write to finish\u{2026}"
            return
        }
        waitingForWrite = false
        status.stringValue = "Reading\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let targets = MetaPlan.targets(now)
            var images: [String] = []
            for t in targets {
                if case .unsupported = t.kind { continue }
                if !images.contains(t.image) { images.append(t.image) }
            }
            let files = images.map { MetaPlan.currentFile(for: $0).file }
            let recs = files.isEmpty ? [:] : App.ops.readMetadataValues(files)
            let all = files.map { recs[$0] ?? [:] }
            var byImage: [String: [String: Any]] = [:]
            for (k, img) in images.enumerated() { byImage[img] = all[k] }
            let unsupported = targets.count - targets.filter { if case .unsupported = $0.kind { return false }; return true }.count
            DispatchQueue.main.async {
                guard let s = self, s.gen == g else { return }
                s.recByImage = byImage
                s.fill(all, unsupported: unsupported)
            }
        }
    }

    private func showPicture(_ path: String, gen g: Int) {
        canvas.newPicture()
        if let t = ThumbnailGrid.cachedThumbnail(for: path), let cg = t.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            canvas.setImage(cg, isFull: false)
        } else {
            canvas.clear()
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = ImageMeta.preview(path: path, maxPixels: 2000)
            DispatchQueue.main.async {
                guard let s = self, s.gen == g, let r = r else { return }
                s.canvas.setImage(r.image, isFull: false)
            }
        }
    }

    private func fill(_ recs: [[String: Any]], unsupported: Int) {
        let seeding = seedCarry
        seedCarry = false
        for f in MetaField.all {
            guard let t = fields[f] else { continue }
            let values = Set(recs.map { MetadataEditorWindow.shown(f, MetaPlan.current(f, in: $0)) })
            let carried = !seeding && carry[f]?.state == .on
            if values.count <= 1 {
                initial[f] = values.first ?? ""
                if !carried { t.stringValue = values.first ?? "" }
            } else {
                initial[f] = ""
                if !carried {
                    t.stringValue = ""
                    t.placeholderString = "(different in these pictures - left as they are unless you type here)"
                }
            }
        }
        let ratings = Set(recs.map { MetaPlan.currentRating(in: $0) })
        if ratings.count == 1, let r = ratings.first {
            initialRating = r + 1
            ratingPopup.selectItem(at: r + 1)
        } else {
            initialRating = 0
            ratingPopup.selectItem(at: 0)
        }
        var s = paths.count == 1 ? "" : "\(paths.count) pictures. "
        if recs.isEmpty { s += "This file can't take metadata." }
        if unsupported > 0 && !recs.isEmpty { s += "\(unsupported) can't take metadata and will be listed. " }
        if App.ops.metadataTool == nil { s = "ExifTool is not available: nothing can be written." }
        if recs.isEmpty || App.ops.metadataTool == nil {
            canEdit = false
            for b in metaButtons { b.isEnabled = false }
        }
        if !status.stringValue.hasPrefix("Unsaved") || !s.isEmpty { status.stringValue = s }
        if pendingPaste {
            pendingPaste = false
            pasteValues(nil)
        }
        restoreFocus()
    }

    // MARK: Changes and writing

    private var isDirty: Bool {
        if ratingPopup.indexOfSelectedItem >= 1 && ratingPopup.indexOfSelectedItem != initialRating { return true }
        return MetaField.all.contains { f in (fields[f]?.stringValue ?? "") != (initial[f] ?? "") }
    }

    /// How a changed field is written: its Replace / Prepend / Append choice counts for values that came
    /// from elsewhere - carried, pasted or from a template; a value typed over the picture's own is
    /// written as it stands.
    private func joinMode(_ f: MetaField) -> MetaTemplate.Mode {
        return carry[f]?.state == .on || stamped.contains(f) ? modeOf(f) : .replace
    }

    @discardableResult
    private func apply() -> Bool {
        guard canEdit, let pane = pane, let p = paths.first else { return false }
        mergeQuick()
        var c = MetaChange()
        let r = ratingPopup.indexOfSelectedItem
        if r >= 1 && r != initialRating { c.rating = r - 1 }
        var pending: [(MetaField, String, MetaTemplate.Mode)] = []
        for f in MetaField.all {
            guard let t = fields[f] else { continue }
            let now = t.stringValue
            if now == (initial[f] ?? "") { continue }
            let m = joinMode(f)
            if m == .replace && !MetaTemplate.hasToken(now) {
                if let pr = f.problem(now) {
                    status.stringValue = pr
                    let focus = (t as? SuppCategoriesField)?.parts.first ?? t
                    window?.makeFirstResponder(focus)
                    return false
                }
                c.set[f] = now
            } else {
                pending.append((f, now, m))
            }
        }
        if c.isEmpty && pending.isEmpty {
            status.stringValue = "No changes."
            return false
        }
        // Clean now, so Apply twice or going back and forth doesn't write again.
        for f in MetaField.all { initial[f] = fields[f]?.stringValue ?? "" }
        if c.rating != nil { initialRating = r }
        writing.insert(p)
        if pending.isEmpty {
            pane.applyMetadata([p], c, title: "Edit metadata", background: true)
            status.stringValue = "Writing\u{2026} (\(c.describe))"
            return true
        }
        // Variables and Prepend / Append: worked out from this picture's values (camera and capture
        // details read now, only when a value has a variable).
        var typed: [MetaField: String] = [:]
        for (f, t) in fields where !t.stringValue.isEmpty { typed[f] = t.stringValue }
        var tmpl = MetaTemplate(typed: typed, now: Date())
        tmpl.colorNames = Prefs.colorClassNames
        let rec0 = recByImage[p] ?? [:]
        let texts = pending.map { $0.1 }
        status.stringValue = "Working out the variables\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let rec = TemplateReads.withExtras(rec0, image: p, texts: texts)
            var cc = c
            var problem: String? = nil
            for (f, v, m) in pending {
                guard let out = tmpl.value(f, template: v, mode: m, rec: rec, path: p, seq: 1) else { continue }
                if problem == nil, let pr = f.problem(out) { problem = pr }
                cc.set[f] = out
            }
            DispatchQueue.main.async {
                guard let s = self else { return }
                if let pr = problem {
                    s.writing.remove(p)
                    s.status.stringValue = Paths.lastComponent(p) + ": " + pr + " Nothing was written."
                    return
                }
                if cc.isEmpty {
                    s.writing.remove(p)
                    s.status.stringValue = "No changes (" + Paths.lastComponent(p) + " already has these values)."
                    return
                }
                s.pane?.applyMetadata([p], cc, title: "Edit metadata", background: true)
                if s.paths.first == p { s.status.stringValue = "Writing\u{2026} (\(cc.describe))" }
            }
        }
        return true
    }

    @objc private func pendingChanged(_ n: Notification) {
        guard window?.isVisible == true else { return }
        if waitingForWrite && !paths.contains(where: { MetaPending.shared.contains($0) }) {
            loadSelection()
            return
        }
        let done = writing.filter { !MetaPending.shared.contains($0) }
        if done.isEmpty { return }
        writing.subtract(done)
        if paths.contains(where: { done.contains($0) }) && status.stringValue.hasPrefix("Writing") {
            status.stringValue = "Saved \u{2713}"
        }
    }

    // MARK: Buttons

    private func move(_ delta: Int) {
        guard let pane = pane else { return }
        captureFocus()
        editorMoving = true
        if !pane.stepPicture(delta) { NSSound.beep(); editorMoving = false; focusRestore = nil }
    }

    private func focusRestoreIfMoving() { editorMoving = false }

    @objc private func prev(_ sender: Any?) { move(-1) }
    @objc private func next(_ sender: Any?) { move(1) }
    @objc private func applyOnly(_ sender: Any?) { apply() }
    @objc private func applyNext(_ sender: Any?) { apply(); move(1) }
    @objc private func applyPrev(_ sender: Any?) { apply(); move(-1) }
    @objc private func pushNext(_ sender: Any?) { push(1) }
    @objc private func pushPrev(_ sender: Any?) { push(-1) }

    private func push(_ delta: Int) {
        apply()
        copyValues(nil)
        pendingPaste = true
        move(delta)
    }

    @objc private func copyValues(_ sender: Any?) {
        guard canEdit else { return }
        var v: [MetaField: String] = [:]
        for (f, t) in fields { v[f] = t.stringValue }
        clipboard = (v, ratingPopup.indexOfSelectedItem)
        status.stringValue = "Copied."
    }

    @objc private func pasteValues(_ sender: Any?) {
        guard canEdit, let c = clipboard else { return }
        for (f, v) in c.values where fields[f]?.stringValue != v {
            fields[f]?.stringValue = v
            stamped.insert(f)
        }
        if c.rating >= 1 { ratingPopup.selectItem(at: c.rating) }
        status.stringValue = "Pasted (written with the next Apply)."
    }

    @objc private func carryChanged(_ sender: Any?) {
        UserDefaults.standard.set(carry.filter { $0.value.state == .on }.map { $0.key.rawValue }, forKey: "metaEditorCarry")
    }

    @objc private func closeWindow(_ sender: Any?) { close() }

    // MARK: Join modes, location sync, templates

    private func modePopup(_ f: MetaField) -> NSPopUpButton {
        let p = NSPopUpButton(frame: .zero, pullsDown: false)
        p.controlSize = .small
        p.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        p.addItems(withTitles: f.isList ? ["Replace", "Append"] : ["Replace", "Prepend", "Append"])
        p.toolTip = (f.isList ? "Append: the values are added to the picture's (only the ones not there yet). "
                              : "Prepend / Append: the value goes before / after the picture's own text. ")
            + "Counts for carried, pasted and template values; a value you type over the picture's own is written as it stands."
        p.target = self
        p.action = #selector(modeChanged(_:))
        let saved = UserDefaults.standard.dictionary(forKey: "metaEditorModes") as? [String: String] ?? [:]
        if let m = saved[f.rawValue], let i = ["replace", "prepend", "append"].firstIndex(of: m) {
            let t = ["Replace", "Prepend", "Append"][i]
            if p.indexOfItem(withTitle: t) >= 0 { p.selectItem(withTitle: t) }
        }
        modes[f] = p
        formViews.append(p)
        return p
    }

    private func modeOf(_ f: MetaField) -> MetaTemplate.Mode {
        guard let t = modes[f]?.titleOfSelectedItem else { return .replace }
        return MetaTemplate.Mode(rawValue: t.lowercased()) ?? .replace
    }

    private func setMode(_ f: MetaField, _ m: MetaTemplate.Mode) {
        guard let p = modes[f] else { return }
        let t = m.rawValue.prefix(1).uppercased() + m.rawValue.dropFirst()
        if p.indexOfItem(withTitle: t) >= 0 { p.selectItem(withTitle: t) } else { p.selectItem(at: 0) }
    }

    @objc private func modeChanged(_ sender: Any?) {
        var m: [String: String] = [:]
        for f in modes.keys where modeOf(f) != .replace { m[f.rawValue] = modeOf(f).rawValue }
        UserDefaults.standard.set(m, forKey: "metaEditorModes")
    }

    @objc private func syncChanged(_ sender: Any?) {
        UserDefaults.standard.set(syncLocation.state == .on, forKey: "syncLocationInfo")
    }

    /// Typing in a location field fills its twins in the other two location blocks.
    func controlTextDidChange(_ obj: Notification) {
        guard syncLocation.state == .on, let t = obj.object as? NSTextField,
            let f = fields.first(where: { $0.value === t })?.key else { return }
        for twin in f.locationTwins { fields[twin]?.stringValue = t.stringValue }
    }

    /// Return in the caption makes a new line (Photo Mechanic); elsewhere it ends the field as usual.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)), control === fields[.caption] {
            textView.insertNewlineIgnoringFieldEditor(nil)
            return true
        }
        return false
    }

    // The Apply Template menu: the template and the presets, read when it opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === templatePopup.menu else { return }
        menu.removeAllItems()
        menu.addItem(withTitle: "Apply Template", action: nil, keyEquivalent: "")
        let it = NSMenuItem(title: "Metadata Template (Cmd-I)", action: #selector(applyTemplate(_:)), keyEquivalent: "")
        it.target = self
        menu.addItem(it)
        let presets = (UserDefaults.standard.dictionary(forKey: "metadataPresets") ?? [:]).keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if !presets.isEmpty { menu.addItem(NSMenuItem.separator()) }
        for n in presets {
            let p = NSMenuItem(title: n, action: #selector(applyTemplate(_:)), keyEquivalent: "")
            p.target = self
            p.representedObject = n
            menu.addItem(p)
        }
    }

    @objc private func applyTemplate(_ sender: NSMenuItem) {
        guard canEdit else { return }
        let t = TemplateSnapshot.load(preset: sender.representedObject as? String)
        if t.ticked.isEmpty && t.rating < 1 {
            status.stringValue = "That template has no ticked fields."
            return
        }
        for f in MetaField.all where t.ticked.contains(f) {
            fields[f]?.stringValue = t.values[f] ?? ""
            setMode(f, t.modes[f] ?? .replace)
            stamped.insert(f)
        }
        if t.rating >= 1 { ratingPopup.selectItem(at: t.rating) }
        if !apply() { return }
        status.stringValue = "Template written\u{2026}"
    }

    // MARK: Focus kept while moving on (PhotoLab 1)

    private func editedField() -> NSTextField? {
        guard let tv = window?.firstResponder as? NSTextView else { return nil }
        return tv.delegate as? NSTextField
    }

    private func captureFocus() {
        focusRestore = nil
        guard let f = editedField(), let ed = f.currentEditor() else { return }
        focusRestore = (f, ed.selectedRange.location, f.stringValue)
    }

    private func restoreFocus() {
        guard let r = focusRestore else { return }
        focusRestore = nil
        window?.makeFirstResponder(r.field)
        guard let ed = r.field.currentEditor() else { return }
        // The cursor where it was if the value is the same, else at the end.
        let len = (r.field.stringValue as NSString).length
        let pos = r.field.stringValue == r.value ? min(r.cursor, len) : len
        ed.selectedRange = NSRange(location: pos, length: 0)
    }

    // MARK: Window

    func windowWillClose(_ notification: Notification) {
        carryChanged(nil)
        seedCarry = true
        canvas.clear()
    }
}
