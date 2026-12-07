// FolderChooser.swift - PhotoLab's own chooser (alpha.60), used everywhere PhotoLab used to open the
// system's open/save panels (the user, 2026-11-30: "whenever PhotoLab would normally open a
// system-standard directory Finder window, this needs to be replaced with a PhotoLab-native window").
// It chooses a folder, one or more files (of given types), or where to save a file (a folder and a name).
// Places on the left as in the sidebar (Favorites, Devices, Network, home folders); the chosen place's
// contents on the right, opened one level at a time. Every folder is listed off the main thread (rule 4:
// a slow share never stops PhotoLab); New Folder goes through FileOperations. Plugins reach it through
// host.choose / host.chooseFolder.

import AppKit

final class FolderChooser: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate, NSWindowDelegate, NSTextFieldDelegate {
    struct Options {
        var title = "Choose a Folder"
        var prompt = "Choose"
        var message = ""
        var start: String? = nil
        var folders = true              // folders can be chosen
        var files = false               // files can be chosen
        var types: [String] = []        // file extensions (any case); empty = any file
        var multiple = false
        var saveName: String? = nil     // save mode: the name field, filled with this
        var canCreateFolders = true
        init() {}
    }

    final class Node {
        let path: String
        let name: String
        let isFolder: Bool              // a folder you can open (not a package such as an .app)
        var children: [Node]?           // nil = not listed yet
        var loading = false
        init(_ path: String, folder: Bool) {
            self.path = path
            let n = Paths.lastComponent(path)
            name = n.isEmpty ? path : n
            isFolder = folder
        }
    }

    private enum Place { case header(String), place(String, String) }

    static let packages: Set<String> = ["app", "photolabplugin", "bundle", "framework", "plugin", "lrdata", "photoslibrary", "pkg", "rtfd", "fcpbundle", "cocatalog"]

    private let o: Options
    private let window: NSWindow
    private let placesTable = NSTableView()
    private let outline = NSOutlineView()
    private let pathLabel = NSTextField(labelWithString: "")
    private let rootLabel = NSTextField(labelWithString: "")
    private let nameField = NSTextField(string: "")
    private var chooseButton: NSButton!
    private var upButton: NSButton!
    private var places: [Place] = []
    private var root: Node
    private var chosen: [String] = []
    private let queue = DispatchQueue(label: "photolab.folderchooser", qos: .userInitiated, attributes: .concurrent)

    // MARK: entry points (main thread; modal)

    /// One folder, or nil.
    static func choose(title: String, prompt: String, start: String?, message: String = "") -> String? {
        var o = Options()
        o.title = title; o.prompt = prompt; o.start = start; o.message = message
        return run(o).first
    }

    /// One or more files (of `types`), or [] when cancelled.
    static func chooseFiles(title: String, prompt: String = "Open", message: String = "", start: String? = nil, types: [String] = [],
                            multiple: Bool = false, foldersToo: Bool = false) -> [String] {
        var o = Options()
        o.title = title; o.prompt = prompt; o.message = message; o.start = start; o.types = types
        o.multiple = multiple; o.files = true; o.folders = foldersToo
        return run(o)
    }

    /// Where to save: the full path of the new file, or nil. Never a file that exists: when the name is
    /// taken the user is offered Keep Both (a free name, "name 2").
    static func saveFile(title: String, prompt: String = "Save", message: String = "", start: String? = nil, name: String) -> String? {
        var o = Options()
        o.title = title; o.prompt = prompt; o.message = message; o.start = start; o.saveName = name
        return run(o).first
    }

    static func folderOptions(_ title: String, prompt: String = "Choose", message: String = "", start: String? = nil) -> Options {
        var o = Options()
        o.title = title; o.prompt = prompt; o.message = message; o.start = start
        return o
    }

    static func fileOptions(_ title: String, prompt: String = "Open", message: String = "", start: String? = nil, types: [String] = [],
                            multiple: Bool = false, foldersToo: Bool = false) -> Options {
        var o = folderOptions(title, prompt: prompt, message: message, start: start)
        o.files = true; o.folders = foldersToo; o.types = types; o.multiple = multiple
        return o
    }

    static func run(_ o: Options) -> [String] {
        let c = FolderChooser(o)
        return c.runModal()
    }

    /// For the places that used the panels as sheets: the answer comes back on the main thread.
    static func begin(_ o: Options, _ done: @escaping ([String]) -> Void) {
        onMain { done(run(o)) }
    }

    /// alpha.64 (user: "won't show subfolders when you try and navigate"): work handed back to the main
    /// thread goes through the main run loop, in the modal mode too. The main DISPATCH queue is not
    /// drained while the chooser runs inside a main-queue block (a plugin's request, a former sheet), so
    /// folder listings sent with DispatchQueue.main.async never arrived until the window was closed.
    static let modes: [RunLoop.Mode] = [.default, .modalPanel, .eventTracking]
    static func onMain(_ block: @escaping () -> Void) {
        RunLoop.main.perform(inModes: modes, block: block)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// Runs `o` on the main thread from any other thread and waits for the answer (plugin requests).
    static func runFromBackground(_ o: Options) -> [String] {
        var out: [String] = []
        let sem = DispatchSemaphore(value: 0)
        onMain { out = run(o); sem.signal() }
        sem.wait()
        return out
    }

    // MARK: building

    private init(_ o: Options) {
        self.o = o
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 520), styleMask: [.titled, .closable, .resizable],
                          backing: .buffered, defer: false)
        let fm = FileManager.default
        var start = (o.start?.isEmpty == false ? o.start! : (UserDefaults.standard.string(forKey: "chooserLastFolder") ?? NSHomeDirectory()))
        var isDir: ObjCBool = false
        // A start that is a file opens its folder with the file selected; a missing one, the home folder.
        if !fm.fileExists(atPath: start, isDirectory: &isDir) { start = NSHomeDirectory(); isDir = true }
        let startIsFolder = isDir.boolValue && !FolderChooser.packages.contains(Paths.fileExtension(start).lowercased())
        let rootPath: String
        if o.saveName != nil || (o.files && startIsFolder) { rootPath = startIsFolder ? start : Paths.parent(start) }
        else { rootPath = start == "/" ? "/" : Paths.parent(start) }
        root = Node(rootPath.isEmpty ? "/" : rootPath, folder: true)
        super.init()
        // alpha.90 (user: cancelling Add Plugin crashed PhotoLab): closing the window with its close button
        // released it once more than it was held (an NSWindow made in code is released when closed by
        // default), so it was freed twice. The chooser owns its window: closing never releases it.
        window.isReleasedWhenClosed = false
        window.title = o.title
        window.minSize = NSSize(width: 580, height: 380)
        window.appearance = ThemeManager.shared.appearance
        window.delegate = self
        buildPlaces()
        buildUI()
        let select = root.path == start ? nil : start
        load(root) { [weak self] in
            guard let s = self else { return }
            if let sel = select, let i = s.root.children?.firstIndex(where: { $0.path == sel }) {
                s.outline.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
                s.outline.scrollRowToVisible(i)
            }
            s.updateChosen()
        }
    }

    private func runModal() -> [String] {
        window.level = .modalPanel        // alpha.67: never behind a plugin's (floating) window
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if o.saveName != nil {
            window.makeFirstResponder(nameField)
            let n = nameField.stringValue as NSString
            nameField.currentEditor()?.selectedRange = NSRange(location: 0, length: n.deletingPathExtension.count)
        }
        let r = NSApp.runModal(for: window)
        window.orderOut(nil)
        // Nothing may call back into the chooser once it is gone (on 10.13 these links are not weak).
        window.delegate = nil
        nameField.delegate = nil
        outline.dataSource = nil; outline.delegate = nil
        placesTable.dataSource = nil; placesTable.delegate = nil
        guard r == .OK else { return [] }
        if let f = chosen.first { UserDefaults.standard.set(o.saveName != nil || isFolder(f) ? (o.saveName != nil ? Paths.parent(f) : f) : Paths.parent(f), forKey: "chooserLastFolder") }
        return chosen
    }

    private func isFolder(_ p: String) -> Bool {
        var e: Int32 = 0
        return (Sys.statInfo(p, &e)?.isDirectory ?? false) && !FolderChooser.packages.contains(Paths.fileExtension(p).lowercased())
    }

    private func buildPlaces() {
        var list: [Place] = []
        let favs = Prefs.favorites.filter { $0.hasPrefix("/") && !ArchiveCatalog.isArchive($0) && !FTPFavorite.isFavorite($0) }
        let names = Prefs.favoriteNames
        if !favs.isEmpty {
            list.append(.header("Favorites"))
            for p in favs { list.append(.place(names[p].flatMap { $0.isEmpty ? nil : $0 } ?? Paths.lastComponent(p), p)) }
        }
        let vols = Volumes.mounted()
        let local = vols.filter { $0.isLocal }, net = vols.filter { !$0.isLocal }
        if !local.isEmpty { list.append(.header("Devices")); for v in local { list.append(.place(v.name, v.path)) } }
        if !net.isEmpty { list.append(.header("Network")); for v in net { list.append(.place(v.name, v.path)) } }
        list.append(.header("This Mac"))
        let home = NSHomeDirectory()
        for (t, p) in [(Paths.lastComponent(home), home), ("Desktop", Paths.join(home, "Desktop")), ("Documents", Paths.join(home, "Documents")),
                       ("Downloads", Paths.join(home, "Downloads")), ("Pictures", Paths.join(home, "Pictures")), ("Applications", "/Applications")] {
            list.append(.place(t, p))
        }
        places = list
    }

    private func buildUI() {
        guard let content = window.contentView else { return }
        let col = NSTableColumn(identifier: itemID("place"))
        placesTable.addTableColumn(col)
        placesTable.headerView = nil
        placesTable.dataSource = self
        placesTable.delegate = self
        placesTable.rowHeight = 22
        placesTable.target = self
        placesTable.action = #selector(placeClicked(_:))
        let ps = NSScrollView()
        ps.documentView = placesTable
        ps.hasVerticalScroller = true

        let ocol = NSTableColumn(identifier: itemID("folder"))
        outline.addTableColumn(ocol)
        outline.outlineTableColumn = ocol
        outline.headerView = nil
        outline.dataSource = self
        outline.delegate = self
        outline.rowHeight = 20
        outline.allowsMultipleSelection = o.multiple
        outline.target = self
        outline.doubleAction = #selector(itemDoubleClicked(_:))
        let os = NSScrollView()
        os.documentView = outline
        os.hasVerticalScroller = true

        rootLabel.font = NSFont.boldSystemFont(ofSize: 12)
        rootLabel.lineBreakMode = .byTruncatingHead
        upButton = NSButton(title: "Enclosing Folder", target: self, action: #selector(goUp(_:)))
        let msg = NSTextField(wrappingLabelWithString: o.message)
        msg.font = NSFont.systemFont(ofSize: 12)
        msg.isHidden = o.message.isEmpty
        pathLabel.font = NSFont.systemFont(ofSize: 11)
        pathLabel.textColor = NSColor.secondaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingMiddle
        let nameLabel = NSTextField(labelWithString: "Save as:")
        nameField.stringValue = o.saveName ?? ""
        nameField.delegate = self
        nameLabel.isHidden = o.saveName == nil
        nameField.isHidden = o.saveName == nil
        let newFolder = NSButton(title: "New Folder", target: self, action: #selector(newFolder(_:)))
        newFolder.isHidden = !o.canCreateFolders
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        chooseButton = NSButton(title: o.prompt, target: self, action: #selector(choose(_:)))
        chooseButton.keyEquivalent = "\r"
        for v in [msg, ps, os, rootLabel, upButton!, nameLabel, nameField, pathLabel, newFolder, cancel, chooseButton!] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        let saveH: CGFloat = o.saveName == nil ? 0 : 30
        NSLayoutConstraint.activate([
            msg.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            msg.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            msg.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            upButton.topAnchor.constraint(equalTo: o.message.isEmpty ? content.topAnchor : msg.bottomAnchor, constant: 10),
            upButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            ps.topAnchor.constraint(equalTo: upButton.topAnchor),
            ps.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            ps.widthAnchor.constraint(equalToConstant: 190),
            ps.bottomAnchor.constraint(equalTo: pathLabel.topAnchor, constant: -10 - saveH),
            rootLabel.centerYAnchor.constraint(equalTo: upButton.centerYAnchor),
            rootLabel.leadingAnchor.constraint(equalTo: ps.trailingAnchor, constant: 12),
            rootLabel.trailingAnchor.constraint(lessThanOrEqualTo: upButton.leadingAnchor, constant: -8),
            os.topAnchor.constraint(equalTo: upButton.bottomAnchor, constant: 8),
            os.leadingAnchor.constraint(equalTo: ps.trailingAnchor, constant: 12),
            os.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            os.bottomAnchor.constraint(equalTo: ps.bottomAnchor),
            nameLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            nameLabel.centerYAnchor.constraint(equalTo: nameField.centerYAnchor),
            nameField.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 8),
            nameField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            nameField.bottomAnchor.constraint(equalTo: pathLabel.topAnchor, constant: -8),
            pathLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            pathLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            pathLabel.bottomAnchor.constraint(equalTo: chooseButton.topAnchor, constant: -10),
            chooseButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            chooseButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            cancel.trailingAnchor.constraint(equalTo: chooseButton.leadingAnchor, constant: -8),
            cancel.centerYAnchor.constraint(equalTo: chooseButton.centerYAnchor),
            newFolder.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            newFolder.centerYAnchor.constraint(equalTo: chooseButton.centerYAnchor),
        ])
        rootLabel.stringValue = root.path
        applyTheme(ps, os, msg, nameLabel)
        // alpha.129 (user): a folder (or file) dragged in from a PhotoLab window, Finder or the Desktop takes
        // the chooser there - no clicking through folders
        outline.registerForDraggedTypes([.fileURL])
        placesTable.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask([], forLocal: false)
    }

    /// alpha.129 (user: light grey text on white rows, white scroll bars): the chooser in PhotoLab's theme -
    /// its colours, rows, selection and scroll bars, as in a PhotoLab window.
    private func applyTheme(_ ps: NSScrollView, _ os: NSScrollView, _ msg: NSTextField, _ nameLabel: NSTextField) {
        let tm = ThemeManager.shared
        for sv in [ps, os] {
            sv.verticalScroller = ThemedScroller()
            sv.scrollerStyle = .legacy
            sv.drawsBackground = true
        }
        if tm.isNative { return }
        window.backgroundColor = tm.sidebar
        ps.backgroundColor = tm.sidebar
        placesTable.backgroundColor = tm.sidebar
        os.backgroundColor = tm.background
        outline.backgroundColor = tm.background
        for l in [rootLabel, msg, nameLabel] { l.textColor = tm.text }
        pathLabel.textColor = tm.secondaryText
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { return ThemedRowView() }
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { return ThemedRowView() }

    // MARK: drops (alpha.129)

    private func droppedPath(_ info: NSDraggingInfo) -> String? {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if let p = urls.first?.path { return p }
        return (info.draggingPasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String])?.first
    }

    /// A folder: the chooser opens it (Choose then takes it); a file: its folder, with the file selected.
    private func go(to p: String) -> Bool {
        queue.async { [weak self] in                        // looked at off the main thread (a share may be slow)
            var e: Int32 = 0
            guard let info = Sys.statInfo(p, &e) else { return }
            let folder = info.isDirectory && !FolderChooser.packages.contains(Paths.fileExtension(p).lowercased())
            FolderChooser.onMain {
                guard let s = self else { return }
                if folder { s.setRoot(p) } else { s.setRoot(Paths.parent(p), select: p) }
                s.window.makeKeyAndOrderFront(nil)
            }
        }
        return true
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard droppedPath(info) != nil else { return [] }
        outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .generic
    }
    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let p = droppedPath(info) else { return false }
        return go(to: p)
    }
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard droppedPath(info) != nil else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)
        return .generic
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let p = droppedPath(info) else { return false }
        return go(to: p)
    }

    // MARK: listing (off the main thread)

    private func wanted(_ name: String) -> Bool {
        if !o.files { return false }
        if o.types.isEmpty { return true }
        let e = Paths.fileExtension(name).lowercased()
        return o.types.contains { $0.lowercased() == e }
    }

    private func load(_ node: Node, then: (() -> Void)? = nil) {
        if node.loading { return }
        node.loading = true
        let path = node.path
        queue.async { [weak self] in
            guard let me = self else { return }
            var dirs: [Node] = [], files: [Node] = []
            if let names = try? FileManager.default.contentsOfDirectory(atPath: path) {
                for n in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) where !n.hasPrefix(".") {
                    let p = Paths.join(path, n)
                    var e: Int32 = 0
                    guard let info = Sys.statInfo(p, &e) else { continue }
                    let pkg = FolderChooser.packages.contains(Paths.fileExtension(n).lowercased())
                    if info.isDirectory && !pkg { dirs.append(Node(p, folder: true)) }
                    else if me.wanted(n) { files.append(Node(p, folder: false)) }
                }
            }
            FolderChooser.onMain {
                guard let s = self else { return }
                node.children = dirs + files
                node.loading = false
                if node === s.root { s.outline.reloadData() } else { s.outline.reloadItem(node, reloadChildren: true) }
                then?()
            }
        }
    }

    private func setRoot(_ path: String, select: String? = nil) {
        root = Node(path, folder: true)
        rootLabel.stringValue = path
        outline.reloadData()
        load(root) { [weak self] in
            guard let s = self else { return }
            if let sel = select, let i = s.root.children?.firstIndex(where: { $0.path == sel }) {
                s.outline.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
                s.outline.scrollRowToVisible(i)
            }
            s.updateChosen()
        }
        updateChosen()
    }

    private func selectedNodes() -> [Node] {
        return outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? Node }
    }

    /// What Choose would give, and whether it can be pressed.
    private func updateChosen() {
        let sel = selectedNodes()
        if let name = o.saveName != nil ? nameField.stringValue.trimmingCharacters(in: .whitespaces) : nil {
            let dir = sel.first(where: { $0.isFolder })?.path ?? root.path
            chosen = name.isEmpty ? [] : [Paths.join(dir, name)]
        } else if o.files {
            var list = sel.filter { !$0.isFolder || o.folders }.map { $0.path }
            if list.isEmpty && o.folders && !o.multiple && sel.isEmpty { list = [root.path] }
            chosen = o.multiple ? list : Array(list.prefix(1))
        } else {
            let f = sel.filter { $0.isFolder }.map { $0.path }
            chosen = f.isEmpty ? [root.path] : (o.multiple ? f : [f[0]])
        }
        pathLabel.stringValue = chosen.count > 1 ? "\(chosen.count) items" : (chosen.first ?? (o.files ? "Select a file" : ""))
        chooseButton.isEnabled = !chosen.isEmpty
        upButton.isEnabled = root.path != "/"
    }

    func controlTextDidChange(_ obj: Notification) { updateChosen() }

    // MARK: places table

    func numberOfRows(in tableView: NSTableView) -> Int { return places.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let t = NSTextField(labelWithString: "")
        switch places[row] {
        case .header(let h):
            t.stringValue = h.uppercased()
            t.font = NSFont.boldSystemFont(ofSize: 10)
            t.textColor = ThemeManager.shared.secondaryText
        case .place(let title, _):
            t.stringValue = "   " + title
            t.font = NSFont.systemFont(ofSize: 13)
            t.textColor = ThemeManager.shared.text
        }
        t.lineBreakMode = .byTruncatingTail
        return t
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .place = places[row] { return true }
        return false
    }

    @objc private func placeClicked(_ sender: Any?) {
        let r = placesTable.clickedRow
        guard r >= 0, r < places.count, case .place(_, let p) = places[r] else { return }
        setRoot(p)
    }

    // MARK: outline

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        let n = (item as? Node) ?? root
        if !n.isFolder { return 0 }
        if n.children == nil { if item != nil { load(n) }; return 0 }
        return n.children!.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        return ((item as? Node) ?? root).children![index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? Node, n.isFolder else { return false }
        return n.children == nil || !(n.children!.isEmpty)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? Node else { return nil }
        let t = NSTextField(labelWithString: n.loading ? n.name + "  \u{2026}" : n.name)
        t.lineBreakMode = .byTruncatingMiddle
        t.textColor = ThemeManager.shared.text
        let img: NSImage = n.isFolder ? (CustomIcons.shared.image(.folder) ?? NSImage(named: NSImage.folderName) ?? NSImage()) : NSWorkspace.shared.icon(forFileType: Paths.fileExtension(n.name))
        let icon = NSImageView(image: img)
        icon.imageScaling = .scaleProportionallyUpOrDown
        let s = NSStackView(views: [icon, t])
        s.orientation = .horizontal
        s.spacing = 5
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 16).isActive = true
        return s
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        if o.saveName != nil, let f = selectedNodes().first, !f.isFolder {
            nameField.stringValue = f.name      // a file clicked in save mode: its name (as the system panel did)
        }
        updateChosen()
    }

    @objc private func itemDoubleClicked(_ sender: Any?) {
        let r = outline.clickedRow
        guard r >= 0, let n = outline.item(atRow: r) as? Node else { return }
        if n.isFolder { setRoot(n.path); return }
        updateChosen()
        if o.files && !chosen.isEmpty { choose(nil) }
    }

    @objc private func goUp(_ sender: Any?) {
        if root.path == "/" { return }
        let old = root.path
        let up = Paths.parent(old)
        setRoot(up.isEmpty ? "/" : up, select: old)
    }

    @objc private func newFolder(_ sender: Any?) {
        let dir = selectedNodes().first(where: { $0.isFolder })?.path ?? root.path
        let a = ThemedAlert()
        a.messageText = "New folder in \u{201C}\(Paths.lastComponent(dir))\u{201D}"
        let f = NSTextField(string: "untitled folder")
        f.frame = NSRect(x: 0, y: 0, width: 280, height: 22)
        a.accessoryView = f
        _ = a.addButton(withTitle: "Create")
        _ = a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let name = f.stringValue.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var made: String? = nil, problem: String? = nil
            do { made = try App.ops.createFolder(in: dir, name: name).0 } catch { problem = (error as? FileOpError)?.description ?? "\(error)" }
            FolderChooser.onMain {
                guard let s = self else { return }
                if let p = problem {
                    let e = ThemedAlert()
                    e.messageText = "The folder could not be made"
                    e.informativeText = p
                    e.runModal()
                    return
                }
                if let m = made { s.setRoot(dir, select: m) }
            }
        }
    }

    @objc private func cancel(_ sender: Any?) { NSApp.stopModal(withCode: .cancel) }

    @objc private func choose(_ sender: Any?) {
        updateChosen()
        guard let first = chosen.first else { return }
        if o.saveName != nil {
            let name = Paths.lastComponent(first)
            if let why = FileOperations.nameProblem(name) {
                let e = ThemedAlert(); e.messageText = "\u{201C}\(name)\u{201D} can\u{2019}t be used"; e.informativeText = why; e.runModal()
                return
            }
            if Sys.exists(first) {
                let dir = Paths.parent(first)
                let free = FileOperations.uniqueName(for: name, in: dir)
                let a = ThemedAlert()
                a.messageText = "\u{201C}\(name)\u{201D} is already in that folder"
                a.informativeText = "PhotoLab never saves over a file. Keep Both saves the new one as \u{201C}\(free)\u{201D}; or type another name."
                _ = a.addButton(withTitle: "Keep Both")
                _ = a.addButton(withTitle: "Cancel")
                if a.runModal() != .alertFirstButtonReturn { return }
                chosen = [Paths.join(dir, free)]
            }
        }
        NSApp.stopModal(withCode: .OK)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.stopModal(withCode: .cancel)
        return true
    }
}

/// alpha.60: show a folder or a file in a PhotoLab window (instead of a Finder window). `open`: show the
/// folder's own contents; otherwise its enclosing folder with it selected.
enum PhotoLabReveal {
    static func show(_ path: String, open: Bool = false) {
        let dir = open ? path : Paths.parent(path)
        guard let c = (NSApp.delegate as? AppDelegate)?.newWindow(path: dir), let pane = c.panes.first else { return }
        pane.navigate(to: dir, select: open ? [] : [Paths.lastComponent(path)], addHistory: false)
        NSApp.activate(ignoringOtherApps: true)
    }
}
