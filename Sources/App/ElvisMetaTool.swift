// ElvisMetaTool.swift
// 1.0.0-alpha.143 (user): the Elvis Tools' Metadata, after the Elvis Browser's metadata panel - categories that
// fold open and shut, a field's name beside its value, Find, Show empty, Long values, fold all - but one list
// whose rows are made only when they scroll into view (the Elvis Browser's panel made a widget per field, which
// was slow; a plain text view could not be clicked). On top, always: Elvis ID. Under it, the user's pinned
// fields (right-click a field: Pin to Top; they stay in their category too), in the order the user drags them to.
// Several assets selected: one value where they agree, "[ multiple values ]" where they don't.
// Read-only for now (editing is the next stage).

import AppKit

final class ElvisMetaTool: NSObject, ElvisTool, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    final class Node {
        enum Kind { case id, pinnedHeader, header, field }
        let kind: Kind
        let title: String          // header: the category; field: the field's name
        let value: String
        let fileFields: Bool
        let editable: Bool
        let pinnedCopy: Bool
        var children: [Node] = []
        init(_ kind: Kind, _ title: String, value: String = "", fileFields: Bool = false, editable: Bool = true, pinnedCopy: Bool = false) {
            self.kind = kind; self.title = title; self.value = value; self.fileFields = fileFields; self.editable = editable; self.pinnedCopy = pinnedCopy
        }
    }

    static let pinnedKey = "elvis.meta.pinned"
    static let collapsedKey = "elvis.meta.collapsed"
    static let pinType = NSPasteboard.PasteboardType("com.photolab.elvis-pinned-field")
    static let longLimit = 300

    let view: NSView = FillView()
    private weak var pane: BrowserPane?
    private var paths: [String] = []
    private var record: [String: Any] = [:]
    private var gen = 0
    private var roots: [Node] = []
    /// alpha.146: what is shown - the roots with the children of open categories, one flat list (the tool keeps
    /// open and shut itself: the outline's own folding did not fold shut again).
    private var rows: [Node] = []
    private let header = NSTextField(wrappingLabelWithString: "Metadata")
    private let sub = NSTextField(wrappingLabelWithString: "")
    private let find = NSSearchField()
    private let emptyBox = NSButton(checkboxWithTitle: "Empty", target: nil, action: nil)
    private let longBox = NSButton(checkboxWithTitle: "Long", target: nil, action: nil)
    private let foldButton = NSButton(title: "+/\u{2212}", target: nil, action: nil)
    private let outline = NSOutlineView()
    private let note = NSTextField(wrappingLabelWithString: "")

    private var pins: [String] {
        get { return UserDefaults.standard.stringArray(forKey: ElvisMetaTool.pinnedKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: ElvisMetaTool.pinnedKey) }
    }
    private var collapsed: Set<String> {
        get { return Set(UserDefaults.standard.stringArray(forKey: ElvisMetaTool.collapsedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: ElvisMetaTool.collapsedKey) }
    }

    override init() {
        super.init()
        build()
    }

    private func build() {
        let tm = ThemeManager.shared
        header.font = NSFont.boldSystemFont(ofSize: 12)
        header.textColor = tm.text
        // alpha.146 (user): a long name wraps (never widens the tools, never cut short)
        header.lineBreakMode = .byWordWrapping
        for l in [header, sub] {
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            l.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(widthChanged(_:)), name: NSView.frameDidChangeNotification, object: view)
        sub.font = NSFont.systemFont(ofSize: 10)
        sub.textColor = tm.secondaryText
        sub.maximumNumberOfLines = 0
        find.placeholderString = "Find a field or value"
        find.controlSize = .small
        find.sendsSearchStringImmediately = true
        find.delegate = self
        find.target = self
        find.action = #selector(reload(_:))
        for (b, key, tip) in [(emptyBox, "elvis.meta.showEmpty", "Show the fields that have no value"),
                              (longBox, "elvis.meta.showLong", "Show long values whole (otherwise the first \(ElvisMetaTool.longLimit) characters)")] {
            b.controlSize = .small
            b.state = UserDefaults.standard.bool(forKey: key) ? .on : .off
            b.attributedTitle = NSAttributedString(string: b.title, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: tm.secondaryText])
            b.toolTip = tip
            b.target = self
            b.action = #selector(optionChanged(_:))
        }
        foldButton.bezelStyle = .rounded
        foldButton.controlSize = .small
        foldButton.toolTip = "Fold all categories shut, or open them all"
        foldButton.target = self
        foldButton.action = #selector(foldAll(_:))
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("meta"))
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.indentationPerLevel = 0
        outline.backgroundColor = .clear
        outline.intercellSpacing = NSSize(width: 0, height: 0)
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.selectionHighlightStyle = .regular
        outline.allowsMultipleSelection = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked(_:))
        outline.registerForDraggedTypes([ElvisMetaTool.pinType])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = outline
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(resized(_:)), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = tm.secondaryText
        note.isHidden = true
        for v in [header, sub, find, emptyBox, longBox, foldButton, scroll, note] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        find.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            sub.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 1),
            sub.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            sub.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            // alpha.145 (user): Find on a row of its own, the options under it - the tools can be narrow
            find.topAnchor.constraint(equalTo: sub.bottomAnchor, constant: 6),
            find.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            find.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            emptyBox.topAnchor.constraint(equalTo: find.bottomAnchor, constant: 5),
            emptyBox.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            longBox.leadingAnchor.constraint(equalTo: emptyBox.trailingAnchor, constant: 8),
            longBox.centerYAnchor.constraint(equalTo: emptyBox.centerYAnchor),
            foldButton.leadingAnchor.constraint(greaterThanOrEqualTo: longBox.trailingAnchor, constant: 6),
            foldButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            foldButton.centerYAnchor.constraint(equalTo: emptyBox.centerYAnchor),
            scroll.topAnchor.constraint(equalTo: emptyBox.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            note.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 8),
            note.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: header.trailingAnchor),
        ])
    }

    // MARK: Following the pane

    func follow(_ p: BrowserPane?) {
        pane = p
        gen += 1
        let my = gen
        guard let p = p else { show(nil, "No pane."); return }
        let got = ElvisTools.selected(in: p).entries
        guard !got.isEmpty else {
            paths = []
            show(nil, ElvisCatalog.isElvis(p.currentPath) ? "Select an Elvis asset." : "Select an asset in an Elvis pane.")
            return
        }
        let want = Array(got.prefix(50).map { $0.path })
        let cat = ElvisCatalog.shared
        header.stringValue = got.count == 1 ? ElvisMetaTool.breakable(got[0].name) : "\(got.count) selected" + (got.count > 50 ? " (the first 50 compared)" : "")
        if want == paths && !record.isEmpty { return }
        paths = want
        let cached = want.compactMap { cat.cachedRecord($0) }
        if cached.count == want.count { record = ElvisMetaPins.merge(cached); rebuild(); return }
        outline.alphaValue = 0.4
        Elvis.queue.async { [weak self] in
            let err = cat.fetchRecords(want)
            let recs = want.compactMap { cat.cachedRecord($0) }
            DispatchQueue.main.async {
                guard let s = self, s.gen == my else { return }
                s.outline.alphaValue = 1
                if recs.isEmpty { s.show(nil, err ?? "Elvis sent nothing for this asset."); return }
                s.record = ElvisMetaPins.merge(recs)
                s.rebuild()
            }
        }
    }

    private func show(_ title: String?, _ text: String) {
        record = [:]
        roots = []
        rows = []
        if let t = title { header.stringValue = t } else if paths.isEmpty { header.stringValue = "Metadata" }
        sub.stringValue = ""
        note.stringValue = text
        note.isHidden = false
        outline.alphaValue = 1
        outline.reloadData()
    }

    // MARK: The rows

    private func rebuild() {
        let cat = ElvisCatalog.shared
        let showEmpty = emptyBox.state == .on
        let q = find.stringValue
        let rows = ElvisCatalog.metaRows(record, fields: cat.fields, showEmpty: showEmpty, find: q)
        let all = ElvisCatalog.metaRows(record, fields: cat.fields, showEmpty: true, find: "")
        var byName: [String: ElvisCatalog.MetaRow] = [:]
        for r in all where byName[r.name] == nil { byName[r.name] = r }
        var out: [Node] = []
        // Elvis ID, always first
        let ids = paths.compactMap { cat.ref($0)?.id }
        let idValue = Set(ids).count == 1 ? (ids.first ?? "") : (ids.isEmpty ? "" : ElvisMetaPins.multiple)
        out.append(Node(.id, "Elvis ID", value: idValue, editable: false))
        // the pinned fields
        let low = q.trimmingCharacters(in: .whitespaces).lowercased()
        let pinned = pins.compactMap { name -> Node? in
            let r = byName[name]
            let v = r?.value ?? ""
            if !low.isEmpty && !name.lowercased().contains(low) && !v.lowercased().contains(low) { return nil }
            return Node(.field, name, value: v, fileFields: r?.fileFields ?? false, editable: r?.editable ?? true, pinnedCopy: true)
        }
        let pinHeader = Node(.pinnedHeader, "Pinned")
        pinHeader.children = pinned
        if !pins.isEmpty { out.append(pinHeader) }
        // the categories, in the definitions' order
        var current: Node? = nil
        for r in rows {
            let c = r.category.isEmpty ? "Other" : r.category
            if current?.title != c {
                let h = Node(.header, c)
                out.append(h)
                current = h
            }
            current?.children.append(Node(.field, r.name, value: r.value, fileFields: r.fileFields, editable: r.editable))
        }
        roots = out
        updateSub()
        note.isHidden = !(rows.isEmpty && pinned.isEmpty)
        note.stringValue = low.isEmpty ? "Elvis has no values for this." : "No field matches."
        flatten()
    }

    /// The rows from the roots: a category's fields only while it is open (all open while Find has text).
    private func flatten() {
        let shut = find.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? collapsed : []
        var out: [Node] = []
        for n in roots {
            out.append(n)
            if (n.kind == .header || n.kind == .pinnedHeader) && !shut.contains(n.title) { out += n.children }
        }
        rows = out
        outline.reloadData()
    }

    private func isOpen(_ n: Node) -> Bool {
        return !find.stringValue.trimmingCharacters(in: .whitespaces).isEmpty || !collapsed.contains(n.title)
    }

    private func updateSub() {
        guard let first = paths.first, let r = ElvisCatalog.shared.ref(first) else { sub.stringValue = ""; return }
        var t = paths.count == 1 ? r.elvisPath : "\(paths.count) assets"
        if !ElvisCatalog.shared.archivedField.isEmpty && paths.count == 1 {
            t += r.archived ? "\n\u{1F4FC} Archived (on tape): fields marked * can't be changed until it is restored." : ""
        }
        if !r.checkedOutBy.isEmpty && paths.count == 1 { t += "\n\u{1F512} Checked out by \(r.checkedOutBy)" }
        t += "\n* also written into the file  \u{00B7}  \u{1F512} not editable in Elvis  \u{00B7}  read-only for now"
        sub.stringValue = ElvisMetaTool.breakable(t)
    }

    @objc private func reload(_ sender: Any?) { if !record.isEmpty { rebuild() } }
    func controlTextDidChange(_ obj: Notification) { reload(nil) }

    @objc private func optionChanged(_ sender: Any?) {
        UserDefaults.standard.set(emptyBox.state == .on, forKey: "elvis.meta.showEmpty")
        UserDefaults.standard.set(longBox.state == .on, forKey: "elvis.meta.showLong")
        reload(nil)
    }

    @objc private func foldAll(_ sender: Any?) {
        let heads = roots.filter { $0.kind == .header || $0.kind == .pinnedHeader }
        collapsed = heads.contains { !collapsed.contains($0.title) } ? Set(heads.map { $0.title }) : []
        flatten()
    }

    @objc private func clicked(_ sender: Any?) {
        let r = outline.clickedRow
        guard r >= 0, r < rows.count else { return }
        let n = rows[r]
        guard n.kind == .header || n.kind == .pinnedHeader else { return }
        var c = collapsed
        if c.contains(n.title) { c.remove(n.title) } else { c.insert(n.title) }
        collapsed = c
        flatten()
    }

    /// A name or path that may break after - _ . / as well as at spaces (a zero-width space after each); a run
    /// longer than the line breaks anywhere.
    static func breakable(_ t: String) -> String {
        var out = ""
        for ch in t {
            out.append(ch)
            if ch == "_" || ch == "." || ch == "/" || ch == "-" { out.append("\u{200B}") }
        }
        return out
    }

    @objc private func widthChanged(_ n: Notification) {
        let w = max(40, view.bounds.width - 18)
        for l in [header, sub] where l.preferredMaxLayoutWidth != w { l.preferredMaxLayoutWidth = w }
    }

    @objc private func resized(_ n: Notification) {
        outline.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<outline.numberOfRows))
    }

    // MARK: Data source and look

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        return item == nil ? rows.count : 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        return rows[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { return false }

    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { return false }


    private func shownValue(_ n: Node) -> String {
        if n.value.isEmpty { return "\u{2014}" }
        if longBox.state == .on || !find.stringValue.isEmpty || n.value.count <= ElvisMetaTool.longLimit { return n.value }
        return String(n.value.prefix(ElvisMetaTool.longLimit)) + "\u{2026}"
    }

    private static let valueFont = NSFont.systemFont(ofSize: 11)
    private static let nameFont = NSFont.systemFont(ofSize: 10)

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let n = item as? Node else { return 18 }
        if n.kind != .field && n.kind != .id { return 22 }
        // alpha.145 (user): the name above its value, as in the Elvis Browser
        let w = max(40, outline.bounds.width - ElvisMetaFieldCell.inset * 2)
        let r = (shownValue(n) as NSString).boundingRect(with: NSSize(width: w, height: 10000), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                         attributes: [.font: ElvisMetaTool.valueFont])
        return ElvisMetaFieldCell.nameHeight + max(14, ceil(r.height)) + 6
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? Node else { return nil }
        let tm = ThemeManager.shared
        if n.kind == .header || n.kind == .pinnedHeader {
            let id = NSUserInterfaceItemIdentifier("metaHeader")
            let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? ElvisMetaHeaderCell ?? ElvisMetaHeaderCell()
            cell.identifier = id
            let open = isOpen(n)
            cell.label.stringValue = (open ? "\u{25BE} " : "\u{25B8} ") + n.title + (n.kind == .pinnedHeader ? "  (drag to reorder)" : "")
            cell.label.textColor = tm.text
            cell.fill.fillColor = n.kind == .pinnedHeader ? ElvisWatermark.blue.withAlphaComponent(0.18) : tm.sidebar
            return cell
        }
        let id = NSUserInterfaceItemIdentifier("metaField")
        let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? ElvisMetaFieldCell ?? ElvisMetaFieldCell()
        cell.identifier = id
        let mark = (n.fileFields ? "* " : "") + (n.editable ? "" : "\u{1F512} ")
        cell.name.stringValue = mark + n.title
        cell.name.textColor = n.kind == .id ? tm.text : tm.secondaryText
        cell.name.font = n.kind == .id ? NSFont.boldSystemFont(ofSize: 10) : ElvisMetaTool.nameFont
        cell.value.stringValue = shownValue(n)
        cell.value.textColor = n.value.isEmpty ? tm.secondaryText.withAlphaComponent(0.6) : (n.value == ElvisMetaPins.multiple ? tm.secondaryText : tm.text)
        cell.value.font = ElvisMetaTool.valueFont
        cell.toolTip = n.value.count > ElvisMetaTool.longLimit ? nil : (n.title + (n.value.isEmpty ? "" : ": " + n.value))
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let n = item as? Node else { return false }
        return n.kind == .field || n.kind == .id
    }

    // MARK: Right-click: pin, unpin, copy

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let r = outline.clickedRow
        guard r >= 0, let n = outline.item(atRow: r) as? Node, n.kind == .field || n.kind == .id else { return }
        if n.kind == .field {
            let pinned = pins.contains(n.title)
            let i = menu.addItem(withTitle: pinned ? "Unpin \u{201C}\(n.title)\u{201D}" : "Pin \u{201C}\(n.title)\u{201D} to Top", action: #selector(togglePin(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = n.title
            menu.addItem(NSMenuItem.separator())
        }
        let c = menu.addItem(withTitle: "Copy Value", action: #selector(copyValue(_:)), keyEquivalent: "")
        c.target = self
        c.representedObject = n.value
        let f = menu.addItem(withTitle: "Copy Field Name", action: #selector(copyValue(_:)), keyEquivalent: "")
        f.target = self
        f.representedObject = n.title
    }

    @objc private func togglePin(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        pins = ElvisMetaPins.toggled(pins, name)
        Log.shared?.info("Elvis Metadata: \(pins.contains(name) ? "pinned" : "unpinned") a field (\(pins.count) pinned)")
        rebuild()
    }

    @objc private func copyValue(_ sender: NSMenuItem) {
        guard let t = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t, forType: .string)
    }

    // MARK: Dragging pinned fields among themselves

    /// The rows of the pinned fields shown (an empty range just under the Pinned heading when none are).
    private var pinnedRows: Range<Int>? {
        guard let h = rows.firstIndex(where: { $0.kind == .pinnedHeader }), isOpen(rows[h]) else { return nil }
        var end = h + 1
        while end < rows.count && rows[end].pinnedCopy { end += 1 }
        return (h + 1)..<end
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let n = item as? Node, n.kind == .field, n.pinnedCopy else { return nil }
        let p = NSPasteboardItem()
        p.setString(n.title, forType: ElvisMetaTool.pinType)
        return p
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard info.draggingSource as? NSOutlineView === outline, let range = pinnedRows else { return [] }
        if item == nil, index >= range.lowerBound, index <= range.upperBound { return .move }
        if let n = item as? Node, n.pinnedCopy, let i = rows.firstIndex(where: { $0 === n }) {
            outlineView.setDropItem(nil, dropChildIndex: i)
            return .move
        }
        return []
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let names = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: ElvisMetaTool.pinType) }
        guard !names.isEmpty, let range = pinnedRows else { return false }
        // the index counts the rows shown (Find may hide some pins): translate it to the whole pinned list
        let shown = rows[range].map { $0.title }
        let k = index - range.lowerBound
        let target = k >= 0 && k < shown.count ? (pins.firstIndex(of: shown[k]) ?? pins.count) : pins.count
        pins = ElvisMetaPins.moved(pins, names, to: target)
        rebuild()
        return true
    }
}

final class ElvisMetaHeaderCell: NSTableCellView {
    let fill = FillView()
    let label = NSTextField(labelWithString: "")
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 22))
        label.font = NSFont.boldSystemFont(ofSize: 11)
        label.lineBreakMode = .byTruncatingTail
        for v in [fill, label] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            fill.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            fill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            fill.leadingAnchor.constraint(equalTo: leadingAnchor),
            fill.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}

/// alpha.145 (user): a field's name on top (small), its value under it, both the tool's full width.
final class ElvisMetaFieldCell: NSTableCellView {
    static let inset: CGFloat = 10
    static let nameHeight: CGFloat = 14
    let name = NSTextField(labelWithString: "")
    let value = NSTextField(wrappingLabelWithString: "")
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 34))
        name.lineBreakMode = .byTruncatingTail
        value.isSelectable = false
        for v in [name, value] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        for v in [name, value] { v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ElvisMetaFieldCell.inset),
            name.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ElvisMetaFieldCell.inset),
            name.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            name.heightAnchor.constraint(equalToConstant: ElvisMetaFieldCell.nameHeight),
            value.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ElvisMetaFieldCell.inset),
            value.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ElvisMetaFieldCell.inset),
            value.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 1),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}
