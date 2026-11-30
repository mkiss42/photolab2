// NameCompletion.swift  (PhotoLab P22)
// Suggestions from the face database while a person's name is typed (Faces window, Database Manager,
// Find a Person, Goodbye Drill's "only these people"): a list under the field with the people whose
// name fits (NameMatch: "bill" finds "Bob Bill Smith"). Up / Down choose, Return or Tab takes one,
// Esc closes the list, a click takes one. In a comma list only the name being typed is completed.

import AppKit

final class NameCompletion: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private weak var field: NSTextField?
    private let list: Bool
    var onReturn: (() -> Void)?
    var onChange: (() -> Void)?
    private var names: [String] = []
    private var shown: [String] = []
    private var panel: NSPanel?
    private let table = NSTableView()

    init(_ field: NSTextField, list: Bool = false) {
        self.field = field
        self.list = list
        super.init()
        field.delegate = self
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("n"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 18
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    }

    /// The text being completed and where it starts (after the last comma in a list).
    private func current() -> (prefix: String, word: String) {
        let t = field?.stringValue ?? ""
        guard list, let r = t.range(of: ",", options: .backwards) else { return ("", t) }
        return (String(t[..<r.upperBound]) + " ", String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces))
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        // The names once per editing (the database does not change while typing).
        names = Faces.shared.db.livePeople.map { $0.name }
    }

    func controlTextDidChange(_ obj: Notification) {
        if names.isEmpty { names = Faces.shared.db.livePeople.map { $0.name } }
        let w = current().word
        shown = NameMatch.suggest(w, in: names)
        if shown.count == 1 && shown[0] == w { shown = [] }
        update()
        onChange?()
    }

    func controlTextDidEndEditing(_ obj: Notification) { close() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        let open = panel?.isVisible == true && !shown.isEmpty
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)) where open:
            move(1); return true
        case #selector(NSResponder.moveUp(_:)) where open:
            move(-1); return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            if open, table.selectedRow >= 0 { take(shown[table.selectedRow]); return true }
            if commandSelector == #selector(NSResponder.insertNewline(_:)), let r = onReturn { close(); r(); return true }
            return false
        case #selector(NSResponder.cancelOperation(_:)) where open:
            close(); return true
        default:
            return false
        }
    }

    private func move(_ d: Int) {
        let r = max(0, min(shown.count - 1, table.selectedRow + d))
        table.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
        table.scrollRowToVisible(r)
    }

    private func take(_ name: String) {
        guard let f = field else { return }
        let p = current().prefix
        f.stringValue = p + name + (list ? ", " : "")
        f.currentEditor()?.selectedRange = NSRange(location: (f.stringValue as NSString).length, length: 0)
        shown = []
        close()
        onChange?()
    }

    @objc private func clicked(_ sender: Any?) {
        let r = table.clickedRow
        if r >= 0, r < shown.count { take(shown[r]) }
    }

    private func close() { panel?.orderOut(nil) }

    private func update() {
        guard let f = field, let win = f.window, !shown.isEmpty else { close(); return }
        let p = panel ?? makePanel()
        panel = p
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let r = win.convertToScreen(f.convert(f.bounds, to: nil))
        let h = CGFloat(min(shown.count, 10)) * (table.rowHeight + table.intercellSpacing.height) + 6
        p.setFrame(NSRect(x: r.minX, y: r.minY - h - 2, width: max(r.width, 220), height: h), display: true)
        if p.parent == nil { win.addChildWindow(p, ordered: .above) }
        p.orderFront(nil)
    }

    private func makePanel() -> NSPanel {
        let p = SuggestionPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 100), styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        let sc = NSScrollView()
        sc.documentView = table
        sc.hasVerticalScroller = true
        sc.borderType = .lineBorder
        p.contentView = sc
        return p
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let tf = NSTextField(labelWithString: shown[row])
        tf.lineBreakMode = .byTruncatingTail
        return tf
    }
}

/// The suggestion list never takes the keyboard from the field being typed in.
final class SuggestionPanel: NSPanel {
    override var canBecomeKey: Bool { return false }
    override var canBecomeMain: Bool { return false }
}
