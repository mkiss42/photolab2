// ComboSidebar.swift  (PhotoLab P13, alpha.80: the combo window's left column)
// Top (a quarter by default): the combo window's own favourites - folders dragged in from the tree,
// a pane or Finder; right-click > Remove from Favorites. A favourite whose drive is not mounted (or
// that is gone) is greyed out; whether its drive is mounted comes from the volume list in memory, and
// only then is the folder itself checked, off the main thread.
// Below: a tree of folders only (icon + name). Home and every mounted drive and share at the top; a
// folder's subfolders are listed (bulk listing, off the main thread) when it is opened, and again each
// time it is opened - nothing is read for folders that stay closed, and nothing is polled.
// Double-click opens a folder in the contact sheet (a new tab); right-click > Open in Contact Sheet with
// All Subfolders opens it with everything below it. Dragging from the tree only adds favourites: the tree
// never hands folders to Finder or the panes (no accidental moves).

import AppKit

extension Notification.Name {
    static let photoLabComboFavoritesChanged = Notification.Name("PhotoLabComboFavoritesChanged")
}

final class ComboSidebar: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableViewDataSource, NSTableViewDelegate,
                          NSMenuDelegate, NSSplitViewDelegate {
    /// A folder opened from here: path, with all subfolders.
    var onOpen: ((String, Bool) -> Void)?

    let split = ThemedSplitView()
    private let favBox = FillView()
    private let treeBox = FillView()
    private let favTable = NSTableView()
    private let favScroll = NSScrollView()
    private let favHint = NSTextField(labelWithString: "Drag folders here")
    private let tree = NSOutlineView()
    private let treeScroll = NSScrollView()
    private let favTitle = NSTextField(labelWithString: "FAVORITES")
    private let treeTitle = NSTextField(labelWithString: "FOLDERS")

    static let folderType = NSPasteboard.PasteboardType("com.smp.photolab.combo-folder")

    private final class Node {
        let path: String
        let name: String
        var children: [Node]?          // nil: not listed yet
        var listing = false
        init(path: String, name: String) { self.path = path; self.name = name }
    }
    private var roots: [Node] = []
    private var favorites: [String] = []
    private var dead = Set<String>()
    private var observers: [NSObjectProtocol] = []
    private let folderIcon: NSImage = NSWorkspace.shared.icon(forFileType: "public.folder")

    override init() {
        super.init()
        build()
        rebuildRoots()
        reloadFavorites()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .photoLabComboFavoritesChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reloadFavorites()
        })
        observers.append(nc.addObserver(forName: .findVolumesChanged, object: nil, queue: .main) { [weak self] _ in
            self?.rebuildRoots()
            self?.reloadFavorites()
        })
    }

    func teardown() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        tree.delegate = nil; tree.dataSource = nil
        favTable.delegate = nil; favTable.dataSource = nil
        split.delegate = nil
    }

    // MARK: Layout

    private func build() {
        split.isVertical = false
        split.dividerStyle = .thin
        split.delegate = self
        favBox.frame = NSRect(x: 0, y: 0, width: 200, height: 150)
        treeBox.frame = NSRect(x: 0, y: 0, width: 200, height: 450)
        split.addSubview(favBox)
        split.addSubview(treeBox)

        func setUp(_ t: NSTableView, _ scroll: NSScrollView, _ id: String) {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.resizingMask = .autoresizingMask
            t.addTableColumn(col)
            t.headerView = nil
            t.rowHeight = 20
            t.intercellSpacing = NSSize(width: 0, height: 2)
            t.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            t.focusRingType = .none
            t.allowsMultipleSelection = false
            t.target = self
            scroll.documentView = t
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            let m = NSMenu()
            m.delegate = self
            t.menu = m
        }
        setUp(favTable, favScroll, "fav")
        favTable.dataSource = self
        favTable.delegate = self
        favTable.doubleAction = #selector(favoriteDoubleClicked(_:))
        favTable.registerForDraggedTypes([ComboSidebar.folderType, .fileURL])
        setUp(tree, treeScroll, "tree")
        tree.outlineTableColumn = tree.tableColumns.first
        tree.indentationPerLevel = 12
        tree.dataSource = self
        tree.delegate = self
        tree.doubleAction = #selector(treeDoubleClicked(_:))
        tree.setDraggingSourceOperationMask(.copy, forLocal: true)
        tree.setDraggingSourceOperationMask([], forLocal: false)

        for (box, title, scroll) in [(favBox, favTitle, favScroll), (treeBox, treeTitle, treeScroll)] {
            title.translatesAutoresizingMaskIntoConstraints = false
            scroll.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(title)
            box.addSubview(scroll)
            NSLayoutConstraint.activate([
                title.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
                title.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
                scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
                scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            ])
        }
        favTitle.toolTip = "This window's favourites (not the sidebar's): drag folders here; right-click to remove"
        favHint.translatesAutoresizingMaskIntoConstraints = false
        favBox.addSubview(favHint)
        NSLayoutConstraint.activate([
            favHint.centerXAnchor.constraint(equalTo: favScroll.centerXAnchor),
            favHint.centerYAnchor.constraint(equalTo: favScroll.centerYAnchor),
        ])
        applyTheme()
    }

    /// The favourites' share of the height (from Settings, or a quarter) - once the window has its size.
    func finishLayout() {
        split.layoutSubtreeIfNeeded()
        let h = split.bounds.height
        if h > 40 { split.setPosition((h * CGFloat(Prefs.comboFavoritesFraction)).rounded(), ofDividerAt: 0) }
    }

    func applyTheme() {
        let tm = ThemeManager.shared
        for b in [favBox, treeBox] { b.fillColor = tm.sidebar }
        for t in [favTable, tree] as [NSTableView] { t.backgroundColor = tm.sidebar }
        for s in [favScroll, treeScroll] {
            s.backgroundColor = tm.sidebar
            s.drawsBackground = true
            s.scrollerKnobStyle = tm.theme.dark ? .light : .dark
        }
        for l in [favTitle, treeTitle] {
            l.font = tm.smallBoldFont
            l.textColor = tm.secondaryText
        }
        favHint.font = tm.smallFont
        favHint.textColor = tm.secondaryText
        split.dividerTint = tm.separator
        favTable.reloadData()
        tree.reloadData()
    }

    // MARK: Split (favourites / tree)

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        return 44
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        return max(44, splitView.bounds.height - 80)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        let h = split.bounds.height
        guard h > 100, favBox.frame.height > 0, NSEvent.pressedMouseButtons & 1 != 0 else { return }   // the user's drag only
        Prefs.comboFavoritesFraction = Double(favBox.frame.height / h)
    }

    // MARK: Favourites

    private func reloadFavorites() {
        favorites = Prefs.comboFavorites
        favHint.isHidden = !favorites.isEmpty
        favTable.reloadData()
        checkFavorites()
    }

    /// Greyed out: the drive is not mounted (from memory - an unmounted share is never asked), or the
    /// folder is not there any more (checked off the main thread, only on mounted drives).
    private func checkFavorites() {
        let mounts = VolumeRegistry.shared.volumes.map { $0.path }
        let list = favorites
        var gone = Set(list.filter { !ComboPlaces.onMountedVolume($0, mounts: mounts) })
        let toCheck = list.filter { !gone.contains($0) }
        dead = gone
        favTable.reloadData()
        if toCheck.isEmpty { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            for p in toCheck {
                var err: Int32 = 0
                if Sys.lstatInfo(p, &err)?.isDirectory != true { gone.insert(p) }
            }
            DispatchQueue.main.async {
                guard let s = self, s.favorites == list else { return }
                s.dead = gone
                s.favTable.reloadData()
            }
        }
    }

    private func addFavorites(_ paths: [String]) {
        if paths.isEmpty { return }
        Prefs.comboFavorites = ComboPlaces.added(Prefs.comboFavorites, paths)
        App.log.info("Combo window: \(paths.count) favourite(s) added")
    }

    @objc private func favoriteDoubleClicked(_ sender: Any?) {
        let r = favTable.clickedRow
        guard r >= 0, r < favorites.count else { return }
        let p = favorites[r]
        if dead.contains(p) { NSSound.beep(); return }
        onOpen?(p, false)
    }

    // MARK: Tree

    private func rebuildRoots() {
        var old: [String: Node] = [:]
        for n in roots { old[n.path] = n }
        let home = NSHomeDirectory()
        var list: [Node] = [old[home] ?? Node(path: home, name: Paths.lastComponent(home))]
        for v in VolumeRegistry.shared.volumes where v.path != home {
            list.append(old[v.path] ?? Node(path: v.path, name: v.name.isEmpty ? Paths.lastComponent(v.path) : v.name))
        }
        roots = list
        tree.reloadData()
    }

    /// Subfolders of `node`, listed off the main thread; nodes already known are kept (their own
    /// open subfolders stay open).
    private func list(_ node: Node) {
        if node.listing { return }
        node.listing = true
        let path = node.path
        let hidden = Prefs.showHidden
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = DirectoryReader.read(path, includeHidden: hidden)
            let names = r.entries.filter { $0.isFolderLike && !ComboPlaces.isPackage($0.name) }.map { $0.name }
                .sorted { NaturalSort.compare(NaturalSort.key($0), NaturalSort.key($1)) < 0 }
            DispatchQueue.main.async {
                guard let s = self else { return }
                var old: [String: Node] = [:]
                for c in node.children ?? [] { old[c.name] = c }
                node.children = names.map { n in old[n] ?? Node(path: Paths.join(path, n), name: n) }
                node.listing = false
                s.tree.reloadItem(node, reloadChildren: true)
            }
        }
    }

    @objc private func treeDoubleClicked(_ sender: Any?) {
        guard let n = tree.item(atRow: tree.clickedRow) as? Node else { return }
        onOpen?(n.path, false)
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let n = item as? Node else { return roots.count }
        if n.children == nil { list(n); return 0 }
        return n.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let n = item as? Node else { return roots[index] }
        return n.children![index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? Node else { return false }
        return n.children == nil || !(n.children!.isEmpty)
    }

    /// Opened again: listed again (folders may have come or gone meanwhile).
    func outlineViewItemWillExpand(_ notification: Notification) {
        if let n = notification.userInfo?["NSObject"] as? Node, n.children != nil { list(n) }
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        return SidebarRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? Node else { return nil }
        let id = NSUserInterfaceItemIdentifier("comboTree")
        let v = (outlineView.makeView(withIdentifier: id, owner: nil) as? ThemedCellView) ?? ThemedCellView.make(identifier: id, withIcon: true)
        v.secondary = false
        v.applyTheme()
        v.textField?.stringValue = n.name
        v.imageView?.image = folderIcon
        v.imageView?.alphaValue = 1
        v.toolTip = n.path
        return v
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let n = item as? Node else { return nil }
        let pi = NSPasteboardItem()
        pi.setString(n.path, forType: ComboSidebar.folderType)
        return pi
    }

    // MARK: Favourites table

    func numberOfRows(in tableView: NSTableView) -> Int {
        return tableView === favTable ? favorites.count : 0
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        return SidebarRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard tableView === favTable, row < favorites.count else { return nil }
        let p = favorites[row]
        let id = NSUserInterfaceItemIdentifier("comboFav")
        let v = (tableView.makeView(withIdentifier: id, owner: nil) as? ThemedCellView) ?? ThemedCellView.make(identifier: id, withIcon: true)
        let off = dead.contains(p)
        v.secondary = off
        v.applyTheme()
        v.textField?.stringValue = p == "/" ? "Computer" : Paths.lastComponent(p)
        if off { v.textField?.textColor = ThemeManager.shared.secondaryText }
        v.imageView?.image = folderIcon
        v.imageView?.alphaValue = off ? 0.4 : 1
        v.toolTip = off ? p + " (not available: its drive is not connected, or the folder is gone)" : p
        return v
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard tableView === favTable else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard tableView === favTable else { return false }
        let pb = info.draggingPasteboard
        let fromTree = (pb.pasteboardItems ?? []).compactMap { $0.string(forType: ComboSidebar.folderType) }
        if !fromTree.isEmpty { addFavorites(fromTree); return true }
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let paths = urls.map { $0.path }
        if paths.isEmpty { return false }
        // Folders only - checked off the main thread (they may be on a share).
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let folders = paths.filter { p in var e: Int32 = 0; return Sys.lstatInfo(p, &e)?.isDirectory == true }
            DispatchQueue.main.async {
                if folders.count < paths.count { NSSound.beep() }   // files are not favourites here
                self?.addFavorites(folders)
            }
        }
        return true
    }

    // MARK: Right-click

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ sel: Selector, _ path: String) {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            i.target = self
            i.representedObject = path
            menu.addItem(i)
        }
        if menu === favTable.menu {
            let r = favTable.clickedRow
            guard r >= 0, r < favorites.count else { return }
            let p = favorites[r]
            if !dead.contains(p) {
                add("Open in Contact Sheet", #selector(openItem(_:)), p)
                add("Open in Contact Sheet with All Subfolders", #selector(openRecursiveItem(_:)), p)
                menu.addItem(NSMenuItem.separator())
            }
            add("Remove from Favorites", #selector(removeFavoriteItem(_:)), p)
        } else if menu === tree.menu {
            guard let n = tree.item(atRow: tree.clickedRow) as? Node else { return }
            add("Open in Contact Sheet", #selector(openItem(_:)), n.path)
            add("Open in Contact Sheet with All Subfolders", #selector(openRecursiveItem(_:)), n.path)
            menu.addItem(NSMenuItem.separator())
            add("Add to Favorites", #selector(addFavoriteItem(_:)), n.path)
        }
    }

    @objc private func openItem(_ sender: NSMenuItem) {
        if let p = sender.representedObject as? String { onOpen?(p, false) }
    }

    @objc private func openRecursiveItem(_ sender: NSMenuItem) {
        if let p = sender.representedObject as? String { onOpen?(p, true) }
    }

    @objc private func addFavoriteItem(_ sender: NSMenuItem) {
        if let p = sender.representedObject as? String { addFavorites([p]) }
    }

    @objc private func removeFavoriteItem(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? String else { return }
        Prefs.comboFavorites = ComboPlaces.removed(Prefs.comboFavorites, p)
    }
}
