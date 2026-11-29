// ArchivesUI.swift
// 1.0.0-alpha.22 Archives: Find Anything's indexes in PhotoLab, read-only.
//
// PhotoLab's own browsing does the work: the sidebar row "Archives" goes to the virtual place
// /.photolab-archives (ArchiveCatalog); the list loads its folders from the indexes (VirtualFolderSource),
// the thumbnail views and the Space preview show the thumbnails Find Anything stored (ImageMeta hook),
// tabs, Back/Forward/Up, the path bar, sorting, Cmd-F filter and the search field work as everywhere.
// The search field in Archives runs Find Anything's query language over the indexes.
// "Manage Indexes..." (top bar, Archives only) chooses which indexes are shown.

import AppKit

/// Startup and settings.
enum Archives {
    static let source = ArchiveFolders()
    static let queue = DispatchQueue(label: "photolab.archives", qos: .userInitiated)
    /// alpha.24: counting for Manage Indexes, never in the way of browsing.
    static let statsQueue = DispatchQueue(label: "photolab.archives.stats", qos: .utility)

    private static let sourcesKey = "archiveSources"
    private static let hiddenKey = "archiveHidden"

    static var savedSources: [ArchiveSource] {
        get {
            guard let list = UserDefaults.standard.stringArray(forKey: sourcesKey) else {
                return [ArchiveSource(kind: "library", path: ArchiveCatalog.defaultLibrary)]
            }
            return list.compactMap { ArchiveSource.decode($0) }
        }
        set { UserDefaults.standard.set(newValue.map { $0.encoded }, forKey: sourcesKey) }
    }

    static var savedHidden: Set<String> {
        get { return Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: hiddenKey) }
    }

    static func setup() {
        let cat = ArchiveCatalog.shared
        // Connected = its volume is in the mount list (never asks a server: no waiting on the main thread).
        cat.isConnected = { path in
            let reg = VolumeRegistry.shared
            let root = VolumeRegistry.volumeRoot(path)
            if root != "/" { return reg.isMounted(root) }
            return Sys.exists(path)
        }
        cat.configure(sources: savedSources, hidden: savedHidden)
        FileListController.virtualSource = source
        ArchiveSharing.shared.start()      // alpha.25: other Macs sharing theirs; share this one's if ticked
        // Read the lists once in the background, so the first visit is instant.
        queue.async {
            let all = cat.all()
            App.log.info("Archives: \(all.count) index\(all.count == 1 ? "" : "es") from \(cat.sources.count) source\(cat.sources.count == 1 ? "" : "s"), SQLite \(ArchiveDB.version)")
            // alpha.24: count the numbers Manage Indexes shows, quietly, a little after launch.
            statsQueue.asyncAfter(deadline: .now() + 20) {
                let t0 = Date()
                for ix in all { _ = ix.stats() }
                App.log.info("Archives: numbers of \(all.count) indexes counted in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            }
        }
    }

    /// After Manage Indexes changed the list: save it and show the change in every Archives pane.
    static func apply(sources: [ArchiveSource], hidden: Set<String>) {
        savedSources = sources
        savedHidden = hidden
        ArchiveCatalog.shared.configure(sources: sources, hidden: hidden)
        reloadPanes()
    }

    /// alpha.25: a Mac started or stopped sharing - refresh panes showing the top of Archives.
    static func reloadRoots() {
        for w in NSApp.windows {
            guard let c = w.windowController as? BrowserWindowController else { continue }
            for p in c.panes where p.currentPath == ArchiveCatalog.root && p.list.virtualFolder {
                p.list.reload(showHidden: false)
            }
        }
    }

    static func reloadPanes() {
        for w in NSApp.windows {
            guard let c = w.windowController as? BrowserWindowController else { continue }
            for p in c.panes where ArchiveCatalog.isArchive(p.currentPath) { p.list.reload(showHidden: false) }
        }
    }
}

/// The list's source for Archives folders: the index is read on Archives' queue, the answer comes
/// back on the main thread.
final class ArchiveFolders: VirtualFolderSource {
    func handles(_ path: String) -> Bool { return ArchiveCatalog.isArchive(path) }

    func list(_ path: String, completion: @escaping ([FileEntry], String) -> Void) {
        Archives.queue.async {
            let r = ArchiveCatalog.shared.listing(path) ?? ([], "")
            DispatchQueue.main.async { completion(r.entries, r.status) }
        }
    }

    func displayPath(_ path: String) -> String {
        return ArchiveCatalog.isArchive(path) ? ArchiveCatalog.shared.displayPath(path) : path
    }
}

// MARK: - The pane side

extension BrowserPane {
    /// The search field in Archives: Find Anything's query language over the indexes shown here
    /// (all of them at the top of Archives; inside an index, that index below the folder shown).
    func startArchiveSearch(_ q: SearchQuery) {
        var text = q.text.trimmingCharacters(in: .whitespaces)
        if !q.extensions.isEmpty { text += " type:" + q.extensions.joined(separator: ",") }
        if text.isEmpty {
            showMessage("Nothing to search for", "Type part of a name. Archives also understands Find Anything's words: type:nef  camera:z8  lens:24-70  kw:wedding  rating:4  date:2026-09")
            return
        }
        stopSearch()
        saveTabState()
        lastSummary = nil
        recursiveToken += 1
        recursiveRoot = nil
        list.showMatchColumn = false
        list.beginResults()
        search.show(true)
        search.running = true
        let scope = currentPath
        let whereText = scope == ArchiveCatalog.root ? "Archives" : ArchiveCatalog.shared.title(scope)
        window?.title = "Search: \(text)"
        searchStatus = "Searching \(whereText)\u{2026}"
        overlay.isHidden = true
        updateStatus()
        App.log.info("Archives search started (\(text.count) characters, scope \(scope == ArchiveCatalog.root ? "all" : "one index"))")
        let ticket = UUID().uuidString
        archiveSearchTicket = ticket
        Archives.queue.async { [weak self] in
            let r = ArchiveCatalog.shared.search(text, scope: scope, content: true)
            DispatchQueue.main.async {
                guard let s = self, s.archiveSearchTicket == ticket, s.list.resultsMode else { return }
                s.list.appendResults(r.entries)
                s.list.endResults()
                s.search.running = false
                s.searchStatus = r.status
                s.updateStatus()
                App.log.info("Archives search: \(r.entries.count) shown")
            }
        }
    }

    private static var tickets = [ObjectIdentifier: String]()
    var archiveSearchTicket: String? {
        get { return BrowserPane.tickets[ObjectIdentifier(self)] }
        set { BrowserPane.tickets[ObjectIdentifier(self)] = newValue }
    }

    @objc func manageArchiveIndexes(_ sender: Any?) {
        guard let w = window else { return }
        ManageIndexesWindow.show(over: w)
    }
}

// MARK: - Manage Indexes

/// Which Find Anything indexes Archives shows. Nothing here changes an index: adding reads it where it
/// is, removing only takes it off PhotoLab's list, unticking "Show" hides it.
final class ManageIndexesWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    fileprivate(set) static var current: ManageIndexesWindow?

    private struct Row {
        let ix: ArchiveIndex
        var shown: Bool
        var files = "\u{2026}"
        var indexed = "\u{2026}"
        var thumbs = "\u{2026}"
        let source: Int          // position in `sources`
    }

    private let panel: NSPanel
    private let table = NSTableView()
    private let note = NSTextField(labelWithString: "")
    private let removeButton = NSButton(title: "Remove", target: nil, action: nil)
    private var sources: [ArchiveSource]
    private var hidden: Set<String>
    private var rows: [Row] = []
    private weak var parent: NSWindow?
    private var generation = 0

    static func show(over w: NSWindow) {
        if let c = current { c.panel.makeKeyAndOrderFront(nil); return }
        let c = ManageIndexesWindow(parent: w)
        current = c
        w.beginSheet(c.panel) { _ in current = nil }
        c.reload()
    }

    private init(parent: NSWindow) {
        self.parent = parent
        sources = ArchiveCatalog.shared.sources
        hidden = ArchiveCatalog.shared.hidden
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 820, height: 460), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        super.init()
        panel.title = "Manage Indexes"
        panel.minSize = NSSize(width: 640, height: 320)
        build()
    }

    private func build() {
        guard let content = panel.contentView else { return }
        let title = NSTextField(labelWithString: "Archives shows these Find Anything indexes, read-only. Find Anything keeps scanning them; nothing here changes an index or a file.")
        title.font = NSFont.systemFont(ofSize: 12)
        title.lineBreakMode = .byWordWrapping
        title.maximumNumberOfLines = 2
        title.translatesAutoresizingMaskIntoConstraints = false
        for (id, t, w) in [("show", "Show", 44), ("name", "Name", 200), ("where", "Indexed folder", 230), ("files", "Items", 80),
                           ("indexed", "Last scan", 140), ("thumbs", "Thumbnails", 80), ("source", "From", 90)] as [(String, String, CGFloat)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = t
            c.width = w
            c.minWidth = id == "show" ? 40 : 50
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.rowHeight = 20
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        note.translatesAutoresizingMaskIntoConstraints = false
        let addLib = NSButton(title: "Add Find Anything Folder\u{2026}", target: self, action: #selector(addLibrary(_:)))
        addLib.toolTip = "A Find Anything data folder (with settings.json and indexes) - e.g. one copied from another Mac. Its indexes are read where they are."
        let addFile = NSButton(title: "Add Index File\u{2026}", target: self, action: #selector(addFile(_:)))
        addFile.toolTip = "An index exported from Find Anything (.saindex, thumbnails included) or a copied index (.sqlite3). Read where it is, never imported or changed."
        let macs = NSButton(title: "Shared Macs\u{2026}", target: self, action: #selector(sharedMacs(_:)))
        macs.toolTip = "Macs that share their Archives are found by themselves on the same network. A Mac on another part of the network (another subnet) can be typed in by name here, e.g. office-imac.local"
        removeButton.target = self
        removeButton.action = #selector(remove(_:))
        removeButton.toolTip = "Take the selected index's source off PhotoLab's list (nothing is deleted)"
        let done = NSButton(title: "Done", target: self, action: #selector(done(_:)))
        done.keyEquivalent = "\r"
        for b in [addLib, addFile, removeButton, macs, done] { b.bezelStyle = .rounded; b.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(b) }
        content.addSubview(title)
        content.addSubview(scroll)
        content.addSubview(note)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            title.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            note.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            note.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            note.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            addLib.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 10),
            addLib.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            addLib.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            addFile.centerYAnchor.constraint(equalTo: addLib.centerYAnchor),
            addFile.leadingAnchor.constraint(equalTo: addLib.trailingAnchor, constant: 8),
            removeButton.centerYAnchor.constraint(equalTo: addLib.centerYAnchor),
            removeButton.leadingAnchor.constraint(equalTo: addFile.trailingAnchor, constant: 8),
            macs.centerYAnchor.constraint(equalTo: addLib.centerYAnchor),
            macs.trailingAnchor.constraint(equalTo: done.leadingAnchor, constant: -8),
            done.centerYAnchor.constraint(equalTo: addLib.centerYAnchor),
            done.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            done.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
        ])
        updateRemove()
    }

    /// Reads the sources (in the background) and fills the table; counts follow row by row.
    private func reload() {
        generation += 1
        let gen = generation
        let srcs = sources
        let hid = hidden
        note.stringValue = "Reading the indexes\u{2026}"
        Archives.queue.async { [weak self] in
            let cat = ArchiveCatalog.shared
            cat.configure(sources: srcs, hidden: hid)
            let all = cat.all()
            let problems = cat.problems
            // Which source each index came from (ids say it: fa<tag>- library n, f- file path hash).
            var made: [Row] = []
            for ix in all {
                var src = 0
                for (n, s) in srcs.enumerated() {
                    if s.kind == "file" && ix.dbPath == s.path { src = n; break }
                    if s.kind == "library" && ix.dbPath.hasPrefix(Paths.join(s.path, "indexes") + "/") { src = n; break }
                }
                var row = Row(ix: ix, shown: !hid.contains(ix.id), source: src)
                if let st = ix.knownStats() {          // alpha.24: counted before - shown at once
                    row.files = "\(st.items)"
                    row.thumbs = st.thumbnails ? "yes" : "none"
                }
                made.append(row)
            }
            DispatchQueue.main.async {
                guard let s = self, s.generation == gen else { return }
                s.rows = made
                s.table.reloadData()
                var n = "\(made.count) index\(made.count == 1 ? "" : "es") from \(srcs.count) source\(srcs.count == 1 ? "" : "s")"
                if !problems.isEmpty { n += "  \u{00B7}  " + problems.joined(separator: "; ") }
                s.note.stringValue = n
                s.updateRemove()
                s.fillNumbers(gen)
            }
        }
    }

    /// alpha.24: item counts and last scans. Known numbers show at once; the rest are counted on
    /// Archives' low-priority queue, so browsing Archives never waits for them (closing the window or
    /// changing the list stops the counting).
    private func fillNumbers(_ gen: Int) {
        let snapshot = rows.map { $0.ix }
        Archives.statsQueue.async { [weak self] in
            for (i, ix) in snapshot.enumerated() {
                var stillWanted = false
                DispatchQueue.main.sync { stillWanted = self != nil && self!.generation == gen && ManageIndexesWindow.current === self }
                if !stillWanted { return }
                let st = ix.stats()
                let when = ArchiveCatalog.dateText(ix.lastScan)
                DispatchQueue.main.async {
                    guard let s = self, s.generation == gen, i < s.rows.count, s.rows[i].ix === ix else { return }
                    s.rows[i].files = "\(st.items)"
                    s.rows[i].indexed = when
                    s.rows[i].thumbs = st.thumbnails ? "yes" : "none"
                    s.table.reloadData(forRowIndexes: IndexSet(integer: i), columnIndexes: IndexSet(integersIn: 0..<s.table.numberOfColumns))
                }
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { return rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn, row < rows.count else { return nil }
        let r = rows[row]
        if col.identifier.rawValue == "show" {
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleShown(_:)))
            b.state = r.shown ? .on : .off
            b.tag = row
            b.toolTip = "Show this index in Archives"
            return b
        }
        let t = NSTextField(labelWithString: "")
        t.lineBreakMode = .byTruncatingMiddle
        switch col.identifier.rawValue {
        case "name": t.stringValue = r.ix.name
        case "where":
            t.stringValue = r.ix.rootPath.isEmpty ? "(not recorded)" : r.ix.rootPath
            t.toolTip = t.stringValue + (ArchiveCatalog.shared.isOnline(r.ix) ? "  -  connected now" : "  -  not connected now")
            t.textColor = ArchiveCatalog.shared.isOnline(r.ix) ? .labelColor : .secondaryLabelColor
        case "files": t.stringValue = r.files; t.alignment = .right
        case "indexed": t.stringValue = r.indexed
        case "thumbs": t.stringValue = r.thumbs; t.alignment = .right
        default: t.stringValue = r.ix.sourceLabel
        }
        return t
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateRemove() }

    private func updateRemove() {
        removeButton.isEnabled = table.selectedRow >= 0 && table.selectedRow < rows.count
    }

    @objc private func toggleShown(_ sender: NSButton) {
        let i = sender.tag
        guard i < rows.count else { return }
        rows[i].shown = sender.state == .on
        if rows[i].shown { hidden.remove(rows[i].ix.id) } else { hidden.insert(rows[i].ix.id) }
    }

    @objc private func addLibrary(_ sender: Any?) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.message = "Choose a Find Anything data folder (it holds settings.json and an \"indexes\" folder)."
        p.directoryURL = URL(fileURLWithPath: Paths.parent(ArchiveCatalog.defaultLibrary))
        p.beginSheetModal(for: panel) { [weak self] resp in
            guard let s = self, resp == .OK, let u = p.url else { return }
            let src = ArchiveSource(kind: "library", path: u.path)
            if s.sources.contains(src) { NSSound.beep(); return }
            s.sources.append(src)
            s.reload()
        }
    }

    @objc private func addFile(_ sender: Any?) {
        let p = NSOpenPanel()
        p.canChooseDirectories = false
        p.canChooseFiles = true
        p.allowsMultipleSelection = true
        p.allowedFileTypes = ["saindex", "sqlite3"]
        p.message = "Choose index files exported from Find Anything (.saindex) or copied (.sqlite3)."
        p.beginSheetModal(for: panel) { [weak self] resp in
            guard let s = self, resp == .OK else { return }
            for u in p.urls {
                let src = ArchiveSource(kind: "file", path: u.path)
                if !s.sources.contains(src) { s.sources.append(src) }
            }
            s.reload()
        }
    }

    @objc private func remove(_ sender: Any?) {
        let i = table.selectedRow
        guard i >= 0, i < rows.count, rows[i].source < sources.count else { return }
        let src = sources[rows[i].source]
        let count = rows.filter { $0.source == rows[i].source }.count
        if src.kind == "library" && count > 1 {
            let a = NSAlert()
            a.messageText = "Remove all \(count) indexes of this Find Anything folder from Archives?"
            a.informativeText = "Nothing is deleted: Find Anything and its indexes stay as they are. To hide just this one, untick Show instead. Add Find Anything Folder\u{2026} brings them back."
            a.addButton(withTitle: "Remove")
            a.addButton(withTitle: "Cancel")
            a.beginSheetModal(for: panel) { [weak self] r in
                guard r == .alertFirstButtonReturn, let s = self else { return }
                s.sources.removeAll { $0 == src }
                s.reload()
            }
            return
        }
        sources.removeAll { $0 == src }
        reload()
    }

    /// alpha.25: Macs on another subnet, typed in by name (the others are found by themselves).
    @objc private func sharedMacs(_ sender: Any?) {
        let a = NSAlert()
        a.messageText = "Shared Macs on other parts of the network"
        a.informativeText = "Macs sharing their Archives on this part of the network show up by themselves (\"On <Mac>\" in Archives). For a Mac elsewhere on the office network, type its name, e.g. office-imac.local - several separated by commas."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = ArchiveSharing.shared.typedMacs.joined(separator: ", ")
        field.placeholderString = "office-imac.local"
        a.accessoryView = field
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: panel) { r in
            guard r == .alertFirstButtonReturn else { return }
            let names = field.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.contains(" ") && !$0.contains("/") }
            ArchiveSharing.shared.typedMacs = names
            App.log.info("Archives: \(names.count) Mac(s) typed in")
        }
    }

    @objc private func done(_ sender: Any?) {
        Archives.apply(sources: sources, hidden: hidden)
        App.log.info("Archives: \(sources.count) source\(sources.count == 1 ? "" : "s"), \(hidden.count) hidden")
        parent?.endSheet(panel)
    }
}
