// IBCaptionPresetsWindow.swift - alpha.165 (user): Manage Presets... (the caption presets dropdown). Left: the
// presets (InstaBinder's own, read-only, then the lab's). Right: the chosen one - its name, the text it starts
// with, and its steps in order (Find / Replace with, each may hold variables; Regex; Match case). Changes are kept
// a moment after typing stops (PhotoLab keeps them and tells the other Macs). Try works the preset out on the
// binder's selected page.

import AppKit

final class IBCaptionPresetsWindow: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    static var current: IBCaptionPresetsWindow?

    private weak var owner: IBWindowController?
    private let window: NSWindow
    private var own: [IBCaptionPreset]
    private var all: [IBCaptionPreset] { return IBCaptionPresets.builtIn + own }
    private var chosenID: String?
    private var editing: IBCaptionPreset?
    private var saveTimer: Timer?
    /// The preset shown has changes not yet kept.
    private var dirty = false

    private let list = NSTableView()
    private let nameField = NSTextField(string: "")
    private let startField = NSTextField(string: "")
    private let stepsStack = NSStackView()
    private let note = NSTextField(wrappingLabelWithString: "")
    private let tryResult = NSTextField(wrappingLabelWithString: "")
    private let varsButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private var duplicateButton: NSButton!
    private var deleteButton: NSButton!
    private var addStepButton: NSButton!
    /// The text field typed in last (the Variables menu types there).
    private weak var lastField: NSTextField?

    static func show(owner: IBWindowController, own: [IBCaptionPreset]) {
        if let c = current { c.reload(own); c.window.makeKeyAndOrderFront(nil); return }
        let c = IBCaptionPresetsWindow(owner: owner, own: own)
        current = c
        c.window.makeKeyAndOrderFront(nil)
    }

    private init(owner: IBWindowController, own: [IBCaptionPreset]) {
        self.owner = owner
        self.own = own
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560), styleMask: [.titled, .closable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Caption Presets"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 440)
        window.delegate = self
        window.level = .floating
        build()
        window.center()
        choose(IBCaptionPresets.builtIn.first?.id)
    }

    // MARK: Building

    private func build() {
        guard let content = window.contentView else { return }
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        col.title = "Presets"
        col.width = 230
        list.addTableColumn(col)
        list.headerView = nil
        list.rowHeight = 22
        list.dataSource = self
        list.delegate = self
        let listScroll = NSScrollView()
        listScroll.documentView = list
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .bezelBorder
        let newB = NSButton(title: "New", target: self, action: #selector(newPreset(_:)))
        duplicateButton = NSButton(title: "Duplicate", target: self, action: #selector(duplicatePreset(_:)))
        deleteButton = NSButton(title: "Delete", target: self, action: #selector(deletePreset(_:)))
        let listButtons = NSStackView(views: [newB, duplicateButton, deleteButton])
        listButtons.spacing = 6

        for f in [nameField, startField] {
            f.delegate = self
            f.translatesAutoresizingMaskIntoConstraints = false
        }
        nameField.placeholderString = "A name anyone understands, e.g. Name without date"
        startField.placeholderString = "e.g. {filename}"
        startField.toolTip = "The caption to start from: text and variables ({filename}, {headline}, {suppcat1}...). The steps below then change it, in order."
        varsButton.addItem(withTitle: "Variables")
        varsButton.refusesFirstResponder = true
        fillVariables()
        stepsStack.orientation = .vertical
        stepsStack.alignment = .leading
        stepsStack.spacing = 6
        let stepsDoc = IBFlippedView()
        stepsDoc.translatesAutoresizingMaskIntoConstraints = false
        stepsStack.translatesAutoresizingMaskIntoConstraints = false
        stepsDoc.addSubview(stepsStack)
        let stepsScroll = NSScrollView()
        stepsScroll.documentView = stepsDoc
        stepsScroll.hasVerticalScroller = true
        stepsScroll.borderType = .bezelBorder
        stepsScroll.drawsBackground = false
        stepsScroll.translatesAutoresizingMaskIntoConstraints = false
        let clip = stepsScroll.contentView
        NSLayoutConstraint.activate([
            stepsDoc.topAnchor.constraint(equalTo: clip.topAnchor),
            stepsDoc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            stepsDoc.widthAnchor.constraint(equalTo: clip.widthAnchor),
            stepsStack.topAnchor.constraint(equalTo: stepsDoc.topAnchor, constant: 6),
            stepsStack.leadingAnchor.constraint(equalTo: stepsDoc.leadingAnchor, constant: 6),
            stepsStack.trailingAnchor.constraint(lessThanOrEqualTo: stepsDoc.trailingAnchor, constant: -6),
            stepsStack.bottomAnchor.constraint(equalTo: stepsDoc.bottomAnchor, constant: -6),
        ])
        addStepButton = NSButton(title: "Add Step", target: self, action: #selector(addStep(_:)))
        let explain = NSTextField(wrappingLabelWithString: "Each step finds a text in what the steps before left and puts another in its place (empty = removed). Find and Replace with may hold variables: they are worked out for each page ({datesort}, {suppcat2}, {featuredorg:0,3:UC} = the first 3 letters in capitals). Regex: Find is a regular expression ($1 in Replace with); a variable's value in it is matched as it is.")
        explain.font = NSFont.systemFont(ofSize: 11)
        explain.textColor = .secondaryLabelColor
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        let tryB = NSButton(title: "Try on Selected Page", target: self, action: #selector(tryIt(_:)))
        tryResult.font = NSFont.systemFont(ofSize: 12)
        tryResult.isSelectable = true
        let done = NSButton(title: "Done", target: self, action: #selector(closeIt(_:)))
        done.keyEquivalent = "\u{1b}"

        func lab(_ s: String) -> NSTextField {
            let l = NSTextField(labelWithString: s)
            l.alignment = .right
            l.translatesAutoresizingMaskIntoConstraints = false
            l.widthAnchor.constraint(equalToConstant: 76).isActive = true
            return l
        }
        func hrow(_ v: [NSView]) -> NSStackView { let r = NSStackView(views: v); r.spacing = 8; r.alignment = .centerY; return r }
        let right = NSStackView(views: [hrow([lab("Name"), nameField]), hrow([lab("Start with"), startField, varsButton]),
                                        hrow([lab("Steps"), addStepButton, note]), stepsScroll, explain,
                                        hrow([tryB, done]), tryResult])
        right.orientation = .vertical
        right.alignment = .leading
        right.spacing = 8
        for v in [listScroll, listButtons, right] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            listScroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            listScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            listScroll.widthAnchor.constraint(equalToConstant: 240),
            listScroll.bottomAnchor.constraint(equalTo: listButtons.topAnchor, constant: -8),
            listButtons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            listButtons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            right.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            right.leadingAnchor.constraint(equalTo: listScroll.trailingAnchor, constant: 16),
            right.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            right.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -14),
            nameField.widthAnchor.constraint(equalToConstant: 320),
            startField.widthAnchor.constraint(equalToConstant: 320),
            stepsScroll.widthAnchor.constraint(equalTo: right.widthAnchor),
            stepsScroll.heightAnchor.constraint(equalToConstant: 220),
            explain.widthAnchor.constraint(equalTo: right.widthAnchor),
            tryResult.widthAnchor.constraint(equalTo: right.widthAnchor),
        ])
        window.appearance = PluginKit.shared.nsAppearance ?? window.appearance
        IBTheme.apply(to: content)
    }

    private func fillVariables() {
        guard let menu = varsButton.menu else { return }
        menu.removeAllItems()
        menu.addItem(withTitle: "Variables", action: nil, keyEquivalent: "")
        func add(_ group: String, _ items: [(String, String)]) {
            let sub = NSMenu(title: group)
            for (t, v) in items {
                let it = NSMenuItem(title: "\(t)   \(v)", action: #selector(insertVariable(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = v
                sub.addItem(it)
            }
            let gi = NSMenuItem(title: group, action: nil, keyEquivalent: "")
            gi.submenu = sub
            menu.addItem(gi)
        }
        add("InstaBinder", [("File name (pages with several pictures: their shared part)", "{filename}"), ("Shot", "{shot}"),
                            ("Job name (the name without the shot)", "{jobname}"), ("Page number", "{page}"), ("Pages", "{pages}")])
        for g in owner?.variableGroups ?? [] {
            guard let title = g["group"] as? String else { continue }
            add(title, (g["items"] as? [[String]] ?? []).compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil })
        }
    }

    @objc private func insertVariable(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String, let f = lastField, f.isEditable else { NSSound.beep(); return }
        window.makeFirstResponder(f)
        if let ed = f.currentEditor() as? NSTextView {
            ed.insertText(v, replacementRange: ed.selectedRange())
        } else {
            f.stringValue += v
        }
        edited(nil)
    }

    // MARK: The list

    /// The lab's presets changed (here or on another Mac): the list again, the chosen one kept.
    func reload(_ newOwn: [IBCaptionPreset]) {
        // a preset being typed in keeps what is typed until it is kept
        if let e = editing, !e.builtIn, dirty, let i = newOwn.firstIndex(where: { $0.id == e.id }) {
            var o = newOwn
            o[i] = e
            own = o
        } else {
            own = newOwn
        }
        list.reloadData()
        if let id = chosenID, let i = all.firstIndex(where: { $0.id == id }) {
            list.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
            if !dirty { show(all[i]) }
        } else {
            choose(IBCaptionPresets.builtIn.first?.id)
        }
    }

    private func choose(_ id: String?) {
        list.reloadData()
        guard let id = id, let i = all.firstIndex(where: { $0.id == id }) else { return }
        list.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        list.scrollRowToVisible(i)
        chosenID = id
        show(all[i])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return all.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let p = all[row]
        let t = NSTextField(labelWithString: p.name + (p.builtIn ? "  (built in)" : ""))
        t.lineBreakMode = .byTruncatingTail
        t.textColor = p.builtIn ? .secondaryLabelColor : .labelColor
        t.toolTip = p.summary
        return t
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let r = list.selectedRow
        guard r >= 0, r < all.count, all[r].id != chosenID else { return }
        keepNow()
        chosenID = all[r].id
        show(all[r])
    }

    // MARK: The chosen preset

    private func show(_ p: IBCaptionPreset) {
        editing = p
        nameField.stringValue = p.name
        startField.stringValue = p.start
        for f in [nameField, startField] { f.isEditable = !p.builtIn; f.isSelectable = true }
        duplicateButton.isEnabled = true
        deleteButton.isEnabled = !p.builtIn
        addStepButton.isEnabled = !p.builtIn
        tryResult.stringValue = ""
        rebuildSteps()
    }

    private func rebuildSteps() {
        for v in stepsStack.arrangedSubviews { stepsStack.removeArrangedSubview(v); v.removeFromSuperview() }
        guard let p = editing else { return }
        let ro = p.builtIn
        for (i, s) in p.steps.enumerated() {
            let n = NSTextField(labelWithString: "\(i + 1).")
            n.translatesAutoresizingMaskIntoConstraints = false
            n.widthAnchor.constraint(equalToConstant: 22).isActive = true
            let find = NSTextField(string: s.find)
            let repl = NSTextField(string: s.replace)
            find.placeholderString = "Find"
            repl.placeholderString = "Replace with (empty = remove)"
            for (k, f) in [find, repl].enumerated() {
                f.tag = i * 10 + k
                f.delegate = self
                f.isEditable = !ro
                f.translatesAutoresizingMaskIntoConstraints = false
                f.widthAnchor.constraint(equalToConstant: 190).isActive = true
            }
            let rx = NSButton(checkboxWithTitle: "Regex", target: self, action: #selector(stepBoxChanged(_:)))
            rx.state = s.regex ? .on : .off
            rx.tag = i * 10 + 2
            let mc = NSButton(checkboxWithTitle: "Match case", target: self, action: #selector(stepBoxChanged(_:)))
            mc.state = s.caseSensitive ? .on : .off
            mc.tag = i * 10 + 3
            func small(_ t: String, _ a: Selector, _ tip: String) -> NSButton {
                let b = NSButton(title: t, target: self, action: a)
                b.tag = i
                b.toolTip = tip
                b.bezelStyle = .rounded
                b.controlSize = .small
                return b
            }
            let up = small("\u{2191}", #selector(moveUp(_:)), "Move this step up")
            let down = small("\u{2193}", #selector(moveDown(_:)), "Move this step down")
            let del = small("\u{2212}", #selector(removeStep(_:)), "Remove this step")
            for c in [rx, mc, up, down, del] as [NSControl] { c.isEnabled = !ro }
            up.isEnabled = !ro && i > 0
            down.isEnabled = !ro && i < p.steps.count - 1
            let r = NSStackView(views: [n, find, repl, rx, mc, up, down, del])
            r.spacing = 6
            r.alignment = .centerY
            if let why = s.problem { find.toolTip = why; find.textColor = .systemRed }
            stepsStack.addArrangedSubview(r)
        }
        note.stringValue = ro ? "Built in: Duplicate it to make your own version." :
            (p.steps.isEmpty ? "No steps: the caption is the text above." : "\(p.steps.count) step\(p.steps.count == 1 ? "" : "s"), in order")
        IBTheme.apply(to: stepsStack)
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        if let f = obj.object as? NSTextField { lastField = f }
    }

    func controlTextDidChange(_ obj: Notification) {
        if let f = obj.object as? NSTextField { lastField = f }
        edited(obj.object as? NSTextField)
    }

    /// Something typed or ticked: the preset as shown, kept a moment later.
    private func edited(_ field: NSTextField?) {
        guard var p = editing, !p.builtIn else { return }
        p.name = nameField.stringValue
        p.start = startField.stringValue
        if let f = field, f !== nameField, f !== startField {
            let i = f.tag / 10, k = f.tag % 10
            if i < p.steps.count {
                if k == 0 { p.steps[i].find = f.stringValue } else if k == 1 { p.steps[i].replace = f.stringValue }
                f.textColor = p.steps[i].problem == nil ? .labelColor : .systemRed
                f.toolTip = p.steps[i].problem
            }
        }
        editing = p
        if let i = own.firstIndex(where: { $0.id == p.id }) { own[i] = p }
        scheduleKeep()
    }

    @objc private func stepBoxChanged(_ sender: NSButton) {
        guard var p = editing, !p.builtIn else { return }
        let i = sender.tag / 10, k = sender.tag % 10
        guard i < p.steps.count else { return }
        if k == 2 { p.steps[i].regex = sender.state == .on } else { p.steps[i].caseSensitive = sender.state == .on }
        editing = p
        if let j = own.firstIndex(where: { $0.id == p.id }) { own[j] = p }
        rebuildSteps()
        scheduleKeep()
    }

    private func changeSteps(_ f: (inout [IBCaptionStep]) -> Void) {
        guard var p = editing, !p.builtIn else { return }
        f(&p.steps)
        editing = p
        if let j = own.firstIndex(where: { $0.id == p.id }) { own[j] = p }
        rebuildSteps()
        keepNow()
    }

    @objc private func addStep(_ sender: Any?) { changeSteps { $0.append(IBCaptionStep()) } }
    @objc private func removeStep(_ sender: NSButton) { changeSteps { s in if sender.tag < s.count { s.remove(at: sender.tag) } } }
    @objc private func moveUp(_ sender: NSButton) { changeSteps { s in let i = sender.tag; if i > 0 && i < s.count { s.swapAt(i, i - 1) } } }
    @objc private func moveDown(_ sender: NSButton) { changeSteps { s in let i = sender.tag; if i + 1 < s.count { s.swapAt(i, i + 1) } } }

    // MARK: Keeping (through PhotoLab)

    private func scheduleKeep() {
        dirty = true
        saveTimer?.invalidate()
        let t = Timer(timeInterval: 0.8, repeats: false) { [weak self] _ in self?.keepNow() }
        RunLoop.main.add(t, forMode: .common)
        saveTimer = t
    }

    /// The preset being edited, kept now (if it changed).
    private func keepNow() {
        guard dirty else { return }
        dirty = false
        saveTimer?.invalidate()
        saveTimer = nil
        guard var p = editing, !p.builtIn else { return }
        let trimmed = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { note.stringValue = "Give it a name to keep it."; return }
        // names are unique (the dropdown and the binders find presets by name)
        let taken = all.filter { $0.id != p.id }.map { $0.name }
        let unique = IBCaptionPresets.uniqueName(trimmed, taken: taken)
        if unique != p.name { p.name = unique; editing = p; if nameField.currentEditor() == nil { nameField.stringValue = unique } }
        if let i = own.firstIndex(where: { $0.id == p.id }) { own[i] = p }
        list.reloadData()
        let keep = p
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let why = IBCaptionPresets.put(keep, id: keep.id)
            DispatchQueue.main.async {
                guard let s = self else { return }
                if let w = why { s.note.stringValue = "Not kept: \(w). Nothing was lost; it is tried again with the next change." }
                s.owner?.captionPresetsChanged(s.own)
            }
        }
    }

    @objc private func newPreset(_ sender: Any?) {
        keepNow()
        let p = IBCaptionPreset(id: "p" + ibNewID(), name: IBCaptionPresets.uniqueName("New Preset", taken: all.map { $0.name }),
                                start: "{filename}", steps: [IBCaptionStep()])
        own.append(p)
        choose(p.id)
        dirty = true                 // kept at once
        keepNow()
        window.makeFirstResponder(nameField)
    }

    @objc private func duplicatePreset(_ sender: Any?) {
        guard let src = editing else { return }
        keepNow()
        var p = src
        p.id = "p" + ibNewID()
        p.builtIn = false
        p.name = IBCaptionPresets.uniqueName(src.name + " copy", taken: all.map { $0.name })
        own.append(p)
        choose(p.id)
        dirty = true
        keepNow()
    }

    @objc private func deletePreset(_ sender: Any?) {
        guard let p = editing, !p.builtIn else { return }
        let a = PluginAlert()
        a.messageText = "Delete the caption preset \u{201C}\(p.name)\u{201D}?"
        a.informativeText = "It goes from every Mac of the lab network. Binders that use it keep their captions (each binder keeps a copy of its preset)."
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        guard a.runModal().rawValue == 1000 else { return }
        saveTimer?.invalidate()
        saveTimer = nil
        dirty = false
        own.removeAll { $0.id == p.id }
        choose(IBCaptionPresets.builtIn.first?.id)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let why = IBCaptionPresets.put(nil, id: p.id)
            DispatchQueue.main.async {
                guard let s = self else { return }
                if let w = why { s.note.stringValue = "Not deleted: \(w)." }
                s.owner?.captionPresetsChanged(s.own)
            }
        }
    }

    @objc private func tryIt(_ sender: Any?) {
        guard let p = editing else { return }
        if let bad = p.steps.enumerated().first(where: { $0.element.problem != nil }) {
            tryResult.stringValue = "Step \(bad.offset + 1): \(bad.element.problem!)"
            return
        }
        tryResult.stringValue = "Working it out\u{2026}"
        owner?.tryCaptionPreset(p) { [weak self] text in self?.tryResult.stringValue = text }
    }

    @objc private func closeIt(_ sender: Any?) { window.performClose(nil) }

    func windowWillClose(_ notification: Notification) {
        keepNow()
        IBCaptionPresetsWindow.current = nil
    }
}
