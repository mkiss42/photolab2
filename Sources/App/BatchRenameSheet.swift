// BatchRenameSheet.swift
// Rename several items at once (Return or Rename... with more than one item selected): replace text,
// add text, name + number, or change case, with a live preview of every old -> new name and any
// problem marked. Nothing is renamed until every new name checks out; then it is all or nothing,
// and one Undo puts the whole batch back (FileOperations.renameBatch).

import AppKit

final class BatchRenameSheet: NSResponder, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let panel: NSPanel
    private let entries: [FileEntry]
    /// alpha.131: the items as groups (owner first): one number per picture in a view that combines.
    private let groups: [[String]]
    private weak var pane: BrowserPane?
    private var plan = RenamePlan()
    private var existingCache: [String: [String]] = [:]
    private static var current: BatchRenameSheet?

    private let modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let extPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let findField = NSTextField(string: "")
    private let replaceField = NSTextField(string: "")
    private let matchCase = NSButton(checkboxWithTitle: "Match case", target: nil, action: nil)
    private let addField = NSTextField(string: "")
    private let addWhere = NSPopUpButton(frame: .zero, pullsDown: false)
    private let baseField = NSTextField(string: "")
    private let startField = NSTextField(string: "1")
    private let digitsPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let sepField = NSTextField(string: "_")
    private let numberFirst = NSButton(checkboxWithTitle: "Number before the name", target: nil, action: nil)
    private let casePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    // PhotoLab: rename with variables (Photo Mechanic's), from each file's metadata and camera details.
    private let varField = NSTextField(string: "")
    private let varStart = NSTextField(string: "1")
    private var varRecs: [String: [String: Any]] = [:]
    private var varTags: [String]? = nil
    private var varReading = false
    private var modeRows: [[NSView]] = []
    private let table = NSTableView()
    private let summary = NSTextField(labelWithString: "")
    private var renameButton: NSButton!
    private var tableScroll: NSScrollView!
    private var layingOut = false
    private var lastClipWidth: CGFloat = 0
    static let sizeKey = "batchRenameSize"

    /// The note column's width: its longest text (0 when there is none).
    private var noteWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        var w: CGFloat = 0
        for it in plan.items {
            let t = it.problem ?? (it.unchanged ? "unchanged" : "")
            if t.isEmpty { continue }
            w = max(w, ceil((t as NSString).size(withAttributes: [.font: font]).width) + 12)
        }
        return min(w, 360)
    }

    private var spacing: CGFloat { return table.intercellSpacing.width }

    /// `centre`: put the divider back in the middle (the box was resized); otherwise keep the user's split
    /// and only fit the columns to the width.
    private func layoutColumns(centre: Bool) {
        guard let clip = tableScroll?.contentView, table.tableColumns.count == 3, !layingOut else { return }
        layingOut = true
        defer { layingOut = false }
        let oldC = table.tableColumns[0], newC = table.tableColumns[1], noteC = table.tableColumns[2]
        let nw = noteWidth
        noteC.minWidth = 0
        noteC.maxWidth = 10000
        noteC.width = nw
        let available = max(160, clip.bounds.width - nw - spacing * 3)
        if centre || oldC.width + newC.width < 1 {
            oldC.width = floor(available / 2)
        } else {
            oldC.width = min(max(80, oldC.width), available - 80)
        }
        newC.width = available - oldC.width
        lastClipWidth = clip.bounds.width
    }

    @objc private func columnDragged(_ n: Notification) {
        if layingOut { return }
        guard let c = n.userInfo?["NSTableColumn"] as? NSTableColumn, c.identifier.rawValue == "old" else {
            // A drag on the second divider: the note column is fixed - put everything back in line.
            layoutColumns(centre: false)
            return
        }
        layoutColumns(centre: false)
    }

    @objc private func panelResized(_ n: Notification) {
        guard let clip = tableScroll?.contentView, abs(clip.bounds.width - lastClipWidth) > 0.5 else { return }
        layoutColumns(centre: true)
    }

    private func rememberSize() {
        UserDefaults.standard.set(NSStringFromSize(panel.contentRect(forFrameRect: panel.frame).size), forKey: BatchRenameSheet.sizeKey)
    }

    static func show(_ entries: [FileEntry], from pane: BrowserPane) {
        guard let w = pane.window else { return }
        if Lockdown.refuses(.rename) { return }
        let s = BatchRenameSheet(entries: entries, pane: pane)
        current = s
        w.beginSheet(s.panel) { _ in BatchRenameSheet.current = nil }
    }

    private init(entries: [FileEntry], pane: BrowserPane) {
        self.entries = entries
        self.pane = pane
        // A view that combines: each picture's group (the listing in memory; a selection in a folder not in it
        // groups among its own files).
        let combined = pane.combinesGroups
        let inMemory = combined ? pane.namesInMemory() : [:]
        var picked: [String: [String]] = [:]
        for e in entries where e.kind == .file { picked[Paths.parent(e.path), default: []].append(e.name) }
        groups = PictureGroups.operationGroups(entries.map { $0.path }, combined: combined,
                                               list: { d in inMemory[d] ?? picked[d] ?? [] })
        // alpha.67 (user): the box opens at the size it had when last closed.
        let saved = NSSizeFromString(UserDefaults.standard.string(forKey: BatchRenameSheet.sizeKey) ?? "")
        let size = saved.width >= 780 && saved.height >= 420 ? saved : NSSize(width: 820, height: 560)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                        backing: .buffered, defer: false)
        super.init()
        panel.minSize = NSSize(width: 780, height: 420)
        build()
        update()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.alignment = .right
        l.translatesAutoresizingMaskIntoConstraints = false
        l.widthAnchor.constraint(equalToConstant: 90).isActive = true
        return l
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let r = NSStackView(views: views)
        r.orientation = .horizontal
        r.spacing = 8
        r.alignment = .centerY
        return r
    }

    private func build() {
        guard let content = panel.contentView else { return }
        let rowCount = groups.count
        let title = NSTextField(labelWithString: "Rename \(rowCount) item\(rowCount == 1 ? "" : "s")")
        title.font = NSFont.boldSystemFont(ofSize: 13)
        modePopup.addItems(withTitles: RenameMode.titles)
        extPopup.addItems(withTitles: ExtensionCase.titles)
        addWhere.addItems(withTitles: ["after the name", "before the name"])
        digitsPopup.addItems(withTitles: (1...6).map { "\($0) digit\($0 == 1 ? "" : "s")" })
        digitsPopup.selectItem(at: 2)
        casePopup.addItems(withTitles: CaseChange.titles)
        baseField.placeholderString = "empty = keep each original name"
        varField.placeholderString = "e.g. {datesort}_{suppcat1}_{seqn}"
        varField.stringValue = UserDefaults.standard.string(forKey: "renameVariables") ?? "{filenamebase}"
        varStart.stringValue = UserDefaults.standard.string(forKey: "renameVariablesStart") ?? "1"
        varStart.toolTip = "{seqn} for the first item, then one more for each. Its digits: 001 gives 001, 002..."
        varField.toolTip = "The new name without its extension (the extension stays). Variables are worked out for each file; \"/\" and \":\" become \"-\"."
        for f in [findField, replaceField, addField, baseField, startField, sepField, varField, varStart] {
            f.delegate = self
            f.translatesAutoresizingMaskIntoConstraints = false
        }
        for f in [findField, replaceField, addField] { f.widthAnchor.constraint(equalToConstant: 260).isActive = true }
        // alpha.67 (user): the "Name:" fields twice as long.
        for f in [baseField, varField] { f.widthAnchor.constraint(equalToConstant: 520).isActive = true }
        varStart.widthAnchor.constraint(equalToConstant: 60).isActive = true
        startField.widthAnchor.constraint(equalToConstant: 60).isActive = true
        sepField.widthAnchor.constraint(equalToConstant: 40).isActive = true
        for c in [modePopup, extPopup, addWhere, digitsPopup, casePopup] as [NSPopUpButton] {
            c.target = self
            c.action = #selector(changed(_:))
        }
        for c in [matchCase, numberFirst] {
            c.target = self
            c.action = #selector(changed(_:))
        }
        // alpha.165 (user): variables in every mode's text fields, worked out for each file.
        let replaceRows: [NSView] = [row([label("Find:"), findField, VariablesMenu.button()]),
                                     row([label("Replace with:"), replaceField, VariablesMenu.button(), matchCase])]
        let addRows: [NSView] = [row([label("Text:"), addField, VariablesMenu.button(), addWhere])]
        let formatRows: [NSView] = [row([label("Name:"), baseField, VariablesMenu.button()]),
                                    row([label("Start at:"), startField, digitsPopup, NSTextField(labelWithString: "Separator:"), sepField]),
                                    row([label(""), numberFirst])]
        let caseRows: [NSView] = [row([label("Make names:"), casePopup])]
        let varRows: [NSView] = [row([label("Name:"), varField, VariablesMenu.button()]),
                                 row([label("{seqn} starts at:"), varStart])]
        modeRows = [replaceRows, addRows, formatRows, caseRows, varRows]

        let cols: [(String, String, CGFloat)] = [("old", "Now", 230), ("new", "Becomes", 230), ("note", "", 140)]
        for (id, t, w) in cols {
            let c = NSTableColumn(identifier: itemID(id))
            c.title = t
            c.width = w
            c.minWidth = id == "note" ? 0 : 80
            if id == "note" { c.resizingMask = [] }      // sized to its text, kept at the right edge
            table.addTableColumn(c)
        }
        // alpha.67 (user): "Now" and "Becomes" share the width evenly whenever the box is resized (the divider
        // stays centred); the divider can still be dragged; the last column stays at the right edge, as wide
        // as its longest text. Columns are laid out here, not by NSTableView's automatic resizing.
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.allowsColumnReordering = false
        NotificationCenter.default.addObserver(self, selector: #selector(columnDragged(_:)), name: NSTableView.columnDidResizeNotification, object: table)
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        tableScroll = scroll
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        renameButton = NSButton(title: "Rename", target: self, action: #selector(runBatch(_:)))
        renameButton.keyEquivalent = "\r"
        let buttons = row([summary, cancel, renameButton])
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)

        var all: [NSView] = [title, row([label("Rename by:"), modePopup])]
        for rows in modeRows { all += rows }
        all.append(row([label("Extension:"), extPopup]))
        let top = NSStackView(views: all)
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 8
        for v in [top, scroll, buttons] as [NSView] {
            content.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            top.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            buttons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
        showModeRows()
        panel.initialFirstResponder = findField
        NotificationCenter.default.addObserver(self, selector: #selector(panelResized(_:)), name: NSWindow.didResizeNotification, object: panel)
        content.layoutSubtreeIfNeeded()
        layoutColumns(centre: true)
    }

    private func showModeRows() {
        let m = max(0, modePopup.indexOfSelectedItem)
        for (i, rows) in modeRows.enumerated() { for r in rows { r.isHidden = i != m } }
    }

    private var rule: RenameRule {
        var r = RenameRule()
        r.mode = RenameMode(rawValue: max(0, modePopup.indexOfSelectedItem)) ?? .replace
        r.find = findField.stringValue
        r.replaceWith = replaceField.stringValue
        r.caseSensitive = matchCase.state == .on
        r.addText = addField.stringValue
        r.addAtStart = addWhere.indexOfSelectedItem == 1
        r.baseName = baseField.stringValue
        r.startAt = Int(startField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 1
        r.digits = 1 + max(0, digitsPopup.indexOfSelectedItem)
        r.separator = sepField.stringValue
        r.numberFirst = numberFirst.state == .on
        r.caseChange = CaseChange(rawValue: max(0, casePopup.indexOfSelectedItem)) ?? .lower
        r.extensionCase = ExtensionCase(rawValue: max(0, extPopup.indexOfSelectedItem)) ?? .keep
        if r.mode != .variables && r.mode != .changeCase && !varTexts.isEmpty {
            // alpha.165: {variables} in Find / Replace with / Text / Name, per file ({seqn} counts from 1, or from
            // "Start at" in Format mode).
            var t = MetaTemplate()
            t.seqStart = r.mode == .format ? r.startAt : 1
            t.total = entries.count
            t.colorNames = Prefs.colorClassNames
            let recs = varRecs
            let ready = !varReading
            r.vars = { text, path, i in ready ? t.render(text, rec: recs[path] ?? [:], path: path, seq: t.seqStart + i) : nil }
        }
        if r.mode == .variables {
            r.template = varField.stringValue
            let startText = varStart.stringValue.trimmingCharacters(in: .whitespaces)
            var t = MetaTemplate()
            t.seqStart = Int(startText) ?? 1
            t.seqWidth = startText.hasPrefix("0") ? startText.count : 0
            t.total = entries.count
            t.colorNames = Prefs.colorClassNames
            let recs = varRecs
            let template = varField.stringValue
            let ready = !varReading || !MetaTemplate.hasToken(template)
            r.render = { path, i in ready ? t.render(template, rec: recs[path] ?? [:], path: path, seq: t.seqStart + i) : nil }
        }
        return r
    }

    private func existing(_ dir: String) -> [String] {
        if let c = existingCache[dir] { return c }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        existingCache[dir] = names
        return names
    }

    /// Variables mode: each file's metadata and camera details, read once in the background (again only
    /// when a new {Group:Tag} variable needs a tag not read yet).
    /// alpha.165: the texts of the mode shown that hold variables.
    private var varTexts: [String] {
        let m = RenameMode(rawValue: max(0, modePopup.indexOfSelectedItem)) ?? .replace
        let texts: [String]
        switch m {
        case .replace: texts = [findField.stringValue, replaceField.stringValue]
        case .addText: texts = [addField.stringValue]
        case .format: texts = [baseField.stringValue]
        case .variables: texts = [varField.stringValue]
        case .changeCase: texts = []
        }
        return texts.filter { MetaTemplate.hasToken($0) }
    }

    private func readVariablesIfNeeded() {
        let texts = varTexts
        guard !texts.isEmpty else { return }
        let tags = MetaTemplate.extraTags(texts)
        if let have = varTags, Set(tags).isSubset(of: Set(have)) { return }
        if varReading { return }
        varReading = true
        varTags = tags
        let files = entries.filter { !$0.isFolderLike }.map { $0.path }
        let text = texts.joined(separator: " ")
        summary.stringValue = "Reading the files' details for the variables\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let recs = TemplateReads.records(files, texts: [text])
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.varRecs = recs
                s.varReading = false
                s.update()
            }
        }
    }

    private func update() {
        if modePopup.indexOfSelectedItem == RenameMode.variables.rawValue {
            UserDefaults.standard.set(varField.stringValue, forKey: "renameVariables")
            UserDefaults.standard.set(varStart.stringValue, forKey: "renameVariablesStart")
        }
        readVariablesIfNeeded()
        let folders = Set(entries.filter { $0.isFolderLike }.map { $0.path })
        plan = RenamePlan.make(groups: groups, isFolder: { folders.contains($0) }, rule: rule,
                               existing: { [weak self] d in self?.existing(d) ?? [] })
        table.reloadData()
        layoutColumns(centre: false)      // the note column follows its text
        let unchanged = plan.items.filter { $0.unchanged && $0.problem == nil }.count
        var t = "\(plan.changes) will be renamed"
        if unchanged > 0 { t += " \u{00B7} \(unchanged) unchanged" }
        if plan.problems > 0 { t += " \u{00B7} \(plan.problems) problem\(plan.problems == 1 ? "" : "s") (fix them to continue)" }
        if varReading { t = "Reading the files' details for the variables\u{2026}" }
        summary.stringValue = t
        summary.textColor = plan.problems > 0 ? NSColor.systemRed : NSColor.secondaryLabelColor
        renameButton.isEnabled = plan.canRun && !varReading
    }

    @objc private func changed(_ sender: Any?) {
        showModeRows()
        update()
    }

    #if swift(>=4.2)
    func controlTextDidChange(_ obj: Notification) { update() }
    #else
    override func controlTextDidChange(_ obj: Notification) { update() }
    #endif

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { return plan.items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn, row < plan.items.count else { return nil }
        let it = plan.items[row]
        let f = NSTextField(labelWithString: "")
        f.lineBreakMode = .byTruncatingMiddle
        switch col.identifier.rawValue {
        case "old":
            f.stringValue = it.oldName
        case "new":
            f.stringValue = it.newName
            f.textColor = it.problem != nil ? NSColor.systemRed : (it.unchanged ? NSColor.secondaryLabelColor : NSColor.labelColor)
        default:
            f.stringValue = it.problem ?? (it.unchanged ? "unchanged" : "")
            f.textColor = it.problem != nil ? NSColor.systemRed : NSColor.secondaryLabelColor
            f.toolTip = it.problem
        }
        return f
    }

    // MARK: Buttons

    @objc private func cancel(_ sender: Any?) {
        rememberSize()
        panel.sheetParent?.endSheet(panel)
    }

    @objc private func runBatch(_ sender: Any?) {
        guard plan.canRun, let p = pane else { return }
        let work = plan.items.filter { !$0.unchanged }.map { (path: $0.path, newName: $0.newName) }
        renameButton.isEnabled = false
        summary.stringValue = "Renaming \(work.count) items\u{2026}"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var result: Result
            do {
                let (pairs, rec) = try App.ops.renameBatch(work)
                result = .done(pairs, rec)
            } catch {
                result = .failed(error)
            }
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.rememberSize()
                s.panel.sheetParent?.endSheet(s.panel)
                switch result {
                case .done(let pairs, let rec):
                    p.registerUndo(rec)
                    p.afterRename(pairs, select: pairs.map { $0.to })
                    App.log.info("Batch rename: \(pairs.count) items")
                case .failed(let e):
                    p.showFailure("Batch rename did not run \u{2014} every item kept its name", e)
                }
            }
        }
    }

    private enum Result {
        case done([(from: String, to: String)], UndoRecord)
        case failed(Error)
    }
}
