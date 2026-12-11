// CompareFoldersWindow.swift
// Compare two folders: what is only on one side, what differs (size, date or contents), what is the same.
// Read-only. Double-click a row to show the item in its pane; Copy Report gives plain numbered text.
// alpha.155 (user: Compare Trees): either side may be an Elvis folder - matched by name, and by size if asked
// (never by date: Elvis's dates are its own); Upload Missing sends what is only on the drive into the matching
// Elvis folders (one question, as every upload). Nothing is ever removed or moved, on either side.

import AppKit

final class CompareFoldersWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static var open: [CompareFoldersWindow] = []
    private let left: String
    private let right: String
    private weak var pane: BrowserPane?
    private var result: CompareResult?
    private var shown: [CompareRow] = []
    private let cancel = AtomicInt()
    private var running = false

    private let subfolders = NSButton(checkboxWithTitle: "Include subfolders", target: nil, action: nil)
    private let contents = NSButton(checkboxWithTitle: "Compare contents byte for byte (slower)", target: nil, action: nil)
    private let sizes = NSButton(checkboxWithTitle: "Compare sizes too (Elvis's file size)", target: nil, action: nil)
    private var uploadButton: NSButton!
    private var leftElvis: Bool { return ElvisCatalog.isElvis(left) }
    private var rightElvis: Bool { return ElvisCatalog.isElvis(right) }
    private var anyElvis: Bool { return leftElvis || rightElvis }
    private let filter = NSPopUpButton(frame: .zero, pullsDown: false)
    private let status = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private var runButton: NSButton!

    /// From a pane: compare its folder with the next pane's folder (or a chosen folder).
    static func show(from pane: BrowserPane) {
        let left = pane.currentPath
        var right = pane.otherPane?.currentPath
        if right == nil || right == left {
            guard let u = FolderChooser.choose(title: "Compare Folders", prompt: "Compare", start: left,
                                               message: "Compare \"\(Paths.lastComponent(left))\" with which folder?") else { return }
            right = u
        }
        guard let r = right else { return }
        for p in [left, r] where VirtualPlaces.isVirtual(p) {
            if !ElvisCatalog.isElvis(p) { ElvisTransfer.tell("Can't compare here", "Compare Folders works on folders on a drive and on Elvis folders."); return }
            if p == ElvisCatalog.root { ElvisTransfer.tell("Open an Elvis folder first", "Elvis as a whole is too big to compare: open the folder to compare in the pane."); return }
        }
        let c = CompareFoldersWindow(left: left, right: r, pane: pane)
        open.append(c)
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
        c.run(nil)
    }

    private init(left: String, right: String, pane: BrowserPane) {
        self.left = left
        self.right = right
        self.pane = pane
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Compare \u{201C}\(CompareFoldersWindow.name(left))\u{201D} with \u{201C}\(CompareFoldersWindow.name(right))\u{201D}"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 640, height: 360)
        super.init(window: w)
        w.delegate = self
        build()
        w.center()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private static func name(_ p: String) -> String {
        return ElvisCatalog.isElvis(p) ? ElvisCatalog.shared.title(p) : Paths.lastComponent(p)
    }

    private static func shown(_ p: String) -> String {
        return ElvisCatalog.isElvis(p) ? "Elvis " + ElvisCatalog.shared.displayPath(p) : p
    }

    private func build() {
        guard let content = window?.contentView else { return }
        window?.appearance = ThemeManager.shared.appearance
        let l1 = NSTextField(labelWithString: "Left:  \(CompareFoldersWindow.shown(left))")
        let l2 = NSTextField(labelWithString: "Right: \(CompareFoldersWindow.shown(right))")
        contents.isHidden = anyElvis
        sizes.isHidden = !anyElvis
        sizes.toolTip = "Off: matched by name only. On: a file whose size differs from Elvis's shows as Different."
        uploadButton = NSButton(title: "Upload Missing to Elvis\u{2026}", target: self, action: #selector(uploadMissing(_:)))
        uploadButton.toolTip = "What is only on the drive, uploaded into the matching Elvis folders (asked first; nothing in Elvis is replaced, moved or removed)"
        uploadButton.isHidden = leftElvis == rightElvis
        uploadButton.isEnabled = false
        for l in [l1, l2] { l.lineBreakMode = .byTruncatingMiddle; l.font = NSFont.systemFont(ofSize: 11) }
        subfolders.state = .on
        runButton = NSButton(title: "Compare", target: self, action: #selector(run(_:)))
        let stop = NSButton(title: "Stop", target: self, action: #selector(stop(_:)))
        filter.addItems(withTitles: ["All differences", "Only in left", "Only in right", "Different", "Same", "Everything"])
        filter.target = self
        filter.action = #selector(refilter(_:))
        let copy = NSButton(title: "Copy Report", target: self, action: #selector(copyReport(_:)))
        let opts = NSStackView(views: [subfolders, contents, sizes, runButton, stop])
        opts.orientation = .horizontal
        opts.spacing = 12
        let bottom = NSStackView(views: [filter, status, uploadButton, copy])
        bottom.orientation = .horizontal
        bottom.spacing = 12
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(rawValue: 200), for: .horizontal)

        for (id, title, w) in [("status", "", 150.0), ("path", "Item", 380.0), ("left", "Left", 160.0), ("right", "Right", 160.0)] {
            let c = NSTableColumn(identifier: itemID(id))
            c.title = title
            c.width = CGFloat(w)
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.target = self
        table.doubleAction = #selector(reveal(_:))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let stack = NSStackView(views: [l1, l2, opts, scroll, bottom])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        content.addSubview(stack)
        stack.pinEdges(to: content, top: 12, left: 14, bottom: 12, right: 14)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        bottom.translatesAutoresizingMaskIntoConstraints = false
        bottom.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    @objc func run(_ sender: Any?) {
        if running { return }
        running = true
        runButton.isEnabled = false
        cancel.value = 0
        uploadButton.isEnabled = false
        let rec = subfolders.state == .on, cont = contents.state == .on && !anyElvis
        let flag = cancel
        let (l, r) = (left, right)
        let elvis = anyElvis, bySize = !anyElvis || sizes.state == .on
        status.stringValue = "Comparing\u{2026}"
        let go = {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let cancelled = { flag.value != 0 }
                let readElvis: (String) -> FolderReadResult = { ElvisCatalog.shared.folderForCompare($0, isCancelled: cancelled) }
                let res = FolderCompare.compare(l, r, recursive: rec, checkContents: cont, isCancelled: cancelled,
                                                readLeft: ElvisCatalog.isElvis(l) ? readElvis : nil, readRight: ElvisCatalog.isElvis(r) ? readElvis : nil,
                                                sizes: bySize, dates: !elvis) { n in
                    DispatchQueue.main.async { self?.status.stringValue = "Comparing\u{2026} \(n) folder\(n == 1 ? "" : "s")" }
                }
                self?.finished(res, l, r)
            }
        }
        if !elvis { go(); return }
        Elvis.whenLoggedIn { [weak self] ok in
            guard let s = self else { return }
            if ok { go(); return }
            s.running = false
            s.runButton.isEnabled = true
            s.status.stringValue = "Not logged in to Elvis - nothing compared."
        }
    }

    private func finished(_ res: CompareResult, _ l: String, _ r: String) {
        do {
            DispatchQueue.main.async { [weak self] in
                guard let s = self else { return }
                s.running = false
                s.runButton.isEnabled = true
                s.result = res
                App.log.info("Compare folders: \(l) vs \(r): \(res.count(.onlyLeft)) only left, \(res.count(.onlyRight)) only right, \(res.count(.different)) different, \(res.count(.same)) same")
                s.refilter(nil)
                s.uploadButton.isEnabled = !s.missingOnDrive().isEmpty
            }
        }
    }

    /// The rows only on the drive side (a folder only there counts once, with all it holds).
    private func missingOnDrive() -> [CompareRow] {
        guard let r = result, leftElvis != rightElvis else { return [] }
        let want: CompareStatus = leftElvis ? .onlyRight : .onlyLeft
        return r.rows.filter { $0.status == want && ($0.left ?? $0.right) != nil }
    }

    /// alpha.155 (user): Compare Trees' first action - what is only on the drive goes up into the matching Elvis folders.
    @objc private func uploadMissing(_ sender: Any?) {
        guard let p = pane else { return }
        let rows = missingOnDrive()
        guard !rows.isEmpty else { NSSound.beep(); return }
        let elvisRoot = leftElvis ? left : right
        var groups: [(sources: [String], dest: String)] = []
        for row in rows {
            guard let e = leftElvis ? row.right : row.left else { continue }
            let relDir = row.relPath.contains("/") ? String(row.relPath[..<row.relPath.range(of: "/", options: .backwards)!.lowerBound]) : ""
            let dest = relDir.isEmpty ? elvisRoot : Paths.join(elvisRoot, relDir)
            if let i = groups.firstIndex(where: { $0.dest == dest }) { groups[i].sources.append(e.path) } else { groups.append((sources: [e.path], dest: dest)) }
        }
        App.log.info("Compare: upload missing - \(rows.count) item(s) into \(groups.count) Elvis folder(s)")
        ElvisTransfer.uploadMissing(groups, root: elvisRoot, from: p)
    }

    @objc private func stop(_ sender: Any?) {
        cancel.value = 1
    }

    @objc private func refilter(_ sender: Any?) {
        guard let r = result else { return }
        switch filter.indexOfSelectedItem {
        case 1: shown = r.rows.filter { $0.status == .onlyLeft }
        case 2: shown = r.rows.filter { $0.status == .onlyRight }
        case 3: shown = r.rows.filter { $0.status == .different }
        case 4: shown = r.rows.filter { $0.status == .same }
        case 5: shown = r.rows
        default: shown = r.rows.filter { $0.status != .same }
        }
        table.reloadData()
        var t = "\(r.count(.onlyLeft)) only in left \u{00B7} \(r.count(.onlyRight)) only in right \u{00B7} \(r.count(.different)) different \u{00B7} \(r.count(.same)) same"
        if !r.problems.isEmpty { t += " \u{00B7} \(r.problems.count) unreadable" }
        if r.cancelled { t += " \u{00B7} stopped before the end" }
        status.stringValue = t
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return shown.count }

    private func describe(_ e: FileEntry?) -> String {
        guard let e = e else { return "\u{2014}" }
        if e.kind == .directory { return "folder" }
        return "\(Listing.sizeText(e.size))  \(InspectorController.dateText(e.modified))"
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn, row < shown.count else { return nil }
        let r = shown[row]
        let f = NSTextField(labelWithString: "")
        f.lineBreakMode = .byTruncatingMiddle
        switch col.identifier.rawValue {
        case "status":
            f.stringValue = CompareStatus.titles[r.status.rawValue] + (r.why.isEmpty ? "" : " (\(r.why))")
            f.textColor = r.status == .same ? NSColor.secondaryLabelColor : (r.status == .different ? NSColor.systemOrange : NSColor.systemBlue)
        case "path": f.stringValue = r.relPath
        case "left": f.stringValue = describe(r.left)
        default: f.stringValue = describe(r.right)
        }
        return f
    }

    /// Double-click: show the item in the pane (left side if it exists there, else right).
    @objc private func reveal(_ sender: Any?) {
        let i = table.clickedRow
        guard i >= 0, i < shown.count, let p = pane else { return }
        guard let e = shown[i].left ?? shown[i].right else { return }
        p.navigate(to: Paths.parent(e.path), select: [e.name])
        p.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func copyReport(_ sender: Any?) {
        guard let r = result else { return }
        let text = FolderCompare.report(r, left: left, right: right, recursive: subfolders.state == .on, checkContents: contents.state == .on)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    func windowWillClose(_ notification: Notification) {
        cancel.value = 1
        window?.delegate = nil
        DispatchQueue.main.async {
            CompareFoldersWindow.open = CompareFoldersWindow.open.filter { $0 !== self }
        }
    }
}
