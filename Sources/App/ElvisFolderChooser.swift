// ElvisFolderChooser.swift - alpha.160 (user): a PhotoLab window for choosing an Elvis folder, for a plugin
// (Turnover's "Confirm Destination" -> No). Logs in first if needed (PhotoLab's own Elvis login), opens at the
// folder proposed (or the nearest one that exists), and answers with the folder chosen on Confirm.
// Reads only: the folders are listed through ElvisCatalog (ElvisClient), nothing is made or changed.

import AppKit

final class ElvisFolderChooser: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSWindowDelegate {
    private final class Node {
        let path: String            // PhotoLab's virtual path
        let name: String
        var children: [Node]?
        var loading = false
        init(path: String, name: String) { self.path = path; self.name = name }
    }

    private static var open: [ElvisFolderChooser] = []

    private let window: NSWindow
    private let outline = NSOutlineView()
    private let pathLine = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private var confirm: NSButton!
    private let root = Node(path: ElvisCatalog.root, name: "Elvis")
    private var done: ((String?) -> Void)?
    private var revealing: [String] = []           // the proposed folder's path, top down, still to open

    /// Main thread. `start` is an Elvis path ("/Zone/Folder"); `done` gets the Elvis path chosen, or nil (Cancel).
    static func choose(title: String, message: String, start: String, done: @escaping (String?) -> Void) {
        Elvis.whenLoggedIn { ok in
            guard ok else { done(nil); return }
            let c = ElvisFolderChooser(title: title, message: message, start: start, done: done)
            open.append(c)
            c.window.center()
            NSApp.activate(ignoringOtherApps: true)
            c.window.makeKeyAndOrderFront(nil)
            c.window.layoutIfNeeded()
            c.outline.sizeLastColumnToFit()
        }
    }

    private init(title: String, message: String, start: String, done: @escaping (String?) -> Void) {
        self.done = done
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 520), styleMask: [.titled, .closable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        let tm = ThemeManager.shared
        window.title = title
        window.minSize = NSSize(width: 460, height: 360)
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.delegate = self
        let content = NSView()
        content.wantsLayer = true
        content.layer?.backgroundColor = tm.background.cgColor
        window.contentView = content

        let head = NSTextField(wrappingLabelWithString: message)
        head.font = tm.font
        head.textColor = tm.secondaryText
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        col.resizingMask = .autoresizingMask
        col.width = 560
        col.minWidth = 200
        outline.addTableColumn(col)
        // alpha.161 (user): the names were cut off until the tree was opened deep enough to resize the column -
        // the one column follows the window's width from the start
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.autoresizingMask = [.width]
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.rowHeight = 22
        outline.backgroundColor = tm.background
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked(_:))
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = false
        pathLine.font = tm.boldFont
        pathLine.textColor = tm.text
        pathLine.lineBreakMode = .byTruncatingMiddle
        status.font = tm.smallFont
        status.textColor = tm.secondaryText
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed(_:)))
        cancel.keyEquivalent = "\u{1b}"
        confirm = NSButton(title: "Confirm", target: self, action: #selector(confirmPressed(_:)))
        confirm.keyEquivalent = "\r"
        confirm.isEnabled = false
        for v in [head, scroll, pathLine, status, cancel, confirm] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            head.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            head.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            head.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            pathLine.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            pathLine.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            pathLine.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            status.topAnchor.constraint(equalTo: pathLine.bottomAnchor, constant: 4),
            status.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            status.trailingAnchor.constraint(lessThanOrEqualTo: cancel.leadingAnchor, constant: -10),
            confirm.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            confirm.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            cancel.trailingAnchor.constraint(equalTo: confirm.leadingAnchor, constant: -8),
            cancel.centerYAnchor.constraint(equalTo: confirm.centerYAnchor),
            status.centerYAnchor.constraint(equalTo: confirm.centerYAnchor, constant: -24),
            scroll.bottomAnchor.constraint(equalTo: confirm.topAnchor, constant: -58),
        ])
        // the proposed folder, top down: opened one level at a time as each loads
        var p = start.hasPrefix("/") ? start : "/" + start
        while p.hasSuffix("/") && p.count > 1 { p.removeLast() }
        var acc = ElvisCatalog.root
        revealing = p.split(separator: "/").map { part in acc += "/" + String(part); return acc }
        pathLine.stringValue = "Choose a folder"
        load(root)
    }

    // MARK: Loading (Elvis's queue; the outline on the main thread)

    private func load(_ n: Node) {
        if n.loading || n.children != nil { return }
        n.loading = true
        status.stringValue = "Reading Elvis\u{2026}"
        Elvis.queue.async { [weak self] in
            let r = ElvisCatalog.shared.listing(n.path, sort: "filename", filter: "", collections: false)
            let kids = r.entries.filter { $0.kind == .directory && ElvisCatalog.shared.ref($0.path)?.kind == .folder }
                .map { Node(path: $0.path, name: $0.name) }
            DispatchQueue.main.async {
                guard let s = self else { return }
                n.loading = false
                n.children = kids
                s.status.stringValue = r.error.map { "Elvis: \($0)" } ?? ""
                if r.error?.kind == .notLoggedIn { Elvis.sessionLost() }
                s.outline.reloadItem(n === s.root ? nil : n, reloadChildren: true)
                s.outline.sizeLastColumnToFit()
                s.continueRevealing(after: n)
            }
        }
    }

    /// Opens the next level of the proposed folder; selects the deepest one that exists.
    private func continueRevealing(after n: Node) {
        guard !revealing.isEmpty else { return }
        let next = revealing.removeFirst()
        guard let child = n.children?.first(where: { $0.path.lowercased() == next.lowercased() }) else {
            revealing = []
            if n !== root { select(n) }
            status.stringValue = "The proposed folder isn\u{2019}t in Elvis yet: this is the nearest one."
            return
        }
        if revealing.isEmpty { select(child); return }
        outline.expandItem(child)
        load(child)
    }

    private func select(_ n: Node) {
        let row = outline.row(forItem: n)
        if row >= 0 {
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outline.scrollRowToVisible(row)
        }
    }

    // MARK: Outline

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        let n = (item as? Node) ?? root
        return n.children?.count ?? 0
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        return ((item as? Node) ?? root).children![index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? Node else { return false }
        return n.children == nil || !(n.children!.isEmpty)
    }
    func outlineViewItemWillExpand(_ notification: Notification) {
        if let n = notification.userInfo?["NSObject"] as? Node { load(n) }
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? Node else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? {
            let c = NSTableCellView()
            c.identifier = id
            let img = NSImageView()
            let t = NSTextField(labelWithString: "")
            t.lineBreakMode = .byTruncatingTail
            for v in [img, t] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(v) }
            c.imageView = img
            c.textField = t
            t.font = ThemeManager.shared.font
            NSLayoutConstraint.activate([
                img.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                img.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                img.widthAnchor.constraint(equalToConstant: 16), img.heightAnchor.constraint(equalToConstant: 16),
                t.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: 6),
                t.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
                t.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        cell.textField?.stringValue = n.name
        cell.textField?.textColor = ThemeManager.shared.text
        cell.imageView?.image = NSImage(named: NSImage.folderName)
        return cell
    }
    func windowDidResize(_ notification: Notification) { outline.sizeLastColumnToFit() }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        let n = outline.item(atRow: outline.selectedRow) as? Node
        confirm.isEnabled = n != nil
        pathLine.stringValue = n.map { ElvisCatalog.elvisPath($0.path) } ?? "Choose a folder"
    }
    @objc private func doubleClicked(_ sender: Any?) {
        guard let n = outline.item(atRow: outline.clickedRow) as? Node else { return }
        if outline.isItemExpanded(n) { outline.collapseItem(n) } else { outline.expandItem(n) }
    }

    // MARK: Answer

    @objc private func confirmPressed(_ sender: Any?) {
        guard let n = outline.item(atRow: outline.selectedRow) as? Node else { return }
        finish(ElvisCatalog.elvisPath(n.path))
    }
    @objc private func cancelPressed(_ sender: Any?) { finish(nil) }
    func windowWillClose(_ notification: Notification) { finish(nil, closing: true) }

    private func finish(_ path: String?, closing: Bool = false) {
        guard let d = done else { return }
        done = nil
        App.log.info("ELVIS-30 folder chooser: \(path == nil ? "cancelled" : "folder chosen")")
        d(path)
        if !closing { window.close() }
        ElvisFolderChooser.open.removeAll { $0 === self }
    }
}
