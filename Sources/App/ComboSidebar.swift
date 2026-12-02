// ComboSidebar.swift  (PhotoLab P13: the combo window's left column; alpha.80, alpha.81)
// Top (a quarter by default): the combo window's own favourites - folders dragged in from the tree,
// a pane or Finder; right-click > Remove from Favorites. alpha.81 (user): favourites open like the tree.
// A favourite whose drive is not mounted (or that is gone) is greyed out and can't be opened; whether
// its drive is mounted comes from the volume list in memory, and only then is the folder itself
// checked, off the main thread.
// Below: a tree of folders only (icon + name, alternating rows like the list). Home and every mounted
// drive and share at the top; a folder's subfolders are listed (bulk listing, off the main thread) when
// you open it - nothing is read for folders that stay closed, and nothing is polled.
// alpha.81 (user: the tree flickered when opening): redrawn only when a folder's subfolders changed.
// (Redrawing an open folder made AppKit report it as opening again, which listed it again - endlessly.)
// alpha.82 (user: opening folders got slower and slower on a busy share): a folder is read the first
// time it is opened; opening it again shows what was read (Auto rescan on: read again each time, like
// the Contact Sheet). Right-click > Refresh reads it again; change notices (PhotoLab's own moves and
// copies, the lab network) read the open folders they name again.
// Double-click opens a folder in the contact sheet (a new tab); right-click > Open in Contact Sheet with
// All Subfolders opens it with everything below it. Dragging from these trees only adds favourites:
// they never hand folders to Finder or the panes (no accidental moves).

import AppKit

extension Notification.Name {
    static let photoLabComboFavoritesChanged = Notification.Name("PhotoLabComboFavoritesChanged")
}

final class ComboSidebar: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSSplitViewDelegate {
    /// A folder opened from here: path, with all subfolders.
    var onOpen: ((String, Bool) -> Void)?

    let split = ThemedSplitView()
    private let favBox = FillView()
    private let treeBox = FillView()
    private let favTree = NSOutlineView()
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
        var dead = false               // favourites: drive not mounted / folder gone
        let isFavorite: Bool           // a favourite itself (top row of the favourites)
        init(path: String, name: String, isFavorite: Bool = false) { self.path = path; self.name = name; self.isFavorite = isFavorite }
    }
    private var roots: [Node] = []
    private var favRoots: [Node] = []
    private var observers: [NSObjectProtocol] = []
    /// While this code redraws a folder, AppKit's "will expand" notices are not the user's.
    private var redrawing = false
    private var folderIcon: NSImage { return CustomIcons.shared.folderIcon }   // alpha.84: custom icon if set
    /// alpha.88: watched folders are listed again when they report a change (on a share the file server
    /// sends the notices; nothing is polled). alpha.89 (user): only open folders whose contents are on
    /// screen are watched (TreeViewport: 0.3 s settle, 10 s grace) - one watch set per tree.
    private var treeWatches: FolderWatchSet!
    private var favWatches: FolderWatchSet!
    private var treeViewport: TreeViewport?
    private var favViewport: TreeViewport?
    private var toRelist: [ObjectIdentifier: Set<String>] = [:]
    /// Folders whose watch was refused (a limit) and when: not listed again each time the screen moves.
    private var refusedAt: [String: Date] = [:]
    static let watchLimit = 64

    override init() {
        super.init()
        build()
        treeWatches = FolderWatchSet(limit: ComboSidebar.watchLimit) { [weak self] f in
            DispatchQueue.main.async { guard let s = self else { return }; s.watchSaid(f, in: s.tree) }
        }
        favWatches = FolderWatchSet(limit: ComboSidebar.watchLimit) { [weak self] f in
            DispatchQueue.main.async { guard let s = self else { return }; s.watchSaid(f, in: s.favTree) }
        }
        for t in [tree, favTree] {
            let w = watchSet(t)
            let vp = TreeViewport(outline: t, pathOf: { item in
                guard let n = item as? Node, !n.dead else { return nil }
                return n.path
            }, watched: { w.watched }, apply: { [weak self] start, stop in self?.viewportApply(t, start: start, stop: stop) })
            if t === tree { treeViewport = vp } else { favViewport = vp }
        }
        rebuildRoots()
        reloadFavorites()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .photoLabComboFavoritesChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reloadFavorites()
        })
        observers.append(nc.addObserver(forName: .findVolumesChanged, object: nil, queue: .main) { [weak self] _ in
            self?.rebuildRoots()
            self?.checkFavorites()
        })
        observers.append(nc.addObserver(forName: .findFoldersChanged, object: nil, queue: .main) { [weak self] n in
            let folders = (n.userInfo?["folders"] as? [String] ?? []) + [n.userInfo?["into"] as? String].compactMap { $0 }
            self?.foldersChanged(Set(folders))
        })
    }

    /// Open folders named by a change notice are read again (only those; closed ones are read when opened).
    private func foldersChanged(_ folders: Set<String>) {
        if folders.isEmpty { return }
        for t in [tree, favTree] {
            for row in 0..<t.numberOfRows {
                guard let n = t.item(atRow: row) as? Node, n.children != nil, t.isItemExpanded(n), folders.contains(n.path) else { continue }
                list(n, in: t, openAfter: false, fresh: true)
            }
        }
    }

    private func watchSet(_ t: NSOutlineView) -> FolderWatchSet { return t === favTree ? favWatches : treeWatches }
    private func viewportOf(_ t: NSOutlineView) -> TreeViewport? { return t === favTree ? favViewport : treeViewport }

    /// A watched folder changed: listed again (changes come in bursts: collected for a moment).
    private func watchSaid(_ folder: String, in t: NSOutlineView) {
        let key = ObjectIdentifier(t)
        let first = (toRelist[key] ?? []).isEmpty
        toRelist[key, default: []].insert(folder)
        if !first { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let s = self else { return }
            let folders = s.toRelist[key] ?? []
            s.toRelist[key] = nil
            for n in ComboSidebar.listed(s.rootsOf(t)) where folders.contains(n.path) { s.list(n, in: t, openAfter: false, fresh: true) }
        }
    }

    /// alpha.89: the viewport rule's decision for one tree. Stopped: closed on the watch queue (a request
    /// on a share). Started: a folder back on screen is listed again, its watch first (list()).
    private func viewportApply(_ t: NSOutlineView, start: Set<String>, stop: Set<String>) {
        let w = watchSet(t)
        if !stop.isEmpty { w.queue.async { for p in stop { w.remove(p) } } }
        if start.isEmpty { return }
        let now = Date()
        for n in ComboSidebar.listed(rootsOf(t)) where start.contains(n.path) && t.isItemExpanded(n) {
            if let at = refusedAt[n.path], now.timeIntervalSince(at) < 10 {
                continue                            // could not be watched a moment ago: left as listed
            } else {
                list(n, in: t, openAfter: false, fresh: true)
            }
        }
    }

    /// A folder closed: its watch and those below it end now (no grace).
    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let o = notification.object as? NSOutlineView, let n = notification.userInfo?["NSObject"] as? Node else { return }
        let gone = Set(ComboSidebar.listed([n]).map { $0.path })
        viewportOf(o)?.forget(gone)
        let w = watchSet(o)
        w.queue.async { for p in gone { w.remove(p) } }
    }

    /// Nodes whose subfolders have been listed.
    private static func listed(_ nodes: [Node]) -> [Node] {
        var out: [Node] = []
        var todo = nodes
        while let n = todo.popLast() {
            guard let c = n.children else { continue }
            out.append(n)
            todo.append(contentsOf: c)
        }
        return out
    }

    /// Watches kept only for folders still in either tree (closing goes through the watch queue: on a
    /// share, never on the main thread).
    private func pruneWatches() {
        for (t, rs) in [(tree, roots), (favTree, favRoots)] {
            let keep = Set(ComboSidebar.listed(rs).map { $0.path })
            let w = watchSet(t)
            w.queue.async { w.keepOnly(keep) }
        }
    }

    func teardown() {
        treeViewport?.invalidate()
        favViewport?.invalidate()
        for w in [treeWatches!, favWatches!] { w.queue.async { w.cancelAll() } }
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        for t in [tree, favTree] { t.delegate = nil; t.dataSource = nil }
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

        for (t, scroll, id) in [(favTree, favScroll, "fav"), (tree, treeScroll, "tree")] {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.resizingMask = .autoresizingMask
            t.addTableColumn(col)
            t.outlineTableColumn = col
            t.headerView = nil
            t.rowHeight = 20
            t.intercellSpacing = NSSize(width: 0, height: 0)
            t.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            t.focusRingType = .none
            t.allowsMultipleSelection = false
            t.indentationPerLevel = 12
            t.target = self
            t.dataSource = self
            t.delegate = self
            t.doubleAction = #selector(doubleClicked(_:))
            t.setDraggingSourceOperationMask(.copy, forLocal: true)
            t.setDraggingSourceOperationMask([], forLocal: false)
            let m = NSMenu()
            m.delegate = self
            t.menu = m
            scroll.documentView = t
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
        }
        favTree.registerForDraggedTypes([ComboSidebar.folderType, .fileURL])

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
        for t in [favTree, tree] { t.backgroundColor = tm.background }
        for s in [favScroll, treeScroll] {
            s.backgroundColor = tm.background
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
        favTree.reloadData()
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
        var old: [String: Node] = [:]
        for n in favRoots { old[n.path] = n }
        favRoots = Prefs.comboFavorites.map { p in
            old[p] ?? Node(path: p, name: p == "/" ? "Computer" : Paths.lastComponent(p), isFavorite: true)
        }
        favHint.isHidden = !favRoots.isEmpty
        favTree.reloadData()
        checkFavorites()
        pruneWatches()
    }

    /// Greyed out: the drive is not mounted (from memory - an unmounted share is never asked), or the
    /// folder is not there any more (checked off the main thread, only on mounted drives).
    private func checkFavorites() {
        let mounts = VolumeRegistry.shared.volumes.map { $0.path }
        var toCheck: [Node] = []
        for n in favRoots {
            if ComboPlaces.onMountedVolume(n.path, mounts: mounts) { toCheck.append(n) } else { setDead(n, true) }
        }
        favTree.reloadData()
        if toCheck.isEmpty { return }
        let paths = toCheck.map { $0.path }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let alive = paths.map { p -> Bool in var err: Int32 = 0; return Sys.lstatInfo(p, &err)?.isDirectory == true }
            DispatchQueue.main.async {
                guard let s = self else { return }
                for (n, ok) in zip(toCheck, alive) { s.setDead(n, !ok) }
                s.favTree.reloadData()
            }
        }
    }

    private func setDead(_ n: Node, _ dead: Bool) {
        if n.dead == dead { return }
        n.dead = dead
        if dead { n.children = nil; pruneWatches() }        // read again once it is back
    }

    private func addFavorites(_ paths: [String]) {
        if paths.isEmpty { return }
        Prefs.comboFavorites = ComboPlaces.added(Prefs.comboFavorites, paths)
        App.log.info("Combo window: \(paths.count) favourite(s) added")
    }

    // MARK: Listing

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
        pruneWatches()
    }

    /// alpha.83 (user: the combo tree felt slower than the list's): the tree lists on a queue of its own (it
    /// never waits behind picture work for a thread), and shares the listing memory with the panes: a share
    /// folder a pane read in the last minutes opens at once, and what the tree reads serves the panes.
    private static let listQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()

    /// Subfolders of `node`, listed off the main thread. Redrawn only when they changed; nodes already
    /// known are kept (their own open subfolders stay open). `fresh`: never from the listing memory.
    private func list(_ node: Node, in outline: NSOutlineView, openAfter: Bool, fresh: Bool = false) {
        if node.listing || node.dead { return }
        node.listing = true
        let path = node.path
        let hidden = Prefs.showHidden
        let w = watchSet(outline)
        ComboSidebar.listQueue.addOperation { [weak self] in
            // alpha.88: the watch starts before the folder is read, so no change falls in between.
            let watched = w.add(path)
            let net = VolumeRegistry.shared.treatAsNetwork(path)
            let r: FolderReadResult
            if net, !fresh, let cached = ListingCache.shared.peek(path, includeHidden: hidden) {
                r = cached
            } else {
                var e: Int32 = 0
                let before = net ? Sys.statInfo(path, &e) : nil
                r = DirectoryReader.read(path, includeHidden: hidden)
                if let fi = before, ListingCache.lifetime > 0 { ListingCache.shared.put(path, includeHidden: hidden, folderInfo: fi, result: r) }
            }
            let names = r.entries.filter { $0.isFolderLike && !ComboPlaces.isPackage($0.name) }.map { $0.name }
                .sorted { NaturalSort.compare(NaturalSort.key($0), NaturalSort.key($1)) < 0 }
            DispatchQueue.main.async {
                guard let s = self else { return }
                node.listing = false
                if watched { s.refusedAt[path] = nil } else { s.refusedAt[path] = Date() }
                s.viewportOf(outline)?.setNeedsUpdate()
                let before = node.children?.map { $0.name }
                if before == names { return }                  // nothing changed: nothing redrawn
                var old: [String: Node] = [:]
                for c in node.children ?? [] { old[c.name] = c }
                let gone = Set(old.keys).subtracting(names)
                let wasOpen = Set((node.children ?? []).filter { outline.isItemExpanded($0) }.map { $0.name })
                let open = openAfter || outline.isItemExpanded(node)
                node.children = names.map { n in old[n] ?? Node(path: Paths.join(path, n), name: n) }
                s.redrawing = true
                outline.reloadItem(node, reloadChildren: true)
                if open && !names.isEmpty {
                    outline.expandItem(node)
                    for c in node.children ?? [] where wasOpen.contains(c.name) { outline.expandItem(c) }
                }
                s.redrawing = false
                if !gone.isEmpty { s.pruneWatches() }
            }
        }
    }

    // MARK: Opening

    @objc private func doubleClicked(_ sender: Any?) {
        guard let t = sender as? NSOutlineView, let n = t.item(atRow: t.clickedRow) as? Node else { return }
        if n.dead { NSSound.beep(); return }
        onOpen?(n.path, false)
    }

    // MARK: Outline data (both trees)

    private func rootsOf(_ outlineView: NSOutlineView) -> [Node] {
        return outlineView === favTree ? favRoots : roots
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let n = item as? Node else { return rootsOf(outlineView).count }
        if n.children == nil {
            // Opened for the first time: listed, then opened when the answer is there.
            if !redrawing { list(n, in: outlineView, openAfter: true) }
            return 0
        }
        return n.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let n = item as? Node else { return rootsOf(outlineView)[index] }
        return n.children![index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? Node, !n.dead else { return false }
        return n.children == nil || !(n.children!.isEmpty)
    }

    /// Opened again by the user: listed again with Auto rescan; otherwise the viewport rule lists it again
    /// once it is on screen without a watch (alpha.89).
    func outlineViewItemWillExpand(_ notification: Notification) {
        if redrawing { return }
        guard let o = notification.object as? NSOutlineView, let n = notification.userInfo?["NSObject"] as? Node,
            n.children != nil, Prefs.autoRescan else { return }
        list(n, in: o, openAfter: false, fresh: true)
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        return ThemedRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? Node else { return nil }
        let id = NSUserInterfaceItemIdentifier("comboFolder")
        let v = (outlineView.makeView(withIdentifier: id, owner: nil) as? ThemedCellView) ?? ThemedCellView.make(identifier: id, withIcon: true)
        v.secondary = n.dead
        v.applyTheme()
        v.textField?.stringValue = n.name
        if n.dead { v.textField?.textColor = ThemeManager.shared.secondaryText }
        v.imageView?.image = folderIcon
        v.imageView?.alphaValue = n.dead ? 0.4 : 1
        v.toolTip = n.dead ? n.path + " (not available: its drive is not connected, or the folder is gone)" : n.path
        return v
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let n = item as? Node, !n.isFavorite, !n.dead else { return nil }
        let pi = NSPasteboardItem()
        pi.setString(n.path, forType: ComboSidebar.folderType)
        return pi
    }

    // MARK: Dropping folders on the favourites

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        guard outlineView === favTree else { return [] }
        outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .copy
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard outlineView === favTree else { return false }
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
        let t: NSOutlineView = menu === favTree.menu ? favTree : tree
        guard let n = t.item(atRow: t.clickedRow) as? Node else { return }
        if !n.dead {
            add("Open in Contact Sheet", #selector(openItem(_:)), n.path)
            add("Open in Contact Sheet with All Subfolders", #selector(openRecursiveItem(_:)), n.path)
            menu.addItem(NSMenuItem.separator())
        }
        if n.isFavorite {
            add("Remove from Favorites", #selector(removeFavoriteItem(_:)), n.path)
        } else {
            add("Add to Favorites", #selector(addFavoriteItem(_:)), n.path)
        }
        if !n.dead && n.children != nil {
            menu.addItem(NSMenuItem.separator())
            add("Refresh", #selector(refreshItem(_:)), n.path)
        }
    }

    /// alpha.82: read this folder's subfolders again.
    @objc private func refreshItem(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? String else { return }
        for t in [tree, favTree] {
            for row in 0..<t.numberOfRows {
                if let n = t.item(atRow: row) as? Node, n.path == p, n.children != nil { list(n, in: t, openAfter: t.isItemExpanded(n), fresh: true) }
            }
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
