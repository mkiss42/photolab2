// UndoHistory.swift - alpha.142 (user): Edit > Undo History... - the file changes PhotoLab made in this session
// (renames, moves, Trash, copies, new folders, labels, metadata, capture times), newest first. Any of them can be
// undone on its own, and redone; when a later change still in effect touched the same items, the list says which
// one to undo first (UndoTouch.blocker) and does nothing. Each window's own Cmd-Z keeps working: a change undone
// from the list is skipped there with a note instead of being undone twice. Undo runs off the main thread, the
// same checked way as Cmd-Z (FileOperations.undo).

import AppKit

final class UndoHistory: NSObject {
    static let shared = UndoHistory()

    final class Entry {
        let id: Int
        let date: Date
        let name: String
        var record: UndoRecord       // what undoing it now does (after an undo: what redoes it)
        var inEffect = true          // false once undone
        var generation = 0           // bumps on every undo/redo, wherever it came from
        var busy = false
        init(id: Int, name: String, record: UndoRecord) { self.id = id; self.date = Date(); self.name = name; self.record = record }
    }

    private(set) var entries: [Entry] = []      // oldest first
    private var nextID = 1
    private let limit = 300
    private var window: UndoHistoryWindow?

    /// A new change (from a window's or the Desktop's registerUndo). Returns its id and generation for the
    /// window's own Cmd-Z.
    func add(_ record: UndoRecord) -> (id: Int, generation: Int) {
        let e = Entry(id: nextID, name: record.actionName, record: record)
        nextID += 1
        entries.append(e)
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
        window?.reload()
        return (e.id, 0)
    }

    func entry(_ id: Int) -> Entry? { return entries.first { $0.id == id } }

    /// Is a window's Undo/Redo for this change still the current one (not done from the list meanwhile)?
    func isCurrent(_ id: Int, generation: Int) -> Bool {
        guard let e = entry(id) else { return true }     // fell off the list: the window's own step stands
        return e.generation == generation && !e.busy
    }

    /// A window's Cmd-Z (or Cmd-Shift-Z) did it: the entry flips. Returns the new generation.
    func flipped(_ id: Int, next: UndoRecord?) -> Int {
        guard let e = entry(id) else { return 0 }
        e.inEffect.toggle()
        e.generation += 1
        if let n = next { e.record = n }
        window?.reload()
        return e.generation
    }

    /// The change that has to be undone first, or nil.
    func blocker(for id: Int) -> Entry? {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let list = entries.map { (paths: UndoTouch.paths($0.record), inEffect: $0.inEffect) }
        return UndoTouch.blocker(i, list).map { entries[$0] }
    }

    /// Undo (or redo) one change from the list.
    func toggle(_ id: Int, from parent: NSWindow?) {
        guard let e = entry(id), !e.busy else { NSSound.beep(); return }
        if let b = blocker(for: id) {
            let a = NSAlert()
            a.messageText = "\(e.name) can't be \(e.inEffect ? "undone" : "redone") yet"
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss"
            a.informativeText = "A later change touched the same items: \(b.name) at \(f.string(from: b.date)). Undo that one first. Nothing was changed."
            a.runModal()
            return
        }
        e.busy = true
        window?.reload()
        let record = e.record, name = e.name, undoing = e.inEffect
        if case .metadata(let items) = record { PhotoFactsStore.shared.forget(items.map { $0.image }) }
        DispatchQueue.global(qos: .userInitiated).async {
            var next: UndoRecord?
            var failure: String?
            do { next = try App.ops.undo(record) } catch { failure = (error as? FileOpError)?.description ?? "\(error)" }
            DispatchQueue.main.async {
                e.busy = false
                if let why = failure {
                    App.log.warn("W-UNDO-1 Undo History: \(undoing ? "undo" : "redo") of \(name) failed")
                    let a = NSAlert()
                    a.messageText = "\(name) could not be \(undoing ? "undone" : "redone")"
                    a.informativeText = why
                    a.runModal()
                    self.window?.reload()
                    return
                }
                App.log.info("Undo History: \(name) \(undoing ? "undone" : "redone")")
                _ = self.flipped(id, next: next)
                let folders = Array(Set(UndoTouch.paths(record).map { Paths.parent($0) }))
                NotificationCenter.default.post(name: .findFoldersChanged, object: nil, userInfo: ["folders": folders])
            }
        }
    }

    func showWindow() {
        if window == nil { window = UndoHistoryWindow() }
        window?.show()
    }
}

final class UndoHistoryWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private var panel: NSPanel?
    private let table = NSTableView()
    private let button = NSButton(title: "Undo", target: nil, action: nil)
    private let note = NSTextField(labelWithString: "")
    private var rows: [UndoHistory.Entry] { return UndoHistory.shared.entries.reversed() }

    func show() {
        if panel == nil { build() }
        reload()
        panel?.makeKeyAndOrderFront(nil)
    }

    private func build() {
        let tm = ThemeManager.shared
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                        backing: .buffered, defer: false)
        p.title = "Undo History"
        p.isFloatingPanel = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.appearance = tm.appearance
        p.backgroundColor = tm.sidebar
        p.minSize = NSSize(width: 420, height: 240)
        p.delegate = self
        for (id, title, w) in [("time", "Time", 70.0), ("what", "Change", 230.0), ("items", "Items", 60.0), ("state", "", 120.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title
            c.width = CGFloat(w)
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.target = self
        table.doubleAction = #selector(toggle(_:))
        let sv = NSScrollView(frame: NSRect(x: 0, y: 50, width: 560, height: 370))
        sv.autoresizingMask = [.width, .height]
        sv.hasVerticalScroller = true
        sv.documentView = table
        button.target = self
        button.action = #selector(toggle(_:))
        button.bezelStyle = .rounded
        button.frame = NSRect(x: 560 - 132, y: 10, width: 120, height: 30)
        button.autoresizingMask = [.minXMargin]
        note.frame = NSRect(x: 14, y: 17, width: 400, height: 16)
        note.autoresizingMask = [.width]
        note.font = tm.smallFont
        note.textColor = tm.secondaryText
        note.lineBreakMode = .byTruncatingTail
        p.contentView?.addSubview(sv)
        p.contentView?.addSubview(button)
        p.contentView?.addSubview(note)
        p.center()
        panel = p
    }

    func reload() {
        guard panel != nil else { return }
        let sel = table.selectedRow >= 0 && table.selectedRow < rows.count ? rows[table.selectedRow].id : nil
        table.reloadData()
        if let id = sel, let i = rows.firstIndex(where: { $0.id == id }) { table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false) }
        updateButton()
    }

    private func updateButton() {
        let r = table.selectedRow
        guard r >= 0 && r < rows.count else {
            button.title = "Undo"
            button.isEnabled = false
            note.stringValue = rows.isEmpty ? "No changes yet in this session." : "Select a change. Double-click undoes (or redoes) it."
            return
        }
        let e = rows[r]
        button.title = e.inEffect ? "Undo" : "Redo"
        button.isEnabled = !e.busy
        if let b = UndoHistory.shared.blocker(for: e.id) {
            note.stringValue = "Undo \u{201C}\(b.name)\u{201D} (later) first: it touched the same items."
        } else {
            note.stringValue = e.inEffect ? "Undoing it leaves the other changes as they are." : "Undone. Redo makes the change again."
        }
    }

    @objc private func toggle(_ sender: Any?) {
        let r = table.selectedRow
        guard r >= 0 && r < rows.count else { return }
        UndoHistory.shared.toggle(rows[r].id, from: panel)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < rows.count, let id = tableColumn?.identifier.rawValue else { return nil }
        let e = rows[row]
        let tm = ThemeManager.shared
        let f = NSTextField(labelWithString: "")
        f.lineBreakMode = .byTruncatingTail
        f.textColor = e.inEffect ? tm.text : tm.secondaryText
        switch id {
        case "time":
            let d = DateFormatter()
            d.dateFormat = "HH:mm:ss"
            f.stringValue = d.string(from: e.date)
        case "what":
            f.stringValue = e.name
            f.toolTip = UndoTouch.paths(e.record).prefix(12).joined(separator: "\n")
        case "items":
            f.stringValue = String(UndoTouch.count(e.record))
        default:
            f.stringValue = e.busy ? "working\u{2026}" : (e.inEffect ? "" : "undone")
            f.textColor = tm.secondaryText
        }
        return f
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButton() }
}
