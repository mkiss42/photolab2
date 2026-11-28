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

final class MetaEditWindow: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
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
    private let addKeywords = NSButton(checkboxWithTitle: "Add to the keywords already there", target: nil, action: nil)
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
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        w.loadSelection()
    }

    /// The pane's selection settled (BrowserPane): follow it.
    static func selectionChanged(in pane: BrowserPane) {
        guard let w = shared, w.window?.isVisible == true, w.pane === pane else { return }
        let now = w.pane?.selectedPicturePaths ?? []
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

    private func row(_ tick: NSView, _ title: String, _ v: NSView) -> NSView {
        let s = NSStackView(views: [tick, label(title), v])
        s.orientation = .horizontal
        s.alignment = .firstBaseline
        s.spacing = 6
        return s
    }

    private func textField(_ f: MetaField) -> NSTextField {
        let t = NSTextField(string: "")
        t.translatesAutoresizingMaskIntoConstraints = false
        t.widthAnchor.constraint(equalToConstant: 330).isActive = true
        t.delegate = self
        if f == .caption {
            t.heightAnchor.constraint(equalToConstant: 66).isActive = true
            t.usesSingleLineMode = false
            t.cell?.wraps = true
            t.cell?.isScrollable = false
        }
        if f.isList { t.toolTip = "Several values: separate them with commas or semicolons" }
        if f == .dateCreated { t.placeholderString = "YYYY-MM-DD"; t.toolTip = "The date the picture was taken, e.g. 2026-11-26 (a time may follow: 2026-11-26 14:30:00)" }
        if f == .copyrightMarked { t.placeholderString = "True or False"; t.toolTip = "True = copyrighted, False = public domain, empty = not stated" }
        if f == .category || f == .countryCode { t.toolTip = "The IPTC field holds 3 characters (the XMP field the whole text)" }
        formViews.append(t)
        return t
    }

    private func build() {
        guard let content = window?.contentView else { return }
        // ---- Left: the fields, one column, scrolling.
        var rows: [NSView] = []
        ratingPopup.addItems(withTitles: ["Leave as it is", "No rating", "\u{2605}", "\u{2605}\u{2605}", "\u{2605}\u{2605}\u{2605}",
                                          "\u{2605}\u{2605}\u{2605}\u{2605}", "\u{2605}\u{2605}\u{2605}\u{2605}\u{2605}"])
        formViews.append(ratingPopup)
        rows.append(row(carryTick(nil), "Rating", ratingPopup))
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
                        rows.append(row(carryTick(i == 0 ? .suppCategories : nil), "SuppCat \(i + 1)", t))
                    }
                    continue
                }
                let t = textField(f)
                fields[f] = t
                rows.append(row(carryTick(f), f.label, t))
                if f == .keywords {
                    formViews.append(addKeywords)
                    rows.append(row(carryTick(nil), "", addKeywords))
                }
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
        let right = NSStackView(views: [canvas, line(r0), line(r1), r2s, status])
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
        let now = pane.selectedPicturePaths
        paths = now
        gen += 1
        let g = gen
        focusRestoreIfMoving()
        canEdit = !now.isEmpty
        for c in formViews { c.isEnabled = canEdit }
        for b in metaButtons { b.isEnabled = canEdit }
        quickText.isEnabled = canEdit
        let seeding = seedCarry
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
        window?.title = now.count == 1 ? "Edit Metadata \u{2013} \(Paths.lastComponent(first))" : "Edit Metadata \u{2013} \(now.count) pictures"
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

    private var isDirty: Bool { return !change().isEmpty }

    private func change() -> MetaChange {
        var c = MetaChange()
        let r = ratingPopup.indexOfSelectedItem
        if r >= 1 && r != initialRating { c.rating = r - 1 }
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
        return c
    }

    @discardableResult
    private func apply() -> Bool {
        guard canEdit, let pane = pane, !paths.isEmpty else { return false }
        mergeQuick()
        let c = change()
        for f in MetaField.all {
            if let v = c.set[f], let p = f.problem(v) {
                status.stringValue = p
                let focus = (fields[f] as? SuppCategoriesField)?.parts.first ?? fields[f]
                focus.map { window?.makeFirstResponder($0) }
                return false
            }
        }
        if c.isEmpty {
            status.stringValue = "No changes."
            return false
        }
        if c.set.values.contains(where: { MetaTemplate.hasToken($0) }) {
            // PhotoLab P19: {tokens} worked out for each picture ({seq} in the order of the selection).
            var typed: [MetaField: String] = [:]
            for (f, t) in fields where !t.stringValue.isEmpty { typed[f] = t.stringValue }
            let tmpl = MetaTemplate(typed: typed, now: Date())
            var items: [(image: String, change: MetaChange)] = []
            for (i, p) in paths.enumerated() {
                var ci = c
                let rec = recByImage[p] ?? [:]
                for (f, v) in c.set where MetaTemplate.hasToken(v) {
                    ci.set[f] = tmpl.render(v, rec: rec, path: p, seq: i + 1, visiting: [f])
                }
                items.append((image: p, change: ci))
            }
            pane.applyMetadataPerPicture(items, title: "Edit metadata", background: true)
        } else {
            pane.applyMetadata(paths, c, title: "Edit metadata", background: true)
        }
        writing.formUnion(paths)
        // Clean now, so Apply twice or going back and forth doesn't write again.
        for f in c.set.keys { initial[f] = fields[f]?.stringValue ?? "" }
        if !c.addKeywords.isEmpty { initial[.keywords] = fields[.keywords]?.stringValue ?? "" }
        if c.rating != nil { initialRating = ratingPopup.indexOfSelectedItem }
        status.stringValue = "Writing\u{2026} (\(c.describe))"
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
        for (f, v) in c.values { fields[f]?.stringValue = v }
        if c.rating >= 1 { ratingPopup.selectItem(at: c.rating) }
        status.stringValue = "Pasted (written with the next Apply)."
    }

    @objc private func carryChanged(_ sender: Any?) {
        UserDefaults.standard.set(carry.filter { $0.value.state == .on }.map { $0.key.rawValue }, forKey: "metaEditorCarry")
    }

    @objc private func closeWindow(_ sender: Any?) { close() }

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
